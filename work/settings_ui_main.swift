import AppKit
import Combine
import SwiftUI

private extension NSToolbarItem.Identifier {
    static let back = NSToolbarItem.Identifier("HaoGouBack")
    static let forward = NSToolbarItem.Identifier("HaoGouForward")
}

// AppKit 外壳：左侧边栏、右侧正文，标题跟随当前页面（D7）。
@MainActor
final class SettingsWindowController: NSWindowController, NSToolbarDelegate, HaoGouSettingsBackupWindow {
    private static let contentSize = NSSize(width: 820, height: 600)
    private static let positionKey = "HaoGouSettingsUIPosition"
    let model: SettingsModel
    private var subscriptions: Set<AnyCancellable> = []
    private var keyMonitor: Any?
    private var navigationItems: [NSToolbarItem.Identifier: NSToolbarItem] = [:]

    init(backend: HaoGouSettingsBackend) {
        model = SettingsModel(backend: backend)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.contentSize),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.identifier = NSUserInterfaceItemIdentifier("HaoGouSettingsUI")
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenNone, .fullScreenDisallowsTiling]
        window.tabbingMode = .disallowed
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.level = .normal
        // 外观跟随系统，侧栏、工具栏和表单都用系统样式（D7）。
        super.init(window: window)

        let split = NSSplitViewController()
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

        let position = UserDefaults.standard.string(forKey: Self.positionKey).map(NSPointFromString)
        let restoredPosition: NSPoint?
        if let position {
            restoredPosition = position
        } else if window.setFrameUsingName("HaoGouSettingsUI", force: true) {
            restoredPosition = NSPoint(x: window.frame.minX, y: window.frame.maxY)
        } else {
            restoredPosition = nil
        }
        window.setContentSize(Self.contentSize)
        window.contentMinSize = Self.contentSize
        window.contentMaxSize = Self.contentSize
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        if let restoredPosition {
            window.setFrameTopLeftPoint(restoredPosition)
            window.setFrame(window.constrainFrameRect(window.frame, to: window.screen ?? NSScreen.main), display: false)
        } else {
            window.center()
        }

        model.$page.combineLatest(model.$query)
            .sink { [weak window] page, query in
                window?.title = query.isEmpty ? page.title : "搜索"
            }
            .store(in: &subscriptions)
        model.$backStack.combineLatest(model.$forwardStack, model.$backupPaused)
            .sink { [weak self] back, forward, paused in
                self?.navigationItems[.back]?.isEnabled = !paused && !back.isEmpty
                self?.navigationItems[.forward]?.isEnabled = !paused && !forward.isEmpty
            }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: window)
            .sink { [weak self] _ in
                self?.model.backend.leaveApplicationsPage()
                self?.model.discardIncompletePhrases()
            }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSWindow.didMoveNotification, object: window)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: window))
            .sink { [weak window] _ in
                guard let frame = window?.frame else { return }
                UserDefaults.standard.set(NSStringFromPoint(NSPoint(x: frame.minX, y: frame.maxY)), forKey: Self.positionKey)
            }
            .store(in: &subscriptions)
        // ⌘F 聚焦侧栏搜索框，⌘[ 和 ⌘] 后退、前进。
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return event }
            if self.model.backupPaused { return nil }
            switch event.charactersIgnoringModifiers {
            case "f": self.model.focusSearch()
            case "[": self.model.goBack()
            case "]": self.model.goForward()
            default: return event
            }
            return nil
        }
    }

    func pauseForBackup() -> Bool {
        guard model.phraseTable?.finishEditing() != false,
              model.unsavedPhrases.isEmpty, model.newPhraseIDs.isEmpty else { return false }
        model.backupPaused = true
        return true
    }

    func resumeAfterBackup(_ restored: Bool) {
        model.resumeAfterBackup(restored)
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
