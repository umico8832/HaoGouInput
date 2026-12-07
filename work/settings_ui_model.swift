import AppKit
import Combine
import SwiftUI

// 侧栏页面，分组和顺序见 docs/design/settings-redesign.md。
enum SettingsPage: String, CaseIterable, Identifiable {
    case general, pinyin, punctuation, shortcuts, apps, phrases
    case statistics, data, inputSourceGuard, about

    var id: String { rawValue }

    // 读取记住的页面；已合并掉的旧页面落到接手它的页面。
    init?(stored: String) {
        switch stored {
        case "english": self = .punctuation
        case "backup": self = .data
        default: self.init(rawValue: stored)
        }
    }

    var title: String {
        switch self {
        case .general: return "通用"
        case .pinyin: return "拼音与智能"
        case .punctuation: return "标点与格式"
        case .shortcuts: return "快捷键"
        case .apps: return "应用规则"
        case .phrases: return "自定义短语"
        case .statistics: return "输入统计"
        case .data: return "数据"
        case .inputSourceGuard: return "输入源保持"
        case .about: return "关于"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .pinyin: return "character.textbox"
        case .punctuation: return "textformat"
        case .shortcuts: return "command"
        case .apps: return "square.grid.2x2.fill"
        case .phrases: return "text.quote"
        case .statistics: return "chart.bar.fill"
        case .data: return "externaldrive.fill"
        case .inputSourceGuard: return "arrow.left.arrow.right"
        case .about: return "info"
        }
    }

    // 系统会把文字类 SF Symbol 按语言换成中文字形，这几页用固定字形。
    var glyph: String? {
        switch self {
        case .pinyin: return "拼"
        case .punctuation: return "标"
        default: return nil
        }
    }

    var tint: Color {
        switch self {
        case .general, .about: return Color(nsColor: .systemGray)
        case .pinyin: return Color(nsColor: .systemOrange)
        case .punctuation: return Color(nsColor: .systemGreen)
        case .shortcuts: return Color(nsColor: .systemIndigo)
        case .apps, .statistics: return Color(nsColor: .systemBlue)
        case .phrases: return Color(nsColor: .systemPink)
        case .data: return Color(red: 0.39, green: 0.45, blue: 0.55)
        case .inputSourceGuard: return Color(nsColor: .systemPurple)
        }
    }

    // 输入统计是侧栏顶部的概览卡片，关于在侧栏底部，都不在分组里。
    static let groups: [[SettingsPage]] = [
        [.general, .pinyin, .punctuation, .shortcuts],
        [.apps, .phrases],
        [.data, .inputSourceGuard],
    ]
}

enum SettingControl {
    case toggle(String)
    case segmented(String)
    case menu(String)
    case button(String, String)
    case counterSource
    // 自定义页面里的条目，只用于搜索定位。
    case reference
}

struct SettingRow: Identifiable {
    let id: String
    let title: String
    var detail: String? = nil
    let control: SettingControl
    // 上级设置取这个值时才显示本行，例如开了“显示输入字数”才显示字数类型。
    var parent: (key: String, value: Int)? = nil

    init(_ title: String, _ control: SettingControl, detail: String? = nil, parent: (key: String, value: Int)? = nil) {
        self.title = title
        self.control = control
        self.detail = detail
        self.parent = parent
        switch control {
        case .toggle(let key), .segmented(let key), .menu(let key), .button(let key, _): id = key
        default: id = title
        }
    }

    var key: String? {
        switch control {
        case .toggle(let key), .segmented(let key), .menu(let key), .button(let key, _): return key
        default: return nil
        }
    }
}

struct SettingSection: Identifiable {
    let id: String
    var footer: String? = nil
    let rows: [SettingRow]

    init(_ header: String, footer: String? = nil, _ rows: [SettingRow]) {
        id = header
        self.footer = footer
        self.rows = rows
    }
}

