import AppKit
import SwiftUI

private let contentMaxWidth: CGFloat = 640

// 只有深色：窗口、侧栏和正文同一个纯黑底，内容放在深灰卡片里。
enum Palette {
    static let background = Color.black
    static let card = Color(white: 0.11)
    static let cardBorder = Color.white.opacity(0.06)
    static let separator = Color.white.opacity(0.09)
}

extension View {
    func cardBackground(radius: CGFloat = 10) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Palette.card))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Palette.cardBorder))
    }
}

// MARK: 侧栏

struct SettingsSidebar: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(spacing: 0) {
            SearchField(model: model)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            List(selection: model.sidebarSelection) {
                Section {
                    OverviewRow(model: model).tag(SettingsPage.statistics)
                }
                ForEach(Array(SettingsPage.groups.enumerated()), id: \.offset) { _, group in
                    Section {
                        ForEach(group) { SidebarRow(page: $0).tag($0) }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
        }
        .background(Palette.background.ignoresSafeArea())
    }
}

// 侧栏顶部的概览卡片，点开是输入统计。
private struct OverviewRow: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.backend.displayName())
                    .font(.system(size: 13, weight: .semibold))
                Text(model.statistics.today.map { "今天 \(StatisticsCalendar.number($0)) 字" } ?? "输入统计")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 5)
    }
}

private struct SidebarRow: View {
    let page: SettingsPage

    var body: some View {
        Label {
            Text(page.title)
        } icon: {
            PageIcon(page: page, size: 20)
        }
    }
}

struct PageIcon: View {
    let page: SettingsPage
    let size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(page.tint.gradient)
            .frame(width: size, height: size)
            .overlay {
                Group {
                    if let glyph = page.glyph {
                        Text(glyph).font(.system(size: size * 0.56, weight: .bold, design: .rounded))
                    } else {
                        Image(systemName: page.symbol).font(.system(size: size * 0.52, weight: .semibold))
                    }
                }
                .foregroundStyle(.white)
            }
    }
}

private struct SearchField: NSViewRepresentable {
    @ObservedObject var model: SettingsModel

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "搜索"
        field.sendsSearchStringImmediately = true
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        model.searchField = field
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        if field.stringValue != model.query { field.stringValue = model.query }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    @MainActor final class Coordinator: NSObject {
        let model: SettingsModel
        init(model: SettingsModel) { self.model = model }
        @objc func changed(_ sender: NSSearchField) {
            model.revealedRow = nil
            model.query = sender.stringValue
        }
    }
}

// MARK: 正文

struct SettingsContent: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Group {
            if !model.query.trimmingCharacters(in: .whitespaces).isEmpty {
                SearchResults(model: model)
            } else {
                switch model.page {
                case .apps: ApplicationsPage(model: model)
                case .phrases: PhrasesPage(model: model)
                case .statistics: StatisticsPage(model: model)
                case .backup: BackupPage(model: model)
                case .inputSourceGuard: GuardPage(model: model)
                case .about: AboutPage(model: model)
                default: FormPage(model: model, page: model.page)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let message = model.message {
                StatusBanner(text: message)
            }
        }
        .background(Palette.background.ignoresSafeArea())
        // 标题栏透明，滚动的内容不能从标题和按钮底下透出来，用同色底挡住。
        .overlay(alignment: .top) {
            GeometryReader { geometry in
                Palette.background
                    .frame(height: geometry.safeAreaInsets.top)
                    .offset(y: -geometry.safeAreaInsets.top)
            }
            .frame(height: 0)
            .allowsHitTesting(false)
        }
    }
}

// 自定义页面的滚动容器：正文最宽 640 居中，窗口更宽时两侧留白。
struct PageScroll<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                content
            }
            .padding(.horizontal, 24)
            .padding(.top, 10)
            .padding(.bottom, 28)
            .frame(maxWidth: contentMaxWidth)
            .frame(maxWidth: .infinity)
        }
    }
}

// 不滚动的页面（表格自己滚动），布局与 PageScroll 对齐。
struct PageFill<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            content
        }
        .padding(.horizontal, 24)
        .padding(.top, 10)
        .padding(.bottom, 20)
        .frame(maxWidth: contentMaxWidth, maxHeight: .infinity, alignment: .top)
        .frame(maxWidth: .infinity)
    }
}

