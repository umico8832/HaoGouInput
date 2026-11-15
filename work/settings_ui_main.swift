import AppKit
import Combine
import SwiftUI

// 侧栏和正文之间的一条细线，从标题栏一直通到底。
private final class HairlineSplitView: NSSplitView {
    override var dividerColor: NSColor { NSColor(white: 1, alpha: 0.1) }
    override var dividerThickness: CGFloat { 1 }
}

private extension NSToolbarItem.Identifier {
    static let back = NSToolbarItem.Identifier("HaoGouBack")
    static let forward = NSToolbarItem.Identifier("HaoGouForward")
}

// AppKit 外壳：左侧边栏、右侧正文，标题跟随当前页面（D7）。
@MainActor
final class SettingsWindowController: NSWindowController, NSToolbarDelegate {
    let model: SettingsModel
    private var subscriptions: Set<AnyCancellable> = []
    private var keyMonitor: Any?
    private var navigationItems: [NSToolbarItem.Identifier: NSToolbarItem] = [:]

    init(backend: HaoGouSettingsBackend) {
        model = SettingsModel(backend: backend)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.identifier = NSUserInterfaceItemIdentifier("HaoGouSettingsUI")
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 720, height: 500)
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        // 标题栏透明，侧栏、标题栏和正文是同一个纯黑底。
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .black
        window.level = .normal
        // 只保留深色主题，与候选框一致。
        window.appearance = NSAppearance(named: .darkAqua)
        super.init(window: window)

        let split = NSSplitViewController()
        let splitView = HairlineSplitView()
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        split.splitView = splitView
        let sidebar = NSHostingController(rootView: SettingsSidebar(model: model))
        sidebar.sizingOptions = []
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.canCollapse = false
        sidebarItem.minimumThickness = 200
        sidebarItem.maximumThickness = 260
        sidebarItem.preferredThicknessFraction = 0.27
        let content = NSHostingController(rootView: SettingsContent(model: model))
        content.sizingOptions = []
        let contentItem = NSSplitViewItem(viewController: content)
        contentItem.minimumThickness = 480
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(contentItem)
        window.contentViewController = split

        let toolbar = NSToolbar(identifier: "HaoGouSettingsUI")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        window.setContentSize(NSSize(width: 820, height: 600))
        if !window.setFrameUsingName("HaoGouSettingsUI") { window.center() }
        window.setFrameAutosaveName("HaoGouSettingsUI")

        model.$page.combineLatest(model.$query)
            .sink { [weak window] page, query in
                window?.title = query.isEmpty ? page.title : "搜索"
            }
            .store(in: &subscriptions)
        model.$backStack.combineLatest(model.$forwardStack)
            .sink { [weak self] back, forward in
                self?.navigationItems[.back]?.isEnabled = !back.isEmpty
                self?.navigationItems[.forward]?.isEnabled = !forward.isEmpty
            }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: window)
            .sink { [weak self] _ in
                self?.model.backend.leaveApplicationsPage()
                self?.model.discardIncompletePhrases()
            }
            .store(in: &subscriptions)
        // ⌘F 聚焦侧栏搜索框，⌘[ 和 ⌘] 后退、前进。
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return event }
            switch event.charactersIgnoringModifiers {
            case "f": self.model.focusSearch()
            case "[": self.model.goBack()
            case "]": self.model.goForward()
            default: return event
            }
            return nil
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarTrackingSeparator, .back, .forward]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarTrackingSeparator, .back, .forward]
    }

    // 与系统设置一样，前进后退按钮放在标题前面。
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard itemIdentifier == .back || itemIdentifier == .forward else { return nil }
        let back = itemIdentifier == .back
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = back ? "后退" : "前进"
        item.toolTip = back ? "后退（⌘[）" : "前进（⌘]）"
        item.image = NSImage(systemSymbolName: back ? "chevron.left" : "chevron.right", accessibilityDescription: item.label)
        item.isBordered = true
        item.isNavigational = true
        item.autovalidates = false
        item.isEnabled = back ? model.canGoBack : model.canGoForward
        item.target = self
        item.action = back ? #selector(goBack(_:)) : #selector(goForward(_:))
        navigationItems[itemIdentifier] = item
        return item
    }

    @objc private func goBack(_ sender: Any?) { model.goBack() }
    @objc private func goForward(_ sender: Any?) { model.goForward() }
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