// 各页条目。设置键与原生控件的对应关系以 settings_ui_bridge.mm 的 Entries 为准。
enum SettingsCatalog {
    static func sections(_ page: SettingsPage) -> [SettingSection] {
        switch page {
        case .general:
            return [
                SettingSection("默认状态", [
                    SettingRow("中英文", .segmented("default.language")),
                    SettingRow("简繁体", .segmented("default.script")),
                    SettingRow("全半角", .segmented("default.width")),
                ]),
                SettingSection("菜单栏", [
                    SettingRow("显示输入状态图标", .toggle("menubar.statusIcon")),
                    SettingRow("显示输入字数", .toggle("menubar.count")),
                    SettingRow("字数类型", .counterSource, parent: ("menubar.count", 1)),
                    SettingRow("字数前显示图标", .toggle("menubar.countIcon"), parent: ("menubar.count", 1)),
                ]),
                SettingSection("输入提示", [
                    SettingRow("切换中英文时提示", .menu("notice.style")),
                ]),
                SettingSection("键盘", [
                    SettingRow("键盘布局", .menu("keyboard.layout")),
                ]),
            ]
        case .pinyin:
            return [
                SettingSection("拼音方案", [
                    SettingRow("输入方式", .segmented("pinyin.mode")),
                    SettingRow("双拼方案", .button("pinyin.shuangpinScheme", "设置…"), parent: ("pinyin.mode", 1)),
                    SettingRow("双拼时同时支持全拼", .toggle("pinyin.shuangpinWithQuanpin"), parent: ("pinyin.mode", 1)),
                    SettingRow("超级简拼", .toggle("pinyin.superJianpin"), detail: "输入 zg 得到“中国”"),
                ]),
                SettingSection("模糊音", [
                    SettingRow("启用模糊音", .toggle("fuzzy.enabled")),
                    SettingRow("模糊音规则", .button("fuzzy.manage", "设置…"), parent: ("fuzzy.enabled", 1)),
                ]),
                SettingSection("智能输入", [
                    SettingRow("上下文调频", .toggle("smart.context")),
                    SettingRow("动态调频", .toggle("smart.frequency")),
                    SettingRow("动态组词", .toggle("smart.composite")),
                    SettingRow("拆分输入", .toggle("smart.split")),
                    SettingRow("V 模式", .toggle("smart.vmode"), detail: "以 v 开头输入数字、日期和计算"),
                    SettingRow("Tab 筛选模式", .toggle("smart.tabFilter")),
                ]),
                SettingSection("学习", [
                    SettingRow("记录新词", .toggle("smart.newWord"), detail: "关闭“动态调频”后可单独设置"),
                ]),
            ]
        case .punctuation:
            return [
                SettingSection("标点", [
                    SettingRow("智能调整数字后的标点", .toggle("punct.smartNumber"), detail: "如 3.14 的句点保持半角"),
                ]),
                SettingSection("符号替换", [
                    SettingRow("启用符号替换", .toggle("symbol.enabled")),
                    SettingRow("替换规则", .button("symbol.manage", "设置…"), parent: ("symbol.enabled", 1)),
                ]),
                SettingSection("排版", [
                    SettingRow("中英文、数字之间加空格", .toggle("format.autoSpace")),
                    SettingRow("英文单词之间加空格", .toggle("english.space"), detail: "用于英文输入法"),
                ]),
            ]
        case .shortcuts:
            return [
                SettingSection("状态切换", [
                    SettingRow("中英文", .menu("key.language")),
                    SettingRow("简繁体", .menu("key.script")),
                    SettingRow("全半角", .menu("key.width")),
                    SettingRow("中英文标点", .menu("key.punctuation")),
                ]),
                SettingSection("候选翻页", [
                    SettingRow("逗号 / 句号", .toggle("page.comma")),
                    SettingRow("减号 / 等号", .toggle("page.minus")),
                    SettingRow("左右中括号", .toggle("page.bracket")),
                    SettingRow("Tab / ⇧Tab", .toggle("page.tab")),
                    SettingRow("上下方向键", .toggle("page.arrows")),
                ]),
                SettingSection("快捷功能", [
                    SettingRow("切换英文输入法", .menu("key.english")),
                    SettingRow("选择第二、三候选", .menu("key.quickCandidate")),
                ]),
            ]
        case .apps:
            return [SettingSection("规则", [
                SettingRow("英文标点", .reference), SettingRow("隐藏行内拼音", .reference),
                SettingRow("自动切换到英文", .reference),
                SettingRow("浏览器地址栏默认使用英文", .toggle("apps.browserEnglish")),
                SettingRow("按应用调整", .reference),
            ])]
        case .phrases:
            return [SettingSection("自定义短语", [
                SettingRow("启用自定义短语", .toggle("phrase.enabled")),
                SettingRow("启用内置默认短语", .toggle("phrase.builtin")),
                SettingRow("我的短语", .reference),
            ])]
        case .statistics:
            return [SettingSection("", [
                SettingRow("今天输入字数", .reference), SettingRow("本月输入字数", .reference),
                SettingRow("累计输入字数", .reference), SettingRow("输入活动热力图", .reference),
            ])]
        case .data:
            return [
                SettingSection("备份", [
                    SettingRow("上次备份", .reference),
                    SettingRow("备份", .reference),
                    SettingRow("从备份恢复", .reference),
                ]),
                SettingSection("", [SettingRow("导入搜狗词库", .reference, detail: "选择搜狗输入法导出的 .bin 文件，词会加到现有词库里")]),
                SettingSection("数据", [SettingRow("数据文件夹", .reference), SettingRow("恢复全部默认设置", .reference)]),
                SettingSection("", [SettingRow("卸载好狗输入法", .reference)]),
            ]
        case .inputSourceGuard:
            return [SettingSection("", [SettingRow("自动换回好狗输入法", .reference, detail: "系统切成 ABC 时换回好狗"), SettingRow("不自动换回的应用", .reference)])]
        case .about:
            return [SettingSection("", [SettingRow("版本", .reference), SettingRow("输入引擎", .reference), SettingRow("项目主页", .reference)])]
        }
    }
}