// 与分组表单同样的卡片：可选的组标题和组说明，与卡片内文字左对齐。
struct CardSection<Content: View>: View {
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 12)
            }
            VStack(spacing: 0) { content }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .cardBackground()
            if let footer {
                Text(footer)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
            }
        }
    }
}

struct CardRow<Label: View, Control: View>: View {
    var divider = true
    @ViewBuilder let label: Label
    @ViewBuilder let control: Control

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                label
                Spacer(minLength: 12)
                control
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            if divider {
                Rectangle().fill(Palette.separator).frame(height: 1).padding(.leading, 12)
            }
        }
    }
}

private struct FormPage: View {
    @ObservedObject var model: SettingsModel
    let page: SettingsPage

    var body: some View {
        PageScroll {
            ForEach(SettingsCatalog.sections(page)) { section in
                let rows = section.rows.filter(model.isVisible)
                if !rows.isEmpty {
                    CardSection(title: section.id, footer: section.footer) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            SettingRowView(model: model, row: row, divider: index < rows.count - 1)
                        }
                    }
                }
            }
        }
        .onAppear { model.revealSetting() }
        .onChange(of: model.revealedRow) { _ in model.revealSetting() }
        .id(page)
    }
}

@MainActor
extension SettingsModel {
    func revealSetting() {
        guard let target = revealedRow else { return }
        DispatchQueue.main.async {
            self.scrollToSetting(target)
            self.highlightedRow = target
            // 从搜索跳转时新页面可能还没排好版，锚点位置会变，排版后再滚一次。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                if self.revealedRow == target { self.scrollToSetting(target) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                withAnimation(.easeOut(duration: 0.6)) { if self.highlightedRow == target { self.highlightedRow = nil } }
                if self.revealedRow == target { self.revealedRow = nil }
            }
        }
    }

    // 把行滚到可见区域中间；靠近顶部或底部的行由 AppKit 收在边界内。
    private func scrollToSetting(_ id: String) {
        guard let anchor = rowAnchors.object(forKey: id as NSString),
              let scrollView = anchor.enclosingScrollView, let document = scrollView.documentView else { return }
        var rect = anchor.convert(anchor.bounds, to: document)
        let visible = scrollView.contentView.bounds.height - scrollView.contentView.contentInsets.top
        rect = rect.insetBy(dx: 0, dy: -max(0, (visible - rect.height) / 2))
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.allowsImplicitAnimation = true
            document.scrollToVisible(rect)
        }
    }
}

struct RowAnchor: NSViewRepresentable {
    let id: String
    let anchors: NSMapTable<NSString, NSView>

    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { anchors.setObject(view, forKey: id as NSString) }
}

struct SettingHighlight: View {
    @ObservedObject var model: SettingsModel
    let id: String

    var body: some View {
        Rectangle()
            .fill(Color.accentColor.opacity(model.highlightedRow == id ? 0.16 : 0))
            .background(RowAnchor(id: id, anchors: model.rowAnchors))
    }
}

struct RowLabel: View {
    let title: String
    var detail: String? = nil

    init(row: SettingRow) {
        title = row.title
        detail = row.detail
    }

    init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let detail {
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, detail == nil ? 0 : 6)
    }
}

struct SettingRowView: View {
    @ObservedObject var model: SettingsModel
    let row: SettingRow
    var divider = true

    var body: some View {
        let enabled = model.isEnabled(row)
        CardRow(divider: divider) {
            RowLabel(row: row).opacity(enabled ? 1 : 0.45)
        } control: {
            control.disabled(!enabled)
        }
        .background(SettingHighlight(model: model, id: row.id))
    }

