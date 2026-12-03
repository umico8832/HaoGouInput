import AppKit
import SwiftUI

// 浅色深色跟随系统。设置页用系统分组表单；表格页和统计页的自绘卡片取同样的颜色（D7）。
// 自绘卡片照系统分组表单取色：卡片底色、行间细线、圆角都与表单一致，不加描边。
enum Palette {
    static let card = Color(nsColor: dynamic(light: NSColor(white: 0.973, alpha: 1),
                                             dark: NSColor(srgbRed: 0.145, green: 0.149, blue: 0.149, alpha: 1)))
    static let separatorColor = dynamic(light: NSColor(white: 0, alpha: 0.05), dark: NSColor(white: 1, alpha: 0.05))
    static let separator = Color(nsColor: separatorColor)
    static let cardRadius: CGFloat = 12

    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }
}

extension View {
    func cardBackground() -> some View {
        background(RoundedRectangle(cornerRadius: Palette.cardRadius, style: .continuous).fill(Palette.card))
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
            .safeAreaInset(edge: .bottom, spacing: 0) { AboutButton(model: model) }
        }
    }
}

// 关于不占侧栏分组，固定在侧栏底部。
private struct AboutButton: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let selected = model.query.isEmpty && model.page == .about
        Button { model.show(.about) } label: {
            Label {
                Text("关于\(model.backend.displayName())")
            } icon: {
                Image(systemName: "info.circle")
            }
            .font(.system(size: 12))
            .foregroundStyle(selected ? .primary : .secondary)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(selected ? Color.primary.opacity(0.08) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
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
                case .data: DataPage(model: model)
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
    }
}

// 自绘页面的滚动容器，边距与系统分组表单一致。
struct PageScroll<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                content
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 24)
        }
    }
}

// 不滚动的页面（表格自己滚动），布局与 PageScroll 对齐。外面仍套一层不滚动的 ScrollView，
// 标题栏才和其他页一样由滚动视图衬底，不出现单独的底色和分隔线。
struct PageFill<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                content
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 20)
            .containerRelativeFrame([.horizontal, .vertical], alignment: .top)
        }
        .scrollDisabled(true)
        .scrollIndicators(.never)
    }
}

// 仿系统分组表单的卡片，给表格页用：可选的组标题和组说明，与卡片内文字左对齐。
struct CardSection<Content: View>: View {
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 10)
            }
            VStack(spacing: 0) { content }
                .clipShape(RoundedRectangle(cornerRadius: Palette.cardRadius, style: .continuous))
                .cardBackground()
            if let footer {
                Text(footer)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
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
            .padding(.horizontal, 10)
            .frame(minHeight: 40)
            if divider {
                Rectangle().fill(Palette.separator).frame(height: 1).padding(.horizontal, 10)
            }
        }
    }
}

// 设置页直接用系统分组表单。依赖上级开关的行在上级关闭时收起。
private struct FormPage: View {
    @ObservedObject var model: SettingsModel
    let page: SettingsPage