struct SearchHit: Identifiable {
    let page: SettingsPage
    let row: SettingRow
    let section: String
    var id: String { page.rawValue + "/" + row.id + "/" + row.title }
}

@MainActor
final class SettingsModel: ObservableObject {
    let backend: HaoGouSettingsBackend
    @Published var backupPaused = false
    @Published private(set) var states: [String: HaoGouSettingState] = [:]
    @Published private(set) var message: String?
    @Published var page: SettingsPage {
        didSet {
            UserDefaults.standard.set(page.rawValue, forKey: Self.pageDefaultsKey)
            // 应用规则页按规则范围决定有没有表格，进页前先读好，第一帧不会按空规则画成没有表格的样子。
            if page == .apps, page != oldValue { reloadApplications() }
            guard page != oldValue, !navigatingHistory else { return }
            backStack.append(oldValue)
            forwardStack.removeAll()
        }
    }
    // 工具栏前进后退用的浏览记录，只在窗口打开期间有效。
    @Published private(set) var backStack: [SettingsPage] = []
    @Published private(set) var forwardStack: [SettingsPage] = []
    private var navigatingHistory = false
    @Published private(set) var statistics = StatisticsSnapshot()
    @Published private(set) var lastBackup: Date?
    @Published var statisticsYear: Int?
    @Published var hoveredDay: String?
    @Published var hoveredMonth: String?
    @Published var heatmapWidth: CGFloat = 560
    // 热力图出场动画的开始时间，放完清空，平时画面不逐帧刷新。
    @Published private(set) var heatmapRevealStart: Date?
    @Published var query = ""
    // 从搜索结果跳转时要滚动并短暂高亮的条目。
    @Published var revealedRow: String?
    @Published var highlightedRow: String?
    // 命令行工具链没有 SwiftUI 宏插件，视图不用 @State，临时界面状态放在这里。
    @Published var applicationRules: [HaoGouApplicationRule] = []
    @Published var applications: [HaoGouApplicationRow] = []
    @Published var applicationError: String?
    @Published var selectedApplication: String?
    @Published var showUninstalledApps = false
    @Published var phrases: [HaoGouPhraseRow] = []
    @Published var phraseQuery = ""
    @Published var phraseError: String?
    var lastPhraseLoadError: String?
    @Published var selectedPhrases = Set<String>()
    var unsavedPhrases = Set<String>()
    var newPhraseIDs = Set<String>()
    weak var phraseTable: PhraseTableView?
    var pendingPhraseFocus: String?
    weak var searchField: NSSearchField?
    // 每行背后的 AppKit 锚点。分组表单会重新包装行视图，ScrollViewReader 找不到行，搜索跳转靠锚点滚动。
    let rowAnchors = NSMapTable<NSString, NSView>.strongToWeakObjects()
    private var observer: AnyCancellable?
    private var statisticsObserver: AnyCancellable?
    private var activationObserver: AnyCancellable?