    @ViewBuilder private var control: some View {
        switch row.control {
        case .toggle(let key):
            Toggle(row.title, isOn: model.toggle(key))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        case .segmented(let key):
            Picker(row.title, selection: model.choice(key)) {
                ForEach(Array(model.options(key).enumerated()), id: \.offset) { Text($0.element).tag($0.offset) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        case .menu(let key):
            InlineMenu(title: row.title,
                       options: model.options(key).enumerated().map { ($0.element, $0.offset) },
                       selection: model.choice(key))
        case .button(let key, let title):
            Button(title) { model.perform(key) }
        case .counterSource:
            InlineMenu(title: row.title, options: [("今日输入", 0), ("累计输入", 1)], selection: model.counterSource)
        case .reference:
            EmptyView()
        }
    }
}

private struct SearchResults: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let hits = model.searchHits
        if hits.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.tertiary)
                Text("没有找到“\(model.query)”")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            PageScroll {
                CardSection(title: "搜索结果") {
                    ForEach(Array(hits.enumerated()), id: \.element.id) { index, hit in
                        Button { model.open(hit) } label: {
                            CardRow(divider: index < hits.count - 1) {
                                HStack(spacing: 10) {
                                    PageIcon(page: hit.page, size: 22)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(hit.row.title).foregroundStyle(.primary)
                                        if hit.row.title != hit.page.title {
                                            Text(hit.section.isEmpty || hit.section == hit.page.title
                                                 ? hit.page.title : hit.page.title + " › " + hit.section)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .padding(.vertical, 7)
                            } control: {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

private struct StatusBanner: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(text)
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color(white: 0.09))
        .overlay(alignment: .top) { Rectangle().fill(Palette.separator).frame(height: 1) }
    }
}

// MARK: 其他页面

private struct FeatureIcon: View {
    let symbol: String
    let tint: Color

    var body: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(tint.gradient)
            .frame(width: 32, height: 32)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
            }
    }
}

private struct BackupPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        PageScroll {
            CardSection(footer: "备份不包含程序本体。文件带完整性校验，但不加密，请妥善保管。") {
                CardRow {
                    HStack(spacing: 12) {
                        FeatureIcon(symbol: "square.and.arrow.up", tint: Color(nsColor: .systemBlue))
                        RowLabel("导出备份", detail: "把个人词库、学习记录、自定义短语、设置、统计和应用规则保存为一个 .haogoubackup 文件。")
                    }
                    .background(SettingHighlight(model: model, id: "导出备份").padding(-6))
                } control: { EmptyView() }
                CardRow {
                    HStack(spacing: 12) {
                        FeatureIcon(symbol: "square.and.arrow.down", tint: Color(nsColor: .systemOrange))
                        RowLabel("从备份恢复", detail: "替换当前的全部用户数据。恢复前先自动备份现有数据，并让输入法保存后退出。")
                    }
                    .background(SettingHighlight(model: model, id: "从备份恢复").padding(-6))
                } control: { EmptyView() }
                CardRow(divider: false) {
                    Text("导出和恢复在单独的窗口里进行。").foregroundStyle(.secondary)
                } control: {
                    Button("打开备份与恢复…") { model.backend.openBackup() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

private struct GuardPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        PageScroll {
            CardSection(footer: "需要在“系统设置 › 隐私与安全性 › 辅助功能”里允许好狗输入源保持；不自动换回的应用和临时暂停在设置窗口里调整。") {
                CardRow(divider: false) {
                    HStack(spacing: 12) {
                        FeatureIcon(symbol: "arrow.left.arrow.right", tint: Color(nsColor: .systemPurple))
                        RowLabel("自动换回好狗输入法", detail: "系统把输入法切成 ABC 时，在普通输入框里自动换回好狗。")
                    }
                    .background(SettingHighlight(model: model, id: "自动换回好狗输入法").padding(-6))
                } control: {
                    HStack(spacing: 8) {
                        PendingTag()
                        Button("打开设置…") { model.backend.openInputSourceGuard() }
                    }
                }
            }
        }
    }
}

private struct PendingTag: View {
    var body: some View {
        Text("待验收")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color(nsColor: .systemOrange))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(nsColor: .systemOrange).opacity(0.15), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

private struct AboutPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        PageScroll {
            VStack(spacing: 6) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 72, height: 72)
                Text(model.backend.displayName())
                    .font(.system(size: 20, weight: .semibold))
                Text("版本 \(model.backend.versionDescription())")
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 12)
            .padding(.bottom, 4)
            CardSection {
                CardRow {
                    RowLabel("输入引擎")
                } control: {
                    Text(model.backend.engineVersion()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                CardRow {
                    RowLabel("网络")
                } control: {
                    Text("不联网，输入、学习和统计只在本机处理").foregroundStyle(.secondary)
                }
                CardRow {
                    RowLabel("数据文件夹")
                } control: {
                    Button("在访达中显示") { model.backend.revealDataFolder() }
                }
                .background(SettingHighlight(model: model, id: "打开数据文件夹"))
                CardRow(divider: false) {
                    RowLabel("恢复全部默认设置", detail: "所有设置项回到初始值")
                } control: {
                    Button("恢复…") { model.backend.restoreAllDefaults() }
                }
                .background(SettingHighlight(model: model, id: "恢复全部默认设置"))
            }
        }
    }
}
