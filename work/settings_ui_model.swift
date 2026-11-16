import AppKit
import Combine
import SwiftUI

// 侧栏页面，分组和顺序见 docs/design/settings-redesign.md。
enum SettingsPage: String, CaseIterable, Identifiable {
    case general, pinyin, punctuation, shortcuts, apps, phrases, english
    case statistics, backup, inputSourceGuard, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "通用"
        case .pinyin: return "拼音与智能"
        case .punctuation: return "标点与格式"
        case .shortcuts: return "快捷键"
        case .apps: return "应用规则"
        case .phrases: return "自定义短语"
        case .english: return "英文输入法"
        case .statistics: return "输入统计"
        case .backup: return "备份与恢复"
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
        case .english: return "textformat.abc"
        case .statistics: return "chart.bar.fill"
        case .backup: return "clock.arrow.circlepath"
        case .inputSourceGuard: return "arrow.left.arrow.right"
        case .about: return "info"
        }
    }

    // 系统会把文字类 SF Symbol 按语言换成中文字形，这几页用固定字形。
    var glyph: String? {
        switch self {
        case .pinyin: return "拼"
        case .punctuation: return "标"
        case .english: return "A"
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
        case .english: return Color(nsColor: .systemTeal)
        case .backup: return Color(red: 0.39, green: 0.45, blue: 0.55)
        case .inputSourceGuard: return Color(nsColor: .systemPurple)
        }
    }

    // 输入统计是侧栏顶部的概览卡片，不在分组里。
    static let groups: [[SettingsPage]] = [
        [.general, .pinyin, .punctuation, .shortcuts, .english],
        [.apps, .phrases],
        [.backup, .inputSourceGuard, .about],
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

    init(_ title: String, _ control: SettingControl, detail: String? = nil) {
        self.title = title
        self.control = control
        self.detail = detail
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
                SettingSection("默认状态", footer: "切换到好狗输入法时使用的初始状态。", [
                    SettingRow("中英文", .segmented("default.language")),
                    SettingRow("简繁体", .segmented("default.script")),
                    SettingRow("全半角", .segmented("default.width")),
                ]),
                SettingSection("菜单栏", [
                    SettingRow("显示输入状态图标", .toggle("menubar.statusIcon")),
                    SettingRow("显示输入字数", .toggle("menubar.count")),
                    SettingRow("字数类型", .counterSource),
                    SettingRow("字数前显示图标", .toggle("menubar.countIcon")),
                ]),
                SettingSection("输入提示", footer: "开启桌面状态栏后才能调整不透明度。", [
                    SettingRow("切换中英文时提示", .menu("notice.style")),
                    SettingRow("桌面状态栏", .toggle("desktop.bar"), detail: "在桌面上显示可拖动的输入状态小窗"),
                    SettingRow("状态栏不透明度", .menu("desktop.opacity")),
                ]),
            ]
        case .pinyin:
            return [
                SettingSection("拼音方案", [
                    SettingRow("输入方式", .segmented("pinyin.mode")),
                    SettingRow("双拼方案", .button("pinyin.shuangpinScheme", "设置…"), detail: "选择双拼后可用"),
                    SettingRow("双拼时同时支持全拼", .toggle("pinyin.shuangpinWithQuanpin")),
                    SettingRow("超级简拼", .toggle("pinyin.superJianpin"), detail: "例如输入 zg 得到“中国”"),
                ]),
                SettingSection("模糊音", [
                    SettingRow("启用模糊音", .toggle("fuzzy.enabled")),
                    SettingRow("模糊音规则", .button("fuzzy.manage", "设置…")),
                ]),
                SettingSection("智能输入", [
                    SettingRow("上下文调频", .toggle("smart.context")),
                    SettingRow("动态调频", .toggle("smart.frequency")),
                    SettingRow("动态组词", .toggle("smart.composite")),
                    SettingRow("拆分输入", .toggle("smart.split")),
                    SettingRow("V 模式", .toggle("smart.vmode"), detail: "以 v 开头输入数字、日期和计算"),
                    SettingRow("Tab 筛选模式", .toggle("smart.tabFilter")),
                ]),
                SettingSection("学习", footer: "学习数据只保存在本机，可在“备份与恢复”中导出。", [
                    SettingRow("记录新词", .toggle("smart.newWord"), detail: "关闭“动态调频”后可单独设置"),
                ]),
            ]
        case .punctuation:
            return [
                SettingSection("标点", [
                    SettingRow("智能调整数字后的标点", .toggle("punct.smartNumber"), detail: "例如 3.14 中的句点保持半角"),
                ]),
                SettingSection("符号替换", [
                    SettingRow("启用符号替换", .toggle("symbol.enabled")),
                    SettingRow("替换规则", .button("symbol.manage", "设置…")),
                ]),
                SettingSection("排版", [
                    SettingRow("中文与英文、数字之间加空格", .toggle("format.autoSpace")),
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
                SettingSection("键盘", [
                    SettingRow("键盘布局", .menu("keyboard.layout")),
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
        case .english:
            return [
                SettingSection("英文输入法", [
                    SettingRow("在英文单词之间自动添加空格", .toggle("english.space")),
                ]),
            ]
        case .statistics:
            return [SettingSection("", [
                SettingRow("今天输入字数", .reference), SettingRow("本月输入字数", .reference),
                SettingRow("累计输入字数", .reference), SettingRow("输入活动热力图", .reference),
            ])]
        case .backup:
            return [SettingSection("", [SettingRow("导出备份", .reference), SettingRow("从备份恢复", .reference)])]
        case .inputSourceGuard:
            return [SettingSection("", [SettingRow("自动换回好狗输入法", .reference, detail: "系统把输入法切成 ABC 时，在普通输入框里自动换回好狗。")])]
        case .about:
            return [SettingSection("", [
                SettingRow("版本", .reference), SettingRow("输入引擎", .reference),
                SettingRow("打开数据文件夹", .reference), SettingRow("恢复全部默认设置", .reference),
            ])]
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
    @Published private(set) var states: [String: HaoGouSettingState] = [:]
    @Published private(set) var message: String?
    @Published var page: SettingsPage {
        didSet {
            UserDefaults.standard.set(page.rawValue, forKey: Self.pageDefaultsKey)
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
    @Published var statisticsYear: Int?
    @Published var hoveredDay: String?
    @Published var heatmapWidth: CGFloat = 560
    @Published var query = ""
    // 从搜索结果跳转时要滚动并短暂高亮的条目。
    @Published var revealedRow: String?
    @Published var highlightedRow: String?
    // 命令行工具链没有 SwiftUI 宏插件，视图不用 @State，临时界面状态放在这里。
    @Published var applicationRules: [HaoGouApplicationRule] = []
    @Published var applications: [HaoGouApplicationRow] = []
    @Published var applicationError: String?
    @Published var selectedApplication: String?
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

    // 只记住窗口停留的页面，属于窗口状态，不进输入法配置。
    private static let pageDefaultsKey = "HaoGouSettingsUIPage"

    init(backend: HaoGouSettingsBackend) {
        self.backend = backend
        page = UserDefaults.standard.string(forKey: Self.pageDefaultsKey).flatMap(SettingsPage.init(rawValue:)) ?? .statistics
        observer = NotificationCenter.default.publisher(for: Notification.Name("HaoGouSettingsStatesDidChange"))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reload() }
        statisticsObserver = NotificationCenter.default.publisher(for: Notification.Name("HaoGouSettingsStatisticsDidChange"))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reloadStatistics() }
        reload()
        refreshStatistics()
    }

    // 请求输入进程写出最新字数；写完后桥接层发通知，届时重新读取。
    func refreshStatistics() {
        backend.refreshStatistics()
        reloadStatistics()
    }

    func reloadStatistics() {
        statistics = StatisticsSnapshot(backend.statisticsSnapshot())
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

    func reload() {
        states = backend.settingStates()
        message = backend.statusMessage()
        if page == .apps { reloadApplications() }
        if page == .phrases { loadPhrases() }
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
                set: { page in
                    guard let page, self.phraseTable?.finishEditing() != false else { return }
                    self.query = ""
                    self.revealedRow = nil
                    self.page = page
                })
    }

    func open(_ hit: SearchHit) {
        query = ""
        searchField?.stringValue = ""
        page = hit.page
        revealedRow = hit.row.id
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
