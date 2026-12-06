import AppKit
import SwiftUI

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
        if environment["HAOGOU_LIFECYCLE_FOREGROUND"] == "1" {
            guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "HaoGouSettingsUI" }),
                  let screen = NSScreen.screens.first(where: {
                      ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDisplayIsBuiltin($0.uint32Value) != 0 } ?? false
                  }) else { throw SettingsProbeFailure(description: "built-in screen and HT host exist") }
            try require(screen.frame.intersects(window.frame), "foreground host remains on built-in display")
            try require(NSApp.windows.filter { $0.isVisible && $0.canBecomeKey }.allSatisfy { $0 === window || $0.sheetParent === window }, "only the HT host and its sheet are visible: \(NSApp.windows.filter(\.isVisible).map { NSStringFromClass(type(of: $0)) + ":" + ($0.identifier?.rawValue ?? "nil") + ":parent=" + ($0.sheetParent?.identifier?.rawValue ?? "nil") })")
            return
        }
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
        if page == .about {
            // “关于”在侧栏底部按钮里，不是列表行；调用按钮共用的生产回调。
            controller.model.show(.about)
            try await wait("about button delivers about") { controller.model.page == .about && controller.model.query.isEmpty }
            try checkPage(controller, .about)
            return
        }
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
        let pages = [SettingsPage.statistics] + SettingsPage.groups.flatMap { $0 }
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
        let target = controller.model.revealTarget(hits[0].row)
        try require(target == rowID || target == hits[0].row.parent?.key, "collapsed rows reveal their parent setting")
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
            controller.model.page == page && controller.model.highlightedRow == target
        }
        try checkPage(controller, page)
        try require(controller.model.searchField?.stringValue == "", "opening a result clears the search field")
        try require(controller.model.revealedRow == target, "search result reveals the exact row identity")
        let geometryKey = "search_\(rowID)"
        report[geometryKey] = ["page": page.rawValue, "row": rowID, "target": target, "highlighted": true, "query_cleared": true]
        try await wait("search target is visible in the page viewport") {
            content.layoutSubtreeIfNeeded()
            guard let anchor = controller.model.rowAnchors.object(forKey: target as NSString),
                  anchor.window === controller.window else {
                let anchor = controller.model.rowAnchors.object(forKey: target as NSString)
                self.report[geometryKey + "_anchor"] = anchor == nil ? "missing" : anchor?.window == nil ? "detached" : "other window"
                if page == .apps {
                    self.report[geometryKey + "_rules"] = controller.model.applicationRules.map { ["scope": $0.scope, "editable": $0.editable] }
                }
                return false
            }
            let rect = anchor.convert(anchor.bounds, to: content)
            let visible = rect.intersection(content.bounds)
            self.report[geometryKey + "_geometry"] = ["target": NSStringFromRect(rect), "viewport": NSStringFromRect(content.bounds)]
            return rect.width > 0 && rect.height > 0
                && visible.width >= min(rect.width, content.bounds.width) - 1
                && visible.height >= min(rect.height, content.bounds.height) - 1
        }
        let anchor = controller.model.rowAnchors.object(forKey: target as NSString)!
        let scroll = anchor.enclosingScrollView
        let scrolled = scroll.map { $0.documentVisibleRect.minY > ($0.documentView?.bounds.minY ?? 0) } ?? false
        if page == .pinyin {
            try require(scrolled, "long pinyin page scrolls to the requested setting")
        }
        report[geometryKey + "_target_visible"] = true
        report[geometryKey + "_scrolled"] = scrolled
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
        await check("merged_page_memory") {
            try require(SettingsPage(stored: "english") == .punctuation && SettingsPage(stored: "backup") == .data,
                        "stored pages merged away open the page that took them over")
        }
        await check("collapsed_dependent_rows") { try await collapsedRows(controller) }
        await check("navigation_history") { try await history(controller) }
        await check("search_pinyin") {
            try await searchAndOpen("记录新词", page: .pinyin, rowID: "smart.newWord", controller: controller)
        }
        await check("search_general") {
            try await searchAndOpen("字数前显示图标", page: .general, rowID: "menubar.countIcon", controller: controller)
        }
        await check("search_application_table") {
            try await searchAndOpen("按应用调整", page: .apps, rowID: "按应用调整", controller: controller)
        }
        await check("search_phrase_table") {
            try await searchAndOpen("我的短语", page: .phrases, rowID: "我的短语", controller: controller)
        }
        await check("empty_search_and_sidebar") {
            try await search("HT-no-such-setting", in: controller)
            try require(controller.model.searchHits.isEmpty, "unmatched search has no results")
            try await select(.punctuation, in: controller)
            try require(controller.model.revealedRow == nil, "sidebar navigation clears search reveal state")
        }
        await check("reopen_before_statistics_request") {
            try await select(.data, in: controller)
            controller.window?.close()
            try reopen()
            try checkPage(controller, .data)
        }
        await check("existing_statistics_request") { try await requestStatistics(controller, closed: false) }
        await check("closed_statistics_request") {
            try await select(.data, in: controller)
            try await requestStatistics(controller, closed: true)
        }
        await check("reopen_after_statistics_request") {
            try await select(.punctuation, in: controller)
            controller.window?.close()
            try reopen()
            try checkPage(controller, .punctuation)
        }
    }

    func collapsedRows(_ controller: SettingsWindowController) async throws {
        let model = controller.model
        guard let row = SettingsCatalog.sections(.general).flatMap(\.rows).first(where: { $0.key == "menubar.countIcon" }),
              let parent = row.parent, let original = model.state(parent.key)?.value else {
            throw SettingsProbeFailure(description: "count icon row depends on the menu bar count switch")
        }
        defer { model.backend.setSettingValue(original, forKey: parent.key); model.reload() }
        for value in [0, 1] {
            model.backend.setSettingValue(value, forKey: parent.key)
            model.reload()
            try await wait("parent switch \(value) reaches the model") { model.state(parent.key)?.value == value }
            try require(model.isShown(row) == (value == parent.value), "dependent row follows its parent switch")
            try require(model.revealTarget(row) == (value == parent.value ? row.id : parent.key),
                        "search reveals the parent while the row is collapsed")
        }
        try require(model.isVisible(row), "collapsed rows stay searchable")
        report["collapsed_dependent_rows"] = ["row": row.id, "parent": parent.key]
    }

    func history(_ controller: SettingsWindowController) async throws {
        let model = controller.model
        try await select(.general, in: controller)
        try await select(.pinyin, in: controller)
        guard let back = controller.window?.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "HaoGouBack" }),
              let forward = controller.window?.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "HaoGouForward" }),
              let backAction = back.action, let forwardAction = forward.action else {
            throw SettingsProbeFailure(description: "navigation toolbar actions exist")
        }
        try await wait("toolbar history state updates") { back.isEnabled && !forward.isEnabled }
        try await search("键盘", in: controller)
        try require(NSApp.sendAction(backAction, to: back.target, from: back), "toolbar back action delivered")
        try await wait("back selects prior page and enables forward") { model.page == .general && forward.isEnabled }
        try checkPage(controller, .general)
        try require(model.searchField?.stringValue == "" && model.revealedRow == nil, "history clears search and reveal")
        try require(NSApp.sendAction(forwardAction, to: forward.target, from: forward), "toolbar forward action delivered")
        try await wait("forward restores page and clears forward history") { model.page == .pinyin && !forward.isEnabled }
        try checkPage(controller, .pinyin)
        model.goBack()
        try await select(.punctuation, in: controller)
        try require(!model.canGoForward && model.forwardStack.isEmpty, "new selection discards forward history")
        report["toolbar_back_forward_and_branch"] = true
    }

    func statistics(_ controller: SettingsWindowController) async throws {
        try checkPage(controller, .statistics)
        let model = controller.model
        model.refreshStatistics()
        try require(model.statistics.today == 426 && model.statistics.total == 18572, "SwiftUI model receives snapshot totals")
        try require(model.statistics.daily[model.statistics.todayKey] == 426 && model.statistics.installed != nil,
                    "SwiftUI model receives history and installation date")
        try require(!model.statistics.saveFailed, "initial snapshot has no save failure")
        let stats = model.statistics
        let calendar = StatisticsCalendar.calendar
        let month = String(stats.todayKey.prefix(8))
        let expectedMonth = stats.daily.filter { $0.key.hasPrefix(month) && $0.key <= stats.todayKey }.values.reduce(0, +)
        guard let firstKey = stats.daily.filter({ $0.value > 0 && $0.key <= stats.todayKey }).keys.min(),
              let installed = stats.installed, let total = stats.total else {
            throw SettingsProbeFailure(description: "synthetic statistics have recorded days, installation date and total")
        }
        // 独立按自然日重算：首尾都算，第一个有记录的月从第一天有字数的日子算起，当月算到今天。
        func monthDays(_ key: String) -> Int {
            let first = key == String(firstKey.prefix(7)) ? Int(firstKey.suffix(2))! : 1
            let last = key == String(stats.todayKey.prefix(7)) ? calendar.component(.day, from: Date())
                : calendar.range(of: .day, in: .month, for: StatisticsCalendar.dayFormat.date(from: key + "-01")!)!.count
            return last - first + 1
        }
        try require(stats.monthTotal == expectedMonth && stats.monthAverage == expectedMonth / monthDays(String(month.prefix(7))),
                    "month total and daily average use current month")
        let since = calendar.startOfDay(for: min(StatisticsCalendar.dayFormat.date(from: firstKey)!, installed))
        let countedDays = calendar.dateComponents([.day], from: since, to: calendar.startOfDay(for: Date())).day! + 1
        try require(stats.totalAverage == total / countedDays, "cumulative daily average counts calendar days since installation or first record")
        var monthKey = String(firstKey.prefix(7))
        var checkedMonths: [String] = []
        while monthKey <= String(stats.todayKey.prefix(7)) {
            let monthTotal = stats.daily.filter { $0.key.hasPrefix(monthKey + "-") && $0.key <= stats.todayKey }.values.reduce(0, +)
            guard let summary = stats.monthSummary(monthKey), summary.total == monthTotal, summary.average == monthTotal / monthDays(monthKey) else {
                throw SettingsProbeFailure(description: "month summary for \(monthKey) uses the recorded days of that month")
            }
            checkedMonths.append(monthKey)
            let next = calendar.date(byAdding: .month, value: 1, to: StatisticsCalendar.dayFormat.date(from: monthKey + "-01")!)!
            monthKey = String(StatisticsCalendar.key(next).prefix(7))
        }
        let beforeFirst = calendar.date(byAdding: .month, value: -1, to: StatisticsCalendar.dayFormat.date(from: String(firstKey.prefix(7)) + "-01")!)!
        try require(stats.monthSummary(String(StatisticsCalendar.key(beforeFirst).prefix(7))) == nil && stats.monthSummary(monthKey) == nil,
                    "months before the first record and after this month have no summary")
        report["month_summaries_and_cumulative_average"] = ["months": checkedMonths.count, "first": firstKey]
        try require(stats.streak == 8, "streak stops at the first missing synthetic day")
        try require(stats.busiestDay?.count == stats.daily.values.max(), "busiest day uses daily history")
        report["snapshot_totals_history_and_derived_statistics"] = true
        report["daily_maximum_preserved_across_snapshot_refresh"] = true

        guard let source = environment["HAOGOU_STATISTICS_SOURCE"], source.hasPrefix("dev.ht") else {
            throw SettingsProbeFailure(description: "statistics notifications use an HT input source")
        }
        let center = DistributedNotificationCenter.default()
        var requested = false
        let observer = center.addObserver(forName: .init(source + ".requestLocalStatistics"), object: nil, queue: .main) { _ in
            requested = true
        }
        defer { center.removeObserver(observer) }
        model.refreshStatistics()
        try await wait("refresh requests statistics in the HT namespace") { requested }
        for saved in [false, true] {
            DistributedNotificationCenter.default().postNotificationName(.init(source + ".statisticsSaveStatus"), object: nil,
                userInfo: ["saved": saved], deliverImmediately: true)
            try await wait("save status notification updates SwiftUI model") { model.statistics.saveFailed == !saved }
        }
        report["refresh_request_and_save_status_notifications"] = true
        guard let window = controller.window,
              let content = (window.contentViewController as? NSSplitViewController)?.splitViewItems.last?.viewController.view,
              let directory = environment["HAOGOU_STATISTICS_PAGE_ROOT"] else {
            throw SettingsProbeFailure(description: "statistics content host and output directory exist")
        }
        var captures: [[String: Any]] = []
        try await wait("statistics scroll document fits the fixed viewport") {
            content.layoutSubtreeIfNeeded()
            return self.views(content).compactMap { $0 as? NSScrollView }.contains {
                guard let document = $0.documentView else { return false }
                return document.window === window && document.frame.width > 0 && document.frame.width <= $0.contentSize.width + 1
            }
        }
        let viewportWidth = content.bounds.width - 40
        try require(stats.pastYears.allSatisfy { $0 < calendar.component(.year, from: Date()) }, "past years exclude the current year")
        let scale = HeatmapScale(Array(1...100))
        try require(scale.level(nil) == 0 && scale.level(0) == 0 && scale.level(Int(scale.full)) == 4
                    && scale.level(Int(scale.full * 0.6)) == 3 && scale.level(Int(scale.full * 0.3)) == 2 && scale.level(1) == 1,
                    "heatmap levels follow the 95th percentile of recorded days")
        try require(HeatmapReveal.progress(0, column: 0, row: 0) == 0 && HeatmapReveal.progress(HeatmapReveal.total, column: 52, row: 6) == 1,
                    "reveal animation starts empty and ends fully drawn")
        report["heatmap_levels_and_reveal"] = true
        let ranges = [HeatmapRange.recent] + stats.pastYears.map(HeatmapRange.year)
        for width in [viewportWidth, viewportWidth + 140] {
            let gridWidth = width - 32
            for range in ranges {
                let grid = HeatmapGrid(range: range, width: gridWidth)
                let name: String, expectedDays: Int
                switch range {
                case .recent:
                    name = "recent"
                    expectedDays = 52 * 7 + HeatmapGrid.weekday(Date()) + 1
                    try require(grid.days.last?.key == stats.todayKey && grid.days.first?.row == 0 && grid.columns == 53,
                                "recent range ends today and starts on the Monday 52 weeks before this week")
                case .year(let year):
                    name = String(year)
                    expectedDays = calendar.range(of: .day, in: .year, for: calendar.date(from: DateComponents(year: year, month: 1, day: 1))!)!.count
                }
                try require(grid.days.count == expectedDays && Set(grid.days.map(\.key)).count == expectedDays,
                            "SwiftUI grid contains every day of the range exactly once")
                try require(grid.gap >= 2 && grid.gap <= 3, "cell gap stays between 2 and 3 points")
                for day in grid.days {
                    let rect = grid.rect(day)
                    try require(grid.day(at: CGPoint(x: rect.midX, y: rect.midY))?.key == day.key,
                                "SwiftUI heatmap cell center resolves to its date")
                    try require(rect.minX >= 0 && rect.maxX <= gridWidth + 1 && rect.maxY <= grid.gridHeight,
                                "SwiftUI heatmap cells fit the rendered bounds")
                }
                try require(!grid.labels.isEmpty, "month labels are drawn")
                for (index, label) in grid.labels.enumerated() {
                    try require(label.rect.minX >= 0 && label.rect.maxX <= gridWidth + 1 && label.rect.minY >= grid.gridHeight
                                && label.rect.maxY <= grid.height + 0.5, "month labels sit below the cells inside the card")
                    try require(index == 0 || grid.labels[index - 1].rect.maxX + 4 <= label.rect.minX, "month labels do not overlap")
                    try require(grid.month(at: CGPoint(x: label.rect.midX, y: label.rect.midY))?.key == label.month.key,
                                "month label resolves to its month")
                }
                try require(grid.day(at: CGPoint(x: 1, y: grid.gridHeight + 3)) == nil, "month label row does not resolve to dates")
                model.heatmapWidth = gridWidth
                let hovers: [(String, String?, String?)] = range == .recent
                    ? [("day", stats.todayKey, nil), ("month", nil, grid.labels.last?.month.key)] : [("day", stats.todayKey, nil)]
                for (hover, day, month) in hovers {
                    model.hoveredDay = day
                    model.hoveredMonth = month
                    for scheme in [ColorScheme.light, .dark] {
                        try await wait("heatmap reveal animation finishes before capture") { model.heatmapRevealStart == nil }
                        let renderer = ImageRenderer(content: ActivityHeatmap(model: model, range: range).frame(width: gridWidth)
                            .environment(\.colorScheme, scheme))
                        renderer.scale = 2
                        guard let image = renderer.cgImage else { throw SettingsProbeFailure(description: "SwiftUI statistics renders offscreen") }
                        let bitmap = NSBitmapImageRep(cgImage: image)
                        var bluePixels = 0
                        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
                            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                                   color.alphaComponent > 0.1, color.blueComponent > color.redComponent + 0.12,
                                   color.blueComponent > color.greenComponent + 0.05 { bluePixels += 1 }
                            }
                        }
                        try require(bluePixels > 20, "SwiftUI renderer paints populated heatmap cells")
                        guard let png = bitmap.representation(using: .png, properties: [:]) else {
                            throw SettingsProbeFailure(description: "SwiftUI statistics PNG encodes")
                        }
                        let schemeName = scheme == .dark ? "dark" : "light"
                        let path = URL(fileURLWithPath: directory)
                            .appendingPathComponent("statistics-new-heatmap-\(Int(width))-\(name)-\(hover)-\(schemeName).png")
                        try png.write(to: path)
                        captures.append(["path": path.path, "width": image.width, "height": image.height, "range": name,
                                         "hover": hover, "scheme": schemeName, "blue_pixels": bluePixels])
                    }
                }
            }
        }
        model.hoveredMonth = nil
        model.hoveredDay = nil
        report["fixed_viewport_layout"] = true
        report["swiftui_heatmap_captures"] = captures
        report["calendar_cells_and_hover_hit_testing"] = true
        report["limitations"] = ["Offscreen heatmap rendering, grid hit testing, model hover state and reveal timing math; physical hover, the running animation and keyboard shortcuts require L2"]
        report["interface"] = "new"
    }

    func window(_ controller: SettingsWindowController) async throws {
        guard let window = controller.window else { throw SettingsProbeFailure(description: "new settings window exists") }
        try checkPage(controller, .about)
        try require(window.level == .normal, "new settings ignore legacy pin mode")
        try require(window.styleMask.contains([.miniaturizable, .closable]) && !window.styleMask.contains(.resizable),
                    "settings window can close and minimize at a fixed size")
        try require(window.standardWindowButton(.zoomButton)?.isEnabled == false
                    && window.collectionBehavior.contains([.fullScreenNone, .fullScreenDisallowsTiling]),
                    "zoom, full screen and tiling are disabled")
        try require(window.contentView?.bounds.size == NSSize(width: 820, height: 600), "fixed default content size")
        try require(!window.hidesOnDeactivate, "window stays present when inactive")
        // 外观跟随系统，这里用应用外观模拟系统的浅色和深色。
        try require(window.appearance == nil && NSApp.appearance == nil, "settings window does not force an appearance")
        defer { NSApp.appearance = nil }
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: name)
            try await wait("settings window follows \(name.rawValue)") {
                window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == name
            }
        }
        NSApp.appearance = nil
        report["follows_system_appearance"] = true
        if let expected = environment["HAOGOU_EXPECT_FRAME"] {
            try require(window.frame == NSRectFromString(expected), "window position survives process restart at the default size")
            report["restart_position_and_page"] = true
        }
        let original = window.frame
        window.setFrameOrigin(NSPoint(x: original.origin.x + 13, y: original.origin.y + 17))
        let expected = window.frame
        if let screen = window.screen {
            let oldWidth = 940
            let oldHeight = 660
            report["legacy_autosave_frame"] = [
                Int(expected.minX), Int(expected.maxY) - oldHeight, oldWidth, oldHeight,
                Int(screen.frame.minX), Int(screen.frame.minY), Int(screen.frame.width), Int(screen.frame.height)
            ].map(String.init).joined(separator: " ")
        }
        try await select(.punctuation, in: controller)
        try require(window.frame == expected, "page change retains the fixed size and moved position")
        window.close()
        try reopen()
        try await wait("reopen restores the selected page") { controller.model.page == .punctuation }
        try checkPage(controller, .punctuation)
        try require(controller.window === window && window.frame == expected, "close and reopen retain window, geometry and page")
        try await select(.about, in: controller)
        window.close()
        try require(UserDefaults.standard.synchronize(), "test window defaults are flushed for restart")
        report["saved_frame"] = NSStringFromRect(expected)
        report["saved_page"] = controller.model.page.rawValue
        report["close_reopen_geometry_and_page"] = true
        report["legacy_pin_ignored"] = true
    }

    func tables(_ controller: SettingsWindowController) async throws {
        let model = controller.model
        try await select(.apps, in: controller)
        try await wait("application rules load") { model.applicationRules.count == 3 }
        try require(model.applicationRules.map(\.supportsAll) == [true, false, false], "scope choices match native capabilities")
        guard let root = controller.window?.contentView else { throw SettingsProbeFailure(description: "window content") }
        let originalScopes = model.applicationRules.map(\.scope)
        model.backend.addApplicationURLs([URL(fileURLWithPath: "/System/Applications/Notes.app")])
        model.reloadApplications()
        func applicationTable() -> NSTableView? {
            root.layoutSubtreeIfNeeded()
            return self.views(root).compactMap { $0 as? NSTableView }
                .first { $0.identifier?.rawValue == "HaoGouApplicationsTable" && $0.window != nil }
        }
        // 表里只给设为“仅表中勾选的应用”的规则列，都没有时不显示表格。
        func checkColumns(_ scopes: [Int]) async throws {
            for (column, scope) in scopes.enumerated() where model.applicationRules[column].scope != scope { model.setScope(scope, column: column) }
            let expected = ["0"] + scopes.indices.filter { scopes[$0] == 2 }.map { String($0 + 1) }
            try await wait("application table columns follow scopes \(scopes)") {
                guard model.applicationRules.map(\.scope) == scopes else { return false }
                guard let table = applicationTable() else { return expected.count == 1 }
                guard expected.count > 1, table.tableColumns.map(\.identifier.rawValue) == expected,
                      let row = model.visibleApplications.firstIndex(where: { $0.identifier == "com.apple.Notes" }) else { return false }
                return (1..<expected.count).allSatisfy { column in
                    guard let view = table.view(atColumn: column, row: row, makeIfNecessary: true),
                          let button = self.views(view).compactMap({ $0 as? NSButton }).first else { return false }
                    return button.isEnabled
                }
            }
        }
        try await checkColumns([2, 2, 2])
        try await checkColumns([0, 0, 0])
        try require(model.limitedRuleColumns.isEmpty && applicationTable() == nil, "no limited rule hides the application table")
        try await checkColumns([1, 0, 2])
        try await checkColumns([2, 0, 0])
        // 预设名单里没装的应用默认收起，可以展开，名单本身不变。
        try await checkColumns([2, 2, 2])
        let uninstalled = model.uninstalledApplicationCount
        try require(!model.showUninstalledApps, "uninstalled applications start collapsed")
        try await wait("uninstalled applications are hidden by default") {
            applicationTable()?.numberOfRows == model.applications.count - uninstalled
        }
        if uninstalled > 0 {
            model.showUninstalledApps = true
            try await wait("uninstalled applications can be shown") { applicationTable()?.numberOfRows == model.applications.count }
            model.showUninstalledApps = false
            try await wait("uninstalled applications collapse again") {
                applicationTable()?.numberOfRows == model.applications.count - uninstalled
            }
        }
        for (column, scope) in originalScopes.enumerated() where model.applicationRules[column].scope != scope { model.setScope(scope, column: column) }
        report["application_rule_column_follows_scope"] = true
        report["uninstalled_applications_collapsed"] = ["uninstalled": uninstalled, "listed": model.applications.count]
        report["application_columns_and_scope_capabilities"] = true
        try await select(.phrases, in: controller)
        model.phraseQuery = "filtered-out"
        model.addPhrase()
        try await wait("plus mounts the table, clears search and starts abbreviation editing") {
            root.layoutSubtreeIfNeeded()
            guard let table = model.phraseTable, table.window != nil else { return false }
            return model.phraseQuery.isEmpty && table.editedColumn == 0 && table.editedRow >= 0
        }
        var table = model.phraseTable!
        guard var coordinator = table.delegate as? PhrasesTable.Coordinator else {
            throw SettingsProbeFailure(description: "production phrase table delegate")
        }
        var row = model.phrases.last!
        try require(row.position == "1", "new phrase defaults to position 1")
        guard let editor = table.currentEditor() as? NSTextView else { throw SettingsProbeFailure(description: "cell field editor") }
        editor.string = "invalid1"
        _ = coordinator.control(table, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        try require(table.editedColumn == 0 && model.phraseError != nil, "incomplete draft still validates abbreviation cell")
        editor.string = "uitest"
        _ = coordinator.control(table, textView: editor, doCommandBy: #selector(NSResponder.insertTab(_:)))
        try require(table.editedColumn == 1, "Tab moves within row")
        try await Task.sleep(nanoseconds: 300_000_000)
        try require(table.editedColumn == 1 && table.currentEditor() != nil, "Tab retains the next field editor after deferred model updates")
        guard let contentEditor = table.currentEditor() as? NSTextView else { throw SettingsProbeFailure(description: "content editor") }
        contentEditor.string = ""
        _ = coordinator.control(table, textView: contentEditor, doCommandBy: #selector(NSResponder.insertTab(_:)))
        guard let draftPosition = table.currentEditor() as? NSTextView else { throw SettingsProbeFailure(description: "draft position editor") }
        draftPosition.string = "0"
        _ = coordinator.control(table, textView: draftPosition, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        try require(table.editedColumn == 2 && model.phraseError != nil, "incomplete draft still validates position cell")
        draftPosition.string = "1"
        _ = coordinator.control(table, textView: draftPosition, doCommandBy: #selector(NSResponder.insertBacktab(_:)))
        try await Task.sleep(nanoseconds: 300_000_000)
        try require(table.editedColumn == 1 && table.currentEditor() != nil, "Shift Tab retains the previous field editor after deferred model updates")
        contentEditor.string = "行内合成短语"
        _ = coordinator.control(table, textView: contentEditor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        try require(!model.unsavedPhrases.contains(row.identifier) && !model.newPhraseIDs.contains(row.identifier), "Return saves complete row")
        try require(model.backend.phraseRows().contains { $0.identifier == row.identifier && $0.phrase == "行内合成短语" }, "inline add reaches native manager")
        table.editColumn(0, row: table.selectedRow, with: nil, select: true)
        guard let invalidEditor = table.currentEditor() as? NSTextView else { throw SettingsProbeFailure(description: "invalid editor") }
        invalidEditor.string = "invalid1"
        _ = coordinator.control(table, textView: invalidEditor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        try require(table.editedColumn == 0 && invalidEditor.string == "invalid1" && model.phraseError != nil, "invalid value remains in active cell with inline error")
        _ = coordinator.control(table, textView: invalidEditor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        try require(row.abbreviation == "uitest", "Escape preserves prior saved abbreviation")
        table.editColumn(2, row: table.selectedRow, with: nil, select: true)
        guard let positionEditor = table.currentEditor() as? NSTextView else { throw SettingsProbeFailure(description: "position editor") }
        positionEditor.string = "9"
        _ = coordinator.control(table, textView: positionEditor, doCommandBy: #selector(NSResponder.insertBacktab(_:)))
        try require(table.editedColumn == 1 && row.position == "9", "Shift Tab submits position and moves backward in same row")
        guard let escapeEditor = table.currentEditor() as? NSTextView else { throw SettingsProbeFailure(description: "Escape content editor") }
        escapeEditor.string = "取消的内容"
        _ = coordinator.control(table, textView: escapeEditor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        try await Task.sleep(nanoseconds: 300_000_000)
        try require(model.phrases.first { $0.identifier == row.identifier }?.phrase == "行内合成短语" && table.editedRow < 0, "Escape discards a valid unsaved edit after deferred updates")
        table.editColumn(1, row: table.selectedRow, with: nil, select: true)
        guard let clickEditor = table.currentEditor() as? NSTextView, let otherField = model.searchField else { throw SettingsProbeFailure(description: "focus transfer fixture") }
        clickEditor.insertText("点击别处保存", replacementRange: NSRange(location: 0, length: clickEditor.string.utf16.count))
        try require(table.window?.makeFirstResponder(otherField) == true, "clicking elsewhere can end cell editing")
        try await Task.sleep(nanoseconds: 300_000_000)
        let focusSaved = model.backend.phraseRows().contains { $0.identifier == row.identifier && $0.phrase == "点击别处保存" }
        try require(table.editedRow < 0 && focusSaved, "focus transfer commits through native phrase storage: edited=\(table.editedRow)/\(table.editedColumn), saved=\(focusSaved), content=\(row.phrase)")
        let identifier = row.identifier
        guard let refreshed = model.phrases.first(where: { $0.identifier == identifier }) else { throw SettingsProbeFailure(description: "saved row survives deferred reload") }
        row = refreshed
        row.phrase = "行内合成短语"
        try require(model.commitPhrase(row), "restore synthetic phrase after focus transfer")
        setenv("HAOGOU_TABLE_BLOCK_PHRASE_SAVE", "1", 1)
        table.editColumn(1, row: table.selectedRow, with: nil, select: true)
        guard let failedEditor = table.currentEditor() as? NSTextView else { throw SettingsProbeFailure(description: "failed save editor") }
        failedEditor.string = "保存失败仍保留"
        _ = coordinator.control(table, textView: failedEditor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        try require(model.unsavedPhrases.contains(row.identifier) && row.phrase == "保存失败仍保留" && model.phraseError != nil, "failed save retains inline content: pending=\(model.unsavedPhrases.contains(row.identifier)) content=\(row.phrase) error=\(model.phraseError ?? "nil") edited=\(table.editedRow)/\(table.editedColumn)")
        model.loadPhrases()
        try require(model.phrases.contains { $0.identifier == row.identifier && $0.phrase == "保存失败仍保留" }, "reloading preserves unsaved content")
        unsetenv("HAOGOU_TABLE_BLOCK_PHRASE_SAVE")
        row.phrase = "行内合成短语"
        try require(model.commitPhrase(row) && !model.unsavedPhrases.contains(row.identifier), "retry saves pending edit")
        model.phraseQuery = "UITEST"
        try require(model.filteredPhrases.contains { $0.identifier == row.identifier }, "abbreviation search is case insensitive")
        model.phraseQuery = "合成短语"
        try require(model.filteredPhrases.contains { $0.identifier == row.identifier }, "search also matches phrase contents")
        model.phraseQuery = ""
        model.selectedPhrases = [row.identifier]
        setenv("HAOGOU_TABLE_CANCEL_DELETE", "1", 1)
        model.confirmDeletePhrases()
        try require(model.phrases.contains { $0.identifier == row.identifier }, "cancelled deletion retains phrase")
        unsetenv("HAOGOU_TABLE_CANCEL_DELETE")
        model.confirmDeletePhrases()
        try require(!model.phrases.contains { $0.identifier == row.identifier }, "confirmed delete removes selected phrase")
        model.addPhrase()
        try await wait("failed add mounts the current editor") {
            root.layoutSubtreeIfNeeded()
            return model.phraseTable?.window != nil && (model.phraseTable?.editedRow ?? -1) >= 0
        }
        table = model.phraseTable!
        guard let currentCoordinator = table.delegate as? PhrasesTable.Coordinator else {
            throw SettingsProbeFailure(description: "remounted phrase table delegate")
        }
        coordinator = currentCoordinator
        let failedAdd = model.phrases.last!
        guard let addEditor = table.currentEditor() as? NSTextView else { throw SettingsProbeFailure(description: "failed add editor") }
        addEditor.string = "failedadd"
        _ = coordinator.control(table, textView: addEditor, doCommandBy: #selector(NSResponder.insertTab(_:)))
        guard let addContent = table.currentEditor() as? NSTextView else { throw SettingsProbeFailure(description: "failed add content") }
        setenv("HAOGOU_TABLE_BLOCK_PHRASE_SAVE", "1", 1)
        addContent.string = "新增失败保留"
        _ = coordinator.control(table, textView: addContent, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        unsetenv("HAOGOU_TABLE_BLOCK_PHRASE_SAVE")
        try require(model.unsavedPhrases.contains(failedAdd.identifier) && !model.newPhraseIDs.contains(failedAdd.identifier), "failed native add stays pending rather than becoming an incomplete draft")
        model.selectedPhrases = [failedAdd.identifier]
        model.confirmDeletePhrases()
        try require(!model.backend.phraseRows().contains { $0.identifier == failedAdd.identifier }, "deleting failed add removes native pending record")
        model.addPhrase()
        try await wait("empty draft mounts the current editor") {
            root.layoutSubtreeIfNeeded()
            return model.phraseTable?.window != nil && (model.phraseTable?.editedRow ?? -1) >= 0
        }
        table = model.phraseTable!
        _ = table.finishEditing()
        model.discardIncompletePhrases()
        try require(model.newPhraseIDs.isEmpty, "incomplete draft is discarded when leaving row")
        report["inline_add_return_escape_tab_backtab_validation_search_delete_draft"] = true
        report["deferred_editor_focus_and_click_away_commit"] = true
        report["failed_edit_add_reload_retry_delete_retention"] = true
        try checkBackground()
    }

    func lifecycleSnapshot() throws -> [String: Any] {
        typealias Snapshot = @convention(c) () -> UnsafeMutablePointer<CChar>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "HaoGouLifecycleSnapshot"),
              let text = unsafeBitCast(symbol, to: Snapshot.self)() else {
            throw SettingsProbeFailure(description: "lifecycle snapshot entry exists")
        }
        defer { free(text) }
        return try JSONSerialization.jsonObject(with: Data(String(cString: text).utf8)) as! [String: Any]
    }

    func reloadNative(_ model: SettingsModel) async throws {
        try await Task.sleep(nanoseconds: 60_000_000)
        typealias Reload = @convention(c) () -> Void
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "HaoGouLifecycleReload") else {
            throw SettingsProbeFailure(description: "native reload entry exists")
        }
        unsafeBitCast(symbol, to: Reload.self)()
        model.reload()
    }

    func lifecycleSheet(_ key: String, model: SettingsModel, window: NSWindow) async throws {
        let before = (try lifecycleSnapshot()["sheets"] as? [[String: Any]])?.count ?? 0
        model.perform(key)
        let events = try lifecycleSnapshot()["sheets"] as! [[String: Any]]
        try require(events.count == before + 1 && events.last?["request"] as? Bool == true,
                    "\(key) sends exactly one native sheet request to the SwiftUI window")
        try checkBackground()
    }

    func lifecycle(_ controller: SettingsWindowController) async throws {
        let model = controller.model
        let window = controller.window!
        let full = environment["HAOGOU_LIFECYCLE_FULL"] == "1"
        let expectedCount = Int(environment["HAOGOU_LIFECYCLE_EXPECT_PHRASES"] ?? "0")!
        let initialSnapshot = try lifecycleSnapshot()
        try require(initialSnapshot["early_open_deferred"] as? Bool == true, "cold startup defers a reopen until native initialization completes")
        try require(initialSnapshot["native_ready"] as? Bool == true, "native pages, phrase manager and fuzzy sheet are ready without opening legacy pages")
        model.loadPhrases()
        try require(model.phrases.count == expectedCount, "cold load displays all synthetic existing phrases (expected \(expectedCount), got \(model.phrases.count))")
        try require(model.phrases.allSatisfy { $0.abbreviation.hasPrefix("htseed") }, "restart retains every seed and does not resurrect the deleted row")
        report["initial_phrase_count"] = model.phrases.count
        var checks: [[String: Any]] = []
        for page in [SettingsPage.statistics] + SettingsPage.groups.flatMap({ $0 }) {
            try await select(page, in: controller)
            for section in SettingsCatalog.sections(page) {
                for row in section.rows {
                    guard full, model.isVisible(row), let key = row.key else { continue }
                    if key == "smart.newWord" { model.toggle("smart.frequency").wrappedValue = false; model.reload() }
                    guard model.isEnabled(row) else { continue }
                    switch row.control {
                    case .toggle:
                        for value in [false, true] {
                            model.toggle(key).wrappedValue = value
                            try await reloadNative(model)
                            try require(model.toggle(key).wrappedValue == value, "\(key) keeps its requested toggle after disk reload")
                            checks.append(["page": page.rawValue, "key": key, "value": value, "passed": true])
                        }
                    case .menu, .segmented:
                        let titles = model.options(key)
                        for title in titles {
                            guard let index = model.options(key).firstIndex(of: title) else { continue }
                            model.choice(key).wrappedValue = index
                            try await reloadNative(model)
                            let state = model.state(key)!
                            report["last_setting"] = ["key": key, "expected": title, "actual": state.options.indices.contains(state.value) ? model.options(key)[state.value] : "missing"]
                            try require(state.options.indices.contains(state.value) && model.options(key)[state.value] == title,
                                        "\(key) keeps option \(title) after disk reload (actual \(state.options.indices.contains(state.value) ? model.options(key)[state.value] : "missing"))")
                            checks.append(["page": page.rawValue, "key": key, "option": title, "passed": true])
                        }
                    case .button:
                        try await lifecycleSheet(key, model: model, window: window)
                        checks.append(["page": page.rawValue, "key": key, "sheet_request": true, "passed": true])
                    default: break
                    }
                }
            }
            report["checks"] = checks
            if page == .general {
                model.toggle("menubar.count").wrappedValue = false
                UserDefaults.standard.removeObject(forKey: "HaoGouMenuCounterSource")
                try await reloadNative(model)
                try require(model.counterSource.wrappedValue == 1, "counter without a saved source defaults to cumulative")
                model.toggle("menubar.count").wrappedValue = true
                try await reloadNative(model)
                let defaultPrefs = try lifecycleSnapshot()["preferences"] as! [String: Any]
                try require(Int(defaultPrefs["keyInputStatStatusItem"] as? String ?? "-1")! & 6 == 4, "first counter enable writes the cumulative bit")
                for source in [1, 0] {
                    model.toggle("menubar.count").wrappedValue = true
                    model.counterSource.wrappedValue = source
                    model.toggle("menubar.countIcon").wrappedValue = false
                    try await reloadNative(model)
                    var prefs = try lifecycleSnapshot()["preferences"] as! [String: Any]
                    var bits = Int(prefs["keyInputStatStatusItem"] as? String ?? "-1")!
                    try require(bits & 6 == (source == 1 ? 4 : 2) && bits & 8 == 0, "counter selects the correct numeric bit independently of its icon")
                    model.toggle("menubar.count").wrappedValue = false
                    try await reloadNative(model)
                    prefs = try lifecycleSnapshot()["preferences"] as! [String: Any]
                    bits = Int(prefs["keyInputStatStatusItem"] as? String ?? "-1")!
                    let rows = SettingsCatalog.sections(.general).flatMap(\.rows)
                    try require(bits & 6 == 0 && !model.toggle("menubar.count").wrappedValue, "counter off clears both numeric bits")
                    try require(rows.filter { $0.id == "字数类型" || $0.id == "menubar.countIcon" }.allSatisfy { !model.isEnabled($0) }, "counter off disables source and icon rows")
                    model.toggle("menubar.count").wrappedValue = true
                    try await reloadNative(model)
                    try require(model.counterSource.wrappedValue == source, "counter restores the last selected source")
                }
                for value in [false, true] {
                    model.toggle("menubar.statusIcon").wrappedValue = value
                    try await reloadNative(model)
                    let prefs = try lifecycleSnapshot()["preferences"] as! [String: Any]
                    try require(prefs["keyStatusItem"] as? String == (value ? "1" : "0") && model.toggle("menubar.statusIcon").wrappedValue == value,
                                "status icon persists without an input process")
                }
                checks.append(["page": page.rawValue, "key": "menubar.count/source/icon/status", "passed": true])
            }
            if page == .pinyin && !full {
                model.choice("pinyin.mode").wrappedValue = 1
                model.toggle("fuzzy.enabled").wrappedValue = true
                model.reload()
                for key in ["pinyin.shuangpinScheme", "fuzzy.manage"] { try await lifecycleSheet(key, model: model, window: window) }
            }
            if page == .punctuation && !full {
                model.toggle("symbol.enabled").wrappedValue = true
                model.reload()
                try await lifecycleSheet("symbol.manage", model: model, window: window)
            }
            if page == .apps {
                for column in 0..<3 {
                    model.setScope(2, column: column)
                    try await lifecycleSheet(["apps.englishPunctuationList", "apps.hideInlineList", "apps.autoEnglishList"][column], model: model, window: window)
                }
                model.chooseApplications()
                let pickerEvents = try lifecycleSnapshot()["sheets"] as! [[String: Any]]
                try require(pickerEvents.last?["kind"] as? String == "applicationPicker", "application plus requests its picker sheet")
                model.backend.addApplicationURLs([URL(fileURLWithPath: "/System/Applications/Notes.app")])
                model.reloadApplications()
                model.setChecked(true, identifier: "com.apple.Notes", column: 0)
                model.selectedApplication = "com.apple.Notes"
                model.removeApplication()
                try require(!model.applications.contains { $0.identifier == "com.apple.Notes" }, "application minus removes the selected fixture")
                checks.append(["page": page.rawValue, "key": "scopes/lists/plus/minus", "passed": true])
            }
            if page == .phrases {
                model.loadPhrases()
                try require(model.phrases.count == expectedCount, "sidebar entry retains all existing phrases")
                setenv("HAOGOU_LIFECYCLE_FAIL_LOAD", "1", 1)
                model.loadPhrases()
                try require(model.phraseError != nil && model.phrases.count == expectedCount, "failed phrase load is visible and retains displayed data")
                unsetenv("HAOGOU_LIFECYCLE_FAIL_LOAD")
                model.loadPhrases()
                try require(model.phraseError == nil && model.phrases.count == expectedCount, "phrase load can recover without losing existing data")
                model.addPhrase()
                let draft = model.phrases.last!
                let initialCoordinator = PhrasesTable.Coordinator(model)
                initialCoordinator.tableViewSelectionDidChange(Notification(name: NSTableView.selectionDidChangeNotification, object: NSTableView()))
                try require(model.phrases.contains { $0.identifier == draft.identifier }, "initial empty selection cannot discard a newly added draft")
                try await wait("cold plus retains draft and starts abbreviation editing") {
                    window.contentView?.layoutSubtreeIfNeeded()
                    return model.phraseTable?.editedColumn == 0 && (model.phraseTable?.editedRow ?? -1) >= 0
                }
                let table = model.phraseTable!
                let coordinator = table.delegate as! PhrasesTable.Coordinator
                let editor = table.currentEditor() as! NSTextView
                editor.string = "htlifecycletest"
                _ = coordinator.control(table, textView: editor, doCommandBy: #selector(NSResponder.insertTab(_:)))
                let content = table.currentEditor() as! NSTextView
                content.string = "冷启动新增合成短语"
                _ = coordinator.control(table, textView: content, doCommandBy: #selector(NSResponder.insertNewline(_:)))
                try require(!model.newPhraseIDs.contains(draft.identifier) && model.phraseError == nil, "new row commits through the real editor: error=\(model.phraseError ?? "nil"), abbreviation=\(draft.abbreviation), content=\(draft.phrase), draft=\(model.newPhraseIDs.contains(draft.identifier)), edited=\(table.editedRow)/\(table.editedColumn)")
                model.loadPhrases()
                try require(model.phrases.contains { $0.identifier == draft.identifier && $0.abbreviation == "htlifecycletest" }, "saved phrase retains its row identity")
                try await wait("saved phrase reaches the current table snapshot") {
                    window.contentView?.layoutSubtreeIfNeeded()
                    return table.editedRow < 0 && coordinator.rows.count == expectedCount + 1
                        && coordinator.rows.contains { $0.identifier == draft.identifier }
                }
                let selectedIndex = coordinator.rows.firstIndex { $0.identifier == draft.identifier }!
                table.selectRowIndexes(IndexSet(integer: selectedIndex), byExtendingSelection: false)
                try require(model.selectedPhrases == [draft.identifier], "table selection targets the newly saved phrase")
                model.confirmDeletePhrases()
                let deletionEvents = try lifecycleSnapshot()["sheets"] as! [[String: Any]]
                try require(deletionEvents.last?["kind"] as? String == "confirmation", "phrase minus requests a confirmation sheet")
                try require(model.phrases.count == expectedCount, "confirmed deletion preserves every seed row")
                let failed = HaoGouPhraseRow()
                failed.identifier = UUID().uuidString
                failed.abbreviation = "htunwritten"
                failed.phrase = "未保存的合成短语"
                failed.position = "1"
                setenv("HAOGOU_LIFECYCLE_FAIL_WRITE", "1", 1)
                let failedSave = model.backend.savePhrase(failed)
                unsetenv("HAOGOU_LIFECYCLE_FAIL_WRITE")
                try require(failedSave != nil, "fault injection rejects a new phrase save")
                try require(model.backend.deletePhrases([failed.identifier]) == nil, "discarding an unwritten native add succeeds")
                model.loadPhrases()
                try require(model.phrases.count == expectedCount && model.phrases.allSatisfy { $0.abbreviation.hasPrefix("htseed") },
                            "discarding an unwritten add preserves all existing phrases")
                report["cold_plus_selection_edit_delete"] = true
                checks.append(["page": page.rawValue, "key": "existing/plus/selection/edit/minus", "passed": true])
            }
        }
        try await search("字数前显示图标", in: controller)
        try require(model.searchHits.contains { $0.row.key == "menubar.countIcon" }, "search includes the independent counter icon")
        report["checks"] = checks
        report["sheet_requests"] = try lifecycleSnapshot()["sheets"]
        report["input_process_required"] = false
        try checkBackground()
    }

    func lifecyclePresentation(_ controller: SettingsWindowController) async throws {
        let model = controller.model
        let window = controller.window!
        let allKeys = ["pinyin.shuangpinScheme", "fuzzy.manage", "symbol.manage", "apps.englishPunctuationList",
                    "apps.hideInlineList", "apps.autoEnglishList", "applications.plus", "phrases.minus", "restoreDefaults"]
        let keys = environment["HAOGOU_LIFECYCLE_PRESENT"] == "all" ? allKeys : [environment["HAOGOU_LIFECYCLE_PRESENT"]!]
        var results: [[String: Any]] = []
        for key in keys {
            report["presenting"] = key
            if key == "applications.plus" {
                try await select(.apps, in: controller)
                model.chooseApplications()
            } else if key == "phrases.minus" {
                try await select(.phrases, in: controller)
                model.loadPhrases()
                try require(!model.phrases.isEmpty, "confirmation fixture contains synthetic phrases")
                model.selectedPhrases = [model.phrases[0].identifier]
                model.confirmDeletePhrases()
            } else if key == "restoreDefaults" {
                model.backend.restoreAllDefaults()
            } else {
                let page: SettingsPage = key.hasPrefix("apps.") ? .apps : key == "symbol.manage" ? .punctuation : .pinyin
                try await select(page, in: controller)
                let prerequisite = ["pinyin.shuangpinScheme": "pinyin.mode", "fuzzy.manage": "fuzzy.enabled",
                                    "symbol.manage": "symbol.enabled", "apps.englishPunctuationList": "apps.englishPunctuation",
                                    "apps.hideInlineList": "apps.hideInline", "apps.autoEnglishList": "apps.autoEnglish"][key]!
                model.backend.setSettingValue(1, forKey: prerequisite)
                model.reload()
                model.perform(key)
            }
            try await wait("\(key) attaches an actual AppKit sheet") { window.attachedSheet?.sheetParent === window }
            try checkBackground()
            let sheet = window.attachedSheet!
            try require(sheet.isVisible, "\(key) sheet is visibly presented")
            results.append(["key": key, "attached": true, "visible": true, "passed": true])
            window.endSheet(sheet, returnCode: key == "applications.plus" ? .cancel : .alertSecondButtonReturn)
            sheet.orderOut(nil)
            try await wait("\(key) sheet closes") { window.attachedSheet == nil }
        }
        report["presentations"] = results
        report["sheet_events"] = try lifecycleSnapshot()["sheets"]
    }

    func run() async {
        do {
            guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "HaoGouSettingsUI" }),
                  let controller = window.windowController as? SettingsWindowController else {
                throw SettingsProbeFailure(description: "production Swift settings controller exists")
            }
            report["suite"] = suite
            if suite == "statistics" { try await statistics(controller) }
            else if suite == "lifecyclePresentation" { try await lifecyclePresentation(controller) }
            else if suite == "lifecycle" { try await lifecycle(controller) }
            else if suite == "tables" { try await tables(controller) }
            else if suite == "window" { try await self.window(controller) }
            else { try await navigation(controller) }
            try checkBackground()
            report["background_only"] = environment["HAOGOU_LIFECYCLE_FOREGROUND"] != "1"
            report["failures"] = failures
            report["passed"] = failures.isEmpty
        } catch {
            report["passed"] = false
            report["failure"] = String(describing: error)
            if suite.hasPrefix("lifecycle") { report["snapshot"] = try? lifecycleSnapshot() }
        }
        if environment["HAOGOU_LIFECYCLE_FOREGROUND"] == "1",
           let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "HaoGouLifecycleRestoreFocus") {
            typealias RestoreFocus = @convention(c) () -> Void
            unsafeBitCast(symbol, to: RestoreFocus.self)()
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
