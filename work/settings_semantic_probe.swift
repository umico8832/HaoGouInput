import AppKit

private struct SettingsProbeFailure: Error, CustomStringConvertible {
    let description: String
}

@MainActor
private final class SettingsSemanticProbe {
    let suite: String
    let environment = ProcessInfo.processInfo.environment
    var report: [String: Any] = ["level": "L1", "personal_data_used": false]
    var failures: [String] = []

    init(suite: String) { self.suite = suite }

    func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw SettingsProbeFailure(description: message) }
    }

    func wait(_ message: String, until condition: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while !condition() {
            try require(ProcessInfo.processInfo.systemUptime < deadline, message)
            try await Task.sleep(nanoseconds: 30_000_000)
        }
    }

    func views(_ root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap { views($0) }
    }

    func checkBackground() throws {
        try require(NSApp.windows.allSatisfy { !$0.isVisible }, "all test windows stay hidden")
        try require(NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                    "test never becomes the foreground application")
    }

    func checkPage(_ controller: SettingsWindowController, _ page: SettingsPage) throws {
        try require(controller.model.page == page, "model selects \(page.rawValue), actual \(controller.model.page.rawValue)")
        try require(controller.window?.title == page.title, "window title follows \(page.rawValue)")
        try require(controller.model.query.isEmpty, "page content replaces search results")
        try require(UserDefaults.standard.string(forKey: "HaoGouSettingsUIPage") == page.rawValue,
                    "selected page is persisted")
        try checkBackground()
    }

    func select(_ page: SettingsPage, in controller: SettingsWindowController) async throws {
        guard let split = controller.window?.contentViewController as? NSSplitViewController,
              let sidebar = split.splitViewItems.first?.viewController.view else {
            throw SettingsProbeFailure(description: "sidebar split item exists")
        }
        sidebar.layoutSubtreeIfNeeded()
        guard let outline = views(sidebar).compactMap({ $0 as? NSOutlineView }).first else {
            throw SettingsProbeFailure(description: "sidebar outline exists")
        }
        let selectable = (0..<outline.numberOfRows).filter { index in
            guard let item = outline.item(atRow: index) else { return false }
            return outline.delegate?.outlineView?(outline, shouldSelectItem: item) ?? true
        }
        let pages = SettingsPage.primary + SettingsPage.secondary
        try require(selectable.count == pages.count, "sidebar has one selectable row for each catalog page")
        guard let index = pages.firstIndex(of: page) else { throw SettingsProbeFailure(description: "page belongs to sidebar") }
        outline.selectRowIndexes(IndexSet(integer: selectable[index]), byExtendingSelection: false)
        try await wait("sidebar selection delivers \(page.rawValue)") { controller.model.page == page && controller.model.query.isEmpty }
        try checkPage(controller, page)
        try require(outline.selectedRow == selectable[index], "sidebar selection reflects the page")
    }

    func search(_ query: String, in controller: SettingsWindowController) async throws {
        guard let field = controller.model.searchField, let action = field.action else {
            throw SettingsProbeFailure(description: "search control and target/action exist")
        }
        field.stringValue = query
        try require(field.sendAction(action, to: field.target), "search action delivered")
        try await wait("search query reaches the model") { controller.model.query == query }
        try require(controller.window?.title == "搜索", "search updates the window title")
    }

    func searchAndOpen(_ title: String, page: SettingsPage, rowID: String,
                       controller: SettingsWindowController) async throws {
        try await search(title, in: controller)
        let hits = controller.model.searchHits.filter { $0.page == page && $0.row.id == rowID }
        try require(hits.count == 1, "search catalog includes exactly the intended setting")
        guard let content = (controller.window?.contentViewController as? NSSplitViewController)?
            .splitViewItems.last?.viewController.view else {
            throw SettingsProbeFailure(description: "settings content host exists")
        }
        await Task.yield()
        content.layoutSubtreeIfNeeded()
        // 隐藏窗口的 SwiftUI AX 节点不提供按钮内容，调用搜索按钮共用的生产回调。
        controller.model.open(hits[0])
        content.layoutSubtreeIfNeeded()
        try await wait("search result changes page and highlights its row") {
            controller.model.page == page && controller.model.highlightedRow == rowID
        }
        try checkPage(controller, page)
        try require(controller.model.searchField?.stringValue == "", "opening a result clears the search field")
        try require(controller.model.revealedRow == rowID, "search result reveals the exact row identity")
        let geometryKey = "search_\(rowID)"
        report[geometryKey] = ["page": page.rawValue, "row": rowID, "highlighted": true, "query_cleared": true]
        try await wait("search reveal scrolls the long form") {
            content.layoutSubtreeIfNeeded()
            let scrollViews = self.views(content).compactMap { $0 as? NSScrollView }
            self.report[geometryKey + "_scroll_views"] = scrollViews.map {
                ["clip": NSStringFromRect($0.contentView.bounds), "document": $0.documentView.map { NSStringFromRect($0.bounds) } ?? ""]
            }
            return scrollViews.contains {
                guard let document = $0.documentView else { return false }
                return $0.documentVisibleRect.minY > document.bounds.minY
                    && document.bounds.height > $0.contentView.bounds.height
            }
        }
        report[geometryKey + "_scrolled"] = true
    }

    func check(_ name: String, _ action: () async throws -> Void) async {
        do {
            try await action()
            report[name] = ["passed": true]
        } catch {
            let failure = "\(name) — \(error)"
            failures.append(failure)
            report[name] = ["passed": false, "failure": String(describing: error)]
        }
    }

    func reopen() throws {
        guard let delegate = NSApp.delegate as? NSObject else {
            throw SettingsProbeFailure(description: "application delegate exists")
        }
        let selector = NSSelectorFromString("applicationShouldHandleReopen:hasVisibleWindows:")
        typealias Reopen = @convention(c) (AnyObject, Selector, AnyObject, Bool) -> Bool
        let action = unsafeBitCast(delegate.method(for: selector), to: Reopen.self)
        try require(action(delegate, selector, NSApp, false), "application reopen is handled")
    }

    func requestStatistics(_ controller: SettingsWindowController, closed: Bool) async throws {
        try await search("键盘", in: controller)
        if closed { controller.window?.close() }
        guard let identifier = Bundle.main.bundleIdentifier, identifier.hasSuffix(".preferences") else {
            throw SettingsProbeFailure(description: "HT settings identity exists")
        }
        let prefix = String(identifier.dropLast(".preferences".count))
        let request = UUID().uuidString
        var acknowledged = false
        let center = DistributedNotificationCenter.default()
        let observer = center.addObserver(forName: .init(prefix + ".preferencesOpened"), object: identifier, queue: .main) {
            if $0.userInfo?["request"] as? String == request { acknowledged = true }
        }
        defer { center.removeObserver(observer) }
        center.postNotificationName(.init(prefix + ".openLocalPreferences"), object: nil,
                                    userInfo: ["target": identifier, "request": request, "tab": 0], deliverImmediately: true)
        try await wait("statistics request is acknowledged and selects statistics") {
            acknowledged && controller.model.page == .statistics && controller.model.query.isEmpty
        }
        try checkPage(controller, .statistics)
        report[closed ? "closed_statistics_request" : "existing_statistics_request"] = true
    }

    func navigation(_ controller: SettingsWindowController) async throws {
        let initial = environment["SGOFF_SETTINGS_TAB"] == "0" ? SettingsPage.statistics : .about
        try checkPage(controller, initial)
        report["initial_page"] = initial.rawValue
        let frame = controller.window!.frame
        for page in SettingsPage.allCases {
            try await select(page, in: controller)
            try require(controller.window!.frame == frame, "sidebar navigation preserves window geometry")
        }
        report["sidebar_pages"] = SettingsPage.allCases.map(\.rawValue)
        await check("search_pinyin") {
            try await searchAndOpen("记录新词", page: .pinyin, rowID: "smart.newWord", controller: controller)
        }
        await check("search_general") {
            try await searchAndOpen("状态栏不透明度", page: .general, rowID: "desktop.opacity", controller: controller)
        }
        await check("empty_search_and_sidebar") {
            try await search("HT-no-such-setting", in: controller)
            try require(controller.model.searchHits.isEmpty, "unmatched search has no results")
            try await select(.english, in: controller)
            try require(controller.model.revealedRow == nil, "sidebar navigation clears search reveal state")
        }
        await check("reopen_before_statistics_request") {
            try await select(.backup, in: controller)
            controller.window?.close()
            try reopen()
            try checkPage(controller, .backup)
        }
        await check("existing_statistics_request") { try await requestStatistics(controller, closed: false) }
        await check("closed_statistics_request") {
            try await select(.backup, in: controller)
            try await requestStatistics(controller, closed: true)
        }
        await check("reopen_after_statistics_request") {
            try await select(.english, in: controller)
            controller.window?.close()
            try reopen()
            try checkPage(controller, .english)
        }
    }

    func window(_ controller: SettingsWindowController) async throws {
        guard let window = controller.window else { throw SettingsProbeFailure(description: "new settings window exists") }
        try checkPage(controller, .about)
        try require(window.level == .normal, "new settings ignore legacy pin mode")
        try require(window.styleMask.contains([.resizable, .miniaturizable, .closable]), "ordinary resizable window controls exist")
        try require(!window.hidesOnDeactivate, "window stays present when inactive")
        if let expected = environment["HAOGOU_EXPECT_FRAME"] {
            try require(window.frame == NSRectFromString(expected), "window position and size survive process restart")
            report["restart_geometry_and_page"] = true
        }
        let original = window.frame
        let resized = NSSize(width: window.contentMinSize.width + 83, height: window.contentMinSize.height + 67)
        window.setContentSize(resized)
        window.setFrameOrigin(NSPoint(x: original.origin.x + 13, y: original.origin.y + 17))
        let expected = window.frame
        try await select(.english, in: controller)
        try require(window.frame == expected, "page change retains manually resized and moved window")
        window.close()
        try reopen()
        try await wait("reopen restores the selected page") { controller.model.page == .english }
        try checkPage(controller, .english)
        try require(controller.window === window && window.frame == expected, "close and reopen retain window, geometry and page")
        try await select(.about, in: controller)
        window.close()
        try require(UserDefaults.standard.synchronize(), "test window defaults are flushed for restart")
        report["saved_frame"] = NSStringFromRect(expected)
        report["saved_page"] = controller.model.page.rawValue
        report["close_reopen_geometry_and_page"] = true
        report["legacy_pin_ignored"] = true
    }

    func run() async {
        do {
            guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "HaoGouSettingsUI" }),
                  let controller = window.windowController as? SettingsWindowController else {
                throw SettingsProbeFailure(description: "production Swift settings controller exists")
            }
            report["suite"] = suite
            if suite == "window" { try await self.window(controller) }
            else { try await navigation(controller) }
            try checkBackground()
            report["background_only"] = true
            report["failures"] = failures
            report["passed"] = failures.isEmpty
        } catch {
            report["passed"] = false
            report["failure"] = String(describing: error)
        }
        if let path = environment["HAOGOU_SEMANTIC_REPORT"],
           let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }
}

@MainActor
@_cdecl("HaoGouRunSettingsProbe")
public func HaoGouRunSettingsProbe(_ suite: UnsafePointer<CChar>) {
    let probe = SettingsSemanticProbe(suite: String(cString: suite))
    Task { await probe.run() }
}