    // 只记住窗口停留的页面，属于窗口状态，不进输入法配置。
    private static let pageDefaultsKey = "HaoGouSettingsUIPage"

    init(backend: HaoGouSettingsBackend) {
        self.backend = backend
        page = UserDefaults.standard.string(forKey: Self.pageDefaultsKey).flatMap(SettingsPage.init(stored:)) ?? .statistics
        observer = NotificationCenter.default.publisher(for: Notification.Name("HaoGouSettingsStatesDidChange"))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reload() }
        statisticsObserver = NotificationCenter.default.publisher(for: Notification.Name("HaoGouSettingsStatisticsDidChange"))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reloadStatistics() }
        // 备份在单独的程序里完成，回到设置时刷新上次备份时间。
        activationObserver = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.refreshLastBackup() }
        reload()
        refreshStatistics()
    }

    // 请求输入进程写出最新字数；写完后桥接层发通知，届时重新读取。
    func refreshStatistics() {
        guard !backupPaused else { return }
        backend.refreshStatistics()
        reloadStatistics()
    }

    func reloadStatistics() {
        guard !backupPaused else { return }
        statistics = StatisticsSnapshot(backend.statisticsSnapshot())
    }

    func revealHeatmap() {
        let start = Date()
        heatmapRevealStart = start
        DispatchQueue.main.asyncAfter(deadline: .now() + HeatmapReveal.total + 0.1) { [weak self] in
            if self?.heatmapRevealStart == start { self?.heatmapRevealStart = nil }
        }
    }

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    func goBack() { moveInHistory(from: &backStack, to: &forwardStack) }
    func goForward() { moveInHistory(from: &forwardStack, to: &backStack) }

    private func moveInHistory(from source: inout [SettingsPage], to destination: inout [SettingsPage]) {
        guard let target = source.last, phraseTable?.finishEditing() != false else { return }
        source.removeLast()
        destination.append(page)
        query = ""
        searchField?.stringValue = ""
        revealedRow = nil
        navigatingHistory = true
        page = target
        navigatingHistory = false
    }

    func resumeAfterBackup(_ restored: Bool) {
        if restored {
            loadStates()
            message = backend.statusMessage()
            selectedApplication = nil
            applicationError = nil
            // 原生名单对象在读取行时更新“所有应用”开关，再取范围才是恢复后的值。
            applications = backend.applicationRows()
            applicationRules = backend.applicationRules()
            selectedPhrases.removeAll()
            phrases.removeAll()
            phraseError = nil
            loadPhrases()
            statistics = StatisticsSnapshot(backend.statisticsSnapshot())
        }
        if page == .data { lastBackup = backend.lastBackupDate }
        backupPaused = false
    }

    func reload() {
        guard !backupPaused else { return }
        loadStates()
        message = backend.statusMessage()
        refreshLastBackup()
        if page == .apps { reloadApplications() }
        if page == .phrases { loadPhrases() }
    }

    // 桌面状态栏和菜单栏的功能重复，设置里不再提供；以前开着的（含重置和恢复备份后），读到时关掉。
    // 原生开关停用时设不进去，但仍会发状态通知，再来这里就会反复重读，所以只在开关可用时关。
    private func loadStates() {
        states = backend.settingStates()
        if let bar = states["desktop.bar"], bar.available, bar.enabled, bar.value == 1 {
            backend.setSettingValue(0, forKey: "desktop.bar")
            states = backend.settingStates()
        }
    }

    func refreshLastBackup() {
        guard !backupPaused, page == .data else { return }
        let date = backend.lastBackupDate
        if lastBackup != date { lastBackup = date }
    }

    func state(_ key: String) -> HaoGouSettingState? { states[key] }

    func isVisible(_ row: SettingRow) -> Bool {
        switch row.control {
        case .reference: return false
        case .counterSource: return state("menubar.today")?.available == true && state("menubar.total")?.available == true
        default:
            guard let key = row.key, let state = state(key), state.available else { return false }
            // 原生菜单还没填充时只有 nib 占位项（Item 1…），不展示。
            if state.kind == .choice, !state.options.isEmpty,
               state.options.allSatisfy({ $0.hasPrefix("Item ") }) { return false }
            return true
        }
    }

    // 页面上显示的行：可用，且上级设置打开。搜索仍按 isVisible 找得到被收起的行。
    func isShown(_ row: SettingRow) -> Bool {
        guard isVisible(row) else { return false }
        guard let parent = row.parent else { return true }
        return state(parent.key)?.value == parent.value
    }

    // 搜索跳转的目标：行被收起时落到它的上级设置。
    func revealTarget(_ row: SettingRow) -> String {
        guard !isShown(row), let parent = row.parent else { return row.id }
        return parent.key
    }

    func isEnabled(_ row: SettingRow) -> Bool {
        switch row.control {
        case .counterSource:
            return state("menubar.count")?.value == 1 && state("menubar.today")?.enabled == true
        case .toggle("menubar.countIcon"):
            return state("menubar.count")?.value == 1 && state("menubar.countIcon")?.enabled == true
        default: return row.key.flatMap { state($0)?.enabled } ?? false
        }
    }

    func toggle(_ key: String) -> Binding<Bool> {
        Binding(get: { self.state(key)?.value == 1 },
                set: { self.backend.setSettingValue($0 ? 1 : 0, forKey: key) })
    }

    func choice(_ key: String) -> Binding<Int> {
        Binding(get: { self.state(key)?.value ?? -1 },
                set: { self.backend.setSettingValue($0, forKey: key) })
    }

    func options(_ key: String) -> [String] {
        // 原生菜单把“禁用快捷键”作为一项，界面里简写。
        (state(key)?.options ?? []).map { $0 == "禁用快捷键" ? "禁用" : $0 }
    }

    // 菜单栏字数的“今日 / 累计”在原生页是两个单选按钮。
    var counterSource: Binding<Int> {
        Binding(get: {
            if self.state("menubar.total")?.value == 1 { return 1 }
            if self.state("menubar.today")?.value == 1 { return 0 }
            return UserDefaults.standard.string(forKey: "HaoGouMenuCounterSource") == "menubar.today" ? 0 : 1
        },
                set: { self.backend.setSettingValue(1, forKey: $0 == 1 ? "menubar.total" : "menubar.today") })
    }

    func perform(_ key: String) { backend.performSettingAction(key) }

    var sidebarSelection: Binding<SettingsPage?> {
        Binding(get: { self.query.isEmpty ? self.page : nil },
                set: { page in if let page { self.show(page) } })
    }

    // 侧栏和底部“关于”共用的切页入口。
    func show(_ page: SettingsPage) {
        guard phraseTable?.finishEditing() != false else { return }
        query = ""
        revealedRow = nil
        self.page = page
    }

    func open(_ hit: SearchHit) {
        query = ""
        searchField?.stringValue = ""
        page = hit.page
        revealedRow = revealTarget(hit.row)
    }

    var searchHits: [SearchHit] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return [] }
        var hits: [SearchHit] = []
        for page in SettingsPage.allCases {
            if page.title.localizedCaseInsensitiveContains(needle) {
                hits.append(SearchHit(page: page, row: SettingRow(page.title, .reference), section: ""))
            }
            for section in SettingsCatalog.sections(page) {
                for row in section.rows where row.title.localizedCaseInsensitiveContains(needle)
                    || (row.detail?.localizedCaseInsensitiveContains(needle) ?? false)
                    || section.id.localizedCaseInsensitiveContains(needle) {
                    if case .reference = row.control {} else if !isVisible(row) { continue }
                    hits.append(SearchHit(page: page, row: row, section: section.id))
                }
            }
        }
        return hits
    }

    func focusSearch() {
        guard let field = searchField else { return }
        field.window?.makeFirstResponder(field)
    }
}