    var body: some View {
        Form {
            ForEach(SettingsCatalog.sections(page)) { section in
                let rows = section.rows.filter(model.isShown)
                if !rows.isEmpty {
                    Section {
                        ForEach(rows) { NativeRow(model: model, row: $0) }
                    } header: {
                        Text(section.id)
                    } footer: {
                        if let footer = section.footer { Text(footer) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.revealSetting() }
        .onChange(of: model.revealedRow) { model.revealSetting() }
        .id(page)
    }
}

private struct NativeRow: View {
    @ObservedObject var model: SettingsModel
    let row: SettingRow

    var body: some View {
        control
            .disabled(!model.isEnabled(row))
            .background(SettingHighlight(model: model, id: row.id).padding(-6))
    }

    @ViewBuilder private var label: some View {
        Text(row.title)
        if let detail = row.detail { Text(detail) }
    }

    @ViewBuilder private var control: some View {
        switch row.control {
        case .toggle(let key):
            Toggle(isOn: model.toggle(key)) { label }
        case .segmented(let key):
            Picker(selection: model.choice(key)) {
                ForEach(Array(model.options(key).enumerated()), id: \.offset) { Text($0.element).tag($0.offset) }
            } label: { label }
            .pickerStyle(.segmented)
        case .menu(let key):
            Picker(selection: model.choice(key)) {
                ForEach(Array(model.options(key).enumerated()), id: \.offset) { Text($0.element).tag($0.offset) }
            } label: { label }
            .pickerStyle(.menu)
        case .button(let key, let title):
            LabeledContent { Button(title) { model.perform(key) } } label: { label }
        case .counterSource:
            Picker(selection: model.counterSource) {
                Text("今日输入").tag(0)
                Text("累计输入").tag(1)
            } label: { label }
            .pickerStyle(.menu)
        case .reference:
            EmptyView()
        }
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
            Form {
                Section("搜索结果") {
                    ForEach(hits) { hit in
                        Button { model.open(hit) } label: {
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
                                Spacer(minLength: 12)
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
            .formStyle(.grouped)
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
        .background(.bar)
        .overlay(alignment: .top) { Rectangle().fill(Palette.separator).frame(height: 1) }
    }
}

// MARK: 其他页面

// 只有标题的说明行，用在分组表单里。
private struct DetailLabel: View {
    let title: String
    var detail: String? = nil

    var body: some View {
        Text(title)
        if let detail { Text(detail) }
    }
}

private struct DataPage: View {
    @ObservedObject var model: SettingsModel

    private static let dateFormat: DateFormatter = {
        let format = DateFormatter()
        format.dateStyle = .medium
        format.timeStyle = .short
        format.doesRelativeDateFormatting = true
        return format
    }()

    var body: some View {
        let rows = Dictionary(uniqueKeysWithValues: SettingsCatalog.sections(.data).flatMap(\.rows).map { ($0.id, $0) })
        Form {
            Section {
                LabeledContent("上次备份") {
                    Text(model.lastBackup.map(Self.dateFormat.string(from:)) ?? "还没有备份")
                }
                .background(SettingHighlight(model: model, id: "上次备份").padding(-6))
                LabeledContent {
                    Button("备份…") { model.backend.exportBackup() }
                } label: { DetailLabel(title: "备份", detail: rows["备份"]?.detail) }
                .background(SettingHighlight(model: model, id: "备份").padding(-6))
                LabeledContent {
                    Button("恢复…") { model.backend.importBackup() }
                } label: { DetailLabel(title: "从备份恢复", detail: rows["从备份恢复"]?.detail) }
                .background(SettingHighlight(model: model, id: "从备份恢复").padding(-6))
            } header: {
                Text("备份")
            } footer: {
                Text("备份和恢复时会暂时关闭设置窗口。恢复前会先在数据文件夹的 Backups 里留一份现有数据。备份文件不加密，请妥善保管。")
            }
            Section {
                LabeledContent("数据文件夹") {
                    Button("在访达中显示") { model.backend.revealDataFolder() }
                }
                .background(SettingHighlight(model: model, id: "数据文件夹").padding(-6))
                LabeledContent {
                    Button("恢复…") { model.backend.restoreAllDefaults() }
                } label: { DetailLabel(title: "恢复全部默认设置", detail: "所有设置项回到初始值") }
                .background(SettingHighlight(model: model, id: "恢复全部默认设置").padding(-6))
            }
        }
        .formStyle(.grouped)
        .onAppear {
            model.refreshLastBackup()
            model.revealSetting()
        }
        .onChange(of: model.revealedRow) { model.revealSetting() }
    }
}

private struct GuardPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let row = SettingsCatalog.sections(.inputSourceGuard)[0].rows[0]
        Form {
            Section {
                LabeledContent {
                    Button("打开设置…") { model.backend.openInputSourceGuard() }
                } label: { DetailLabel(title: row.title, detail: row.detail) }
                .background(SettingHighlight(model: model, id: row.id).padding(-6))
            } footer: {
                Text("需要在“系统设置 › 隐私与安全性 › 辅助功能”里允许好狗输入源保持。不自动换回的应用和临时暂停在它的设置窗口里调整。")
            }
        }
        .formStyle(.grouped)
        .onAppear { model.revealSetting() }
        .onChange(of: model.revealedRow) { model.revealSetting() }
    }
}

private struct AboutPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                LabeledContent("版本") {
                    Text(model.backend.versionDescription()).textSelection(.enabled)
                }
                .background(SettingHighlight(model: model, id: "版本").padding(-6))
                LabeledContent("输入引擎") {
                    Text(model.backend.engineVersion()).textSelection(.enabled)
                }
                .background(SettingHighlight(model: model, id: "输入引擎").padding(-6))
                LabeledContent {
                    Text("不联网")
                } label: { DetailLabel(title: "网络", detail: "输入、学习和统计只在本机处理") }
                .background(SettingHighlight(model: model, id: "网络").padding(-6))
            } header: {
                VStack(spacing: 6) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 72, height: 72)
                    Text(model.backend.displayName())
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 10)
            }
        }
        .formStyle(.grouped)
        .onAppear { model.revealSetting() }
        .onChange(of: model.revealedRow) { model.revealSetting() }
    }
}
