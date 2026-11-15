import AppKit
import Combine
import SwiftUI

// AppKit 外壳：左侧边栏、右侧正文，标题跟随当前页面（D7）。
@MainActor
final class SettingsWindowController: NSWindowController, NSToolbarDelegate {
    let model: SettingsModel
    private var subscriptions: Set<AnyCancellable> = []
    private var keyMonitor: Any?

    init(backend: HaoGouSettingsBackend) {
        model = SettingsModel(backend: backend)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.identifier = NSUserInterfaceItemIdentifier("HaoGouSettingsUI")
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 680, height: 460)
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .automatic
        window.level = .normal
        super.init(window: window)

        let split = NSSplitViewController()
        let sidebar = NSHostingController(rootView: SettingsSidebar(model: model))
        sidebar.sizingOptions = []
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.canCollapse = false
        sidebarItem.minimumThickness = 200
        sidebarItem.maximumThickness = 260
        sidebarItem.preferredThicknessFraction = 0.28
        let content = NSHostingController(rootView: SettingsContent(model: model))
        content.sizingOptions = []
        let contentItem = NSSplitViewItem(viewController: content)
        contentItem.minimumThickness = 440
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(contentItem)
        window.contentViewController = split

        let toolbar = NSToolbar(identifier: "HaoGouSettingsUI")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        window.setContentSize(NSSize(width: 760, height: 560))
        if !window.setFrameUsingName("HaoGouSettingsUI") { window.center() }
        window.setFrameAutosaveName("HaoGouSettingsUI")

        model.$page.combineLatest(model.$query)
            .sink { [weak window] page, query in
                window?.title = query.isEmpty ? page.title : "搜索"
            }
            .store(in: &subscriptions)
        model.$theme
            .sink { [weak window] theme in
                window?.appearance = NSAppearance(named: theme == 1 ? .darkAqua : .aqua)
            }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: window)
            .sink { [weak self] _ in
                self?.model.backend.leaveApplicationsPage()
                self?.model.discardIncompletePhrases()
            }
            .store(in: &subscriptions)
        // ⌘F 聚焦侧栏搜索框。
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  event.charactersIgnoringModifiers == "f" else { return event }
            self.model.focusSearch()
            return nil
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarTrackingSeparator]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarTrackingSeparator]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? { nil }
}

@MainActor private var settingsController: SettingsWindowController?

@MainActor
@_cdecl("HaoGouSettingsUIShow")
// 返回借用指针，窗口由动态库持有，调用方不释放。statistics 为真时直达输入统计页，否则停在上次的页面。
public func HaoGouSettingsUIShow(_ statistics: Bool) -> UnsafeMutableRawPointer? {
    if settingsController == nil {
        settingsController = SettingsWindowController(backend: HaoGouSettingsBackendShared())
    }
    guard let controller = settingsController, let window = controller.window else { return nil }
    controller.model.reload()
    if statistics {
        controller.model.query = ""
        controller.model.page = .statistics
    }
    window.makeKeyAndOrderFront(nil)
    // 打开时不让搜索框抢焦点，⌘F 再进入搜索。
    if window.firstResponder is NSText { window.makeFirstResponder(nil) }
    return Unmanaged.passUnretained(window).toOpaque()
}
