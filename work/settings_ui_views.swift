import AppKit
import SwiftUI

private let contentMaxWidth: CGFloat = 620

// MARK: 侧栏

struct SettingsSidebar: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(spacing: 0) {
            SearchField(model: model)
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
            List(selection: model.sidebarSelection) {
                Section {
                    ForEach(SettingsPage.primary) { SidebarRow(page: $0).tag($0) }
                }
                Section {
                    ForEach(SettingsPage.secondary) { SidebarRow(page: $0).tag($0) }
                }
            }
            .listStyle(.sidebar)
        }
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
    }
}

// 正文最宽 620 居中，窗口更宽时两侧留白。
private struct ContentColumn<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: contentMaxWidth)
            .frame(maxWidth: .infinity)
    }
}

private struct FormPage: View {
    @ObservedObject var model: SettingsModel
    let page: SettingsPage

    var body: some View {
        ContentColumn {
            Form {
                ForEach(SettingsCatalog.sections(page)) { section in
                    let rows = section.rows.filter(model.isVisible)
                    if !rows.isEmpty {
                        Section {
                            ForEach(rows) { row in
                                SettingRowView(model: model, row: row)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(Color.accentColor.opacity(model.highlightedRow == row.id ? 0.16 : 0))
                                            .padding(.horizontal, -8)
                                            .padding(.vertical, -4)
                                    )
                                    .background(RowAnchor(id: row.id, anchors: model.rowAnchors))
                            }
                        } header: {
                            Text(section.id)
                        } footer: {
                            if let footer = section.footer {
                                Text(footer)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
        .onAppear { reveal() }
        .onChange(of: model.revealedRow) { _ in reveal() }
        .id(page)
    }

    private func reveal() {
        guard let target = model.revealedRow else { return }
        DispatchQueue.main.async {
            scroll(to: target)
            model.highlightedRow = target
            // 从搜索跳转时新页面可能还没排好版，锚点位置会变，排版后再滚一次。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                if model.revealedRow == target { scroll(to: target) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                withAnimation(.easeOut(duration: 0.6)) { if model.highlightedRow == target { model.highlightedRow = nil } }
                if model.revealedRow == target { model.revealedRow = nil }
            }
        }
    }

    // 把行滚到可见区域中间；靠近顶部或底部的行由 AppKit 收在边界内。
    private func scroll(to id: String) {
        guard let anchor = model.rowAnchors.object(forKey: id as NSString),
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

private struct RowAnchor: NSViewRepresentable {
    let id: String
    let anchors: NSMapTable<NSString, NSView>

    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { anchors.setObject(view, forKey: id as NSString) }
}

private struct RowLabel: View {
    let row: SettingRow

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.title)
            if let detail = row.detail {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct SettingRowView: View {
    @ObservedObject var model: SettingsModel
    let row: SettingRow

    var body: some View {
        control.disabled(!model.isEnabled(row))
    }

    @ViewBuilder private var control: some View {
        switch row.control {
        case .toggle(let key):
            Toggle(isOn: model.toggle(key)) { RowLabel(row: row) }
                .toggleStyle(.switch)
        case .segmented(let key):
            LabeledContent {
                Picker(row.title, selection: model.choice(key)) { optionItems(key) }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
            } label: { RowLabel(row: row) }
        case .menu(let key):
            LabeledContent {
                Picker(row.title, selection: model.choice(key)) { optionItems(key) }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
            } label: { RowLabel(row: row) }
        case .button(let key, let title):
            LabeledContent {
                Button(title) { model.perform(key) }
            } label: { RowLabel(row: row) }
        case .theme:
            LabeledContent {
                Picker(row.title, selection: model.themeBinding) {
                    Text("浅色").tag(0)
                    Text("深色").tag(1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            } label: { RowLabel(row: row) }
        case .counterSource:
            LabeledContent {
                Picker(row.title, selection: model.counterSource) {
                    Text("今日输入").tag(0)
                    Text("累计输入").tag(1)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            } label: { RowLabel(row: row) }
        case .reference:
            EmptyView()
        }
    }

    private func optionItems(_ key: String) -> some View {
        ForEach(Array(model.options(key).enumerated()), id: \.offset) { Text($0.element).tag($0.offset) }
    }
}

private struct SearchResults: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let hits = model.searchHits
        if hits.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(.tertiary)
                Text("没有找到相关设置")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentColumn {
                Form {
                    Section {
                        ForEach(hits) { hit in
                            Button { model.open(hit) } label: {
                                HStack(spacing: 10) {
                                    PageIcon(page: hit.page, size: 22)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(hit.row.title).foregroundStyle(.primary)
                                        if hit.row.title != hit.page.title {
                                            Text(hit.section.isEmpty || hit.section == hit.page.title
                                                 ? hit.page.title : hit.page.title + " › " + hit.section)
                                                .font(.callout)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        Text("“\(model.query)”的搜索结果")
                    }
                }
                .formStyle(.grouped)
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
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
    }
}

// MARK: 自定义页面

private struct StatisticsPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        GeometryReader { geometry in
            let width = min(geometry.size.width, contentMaxWidth + 40)
            ScrollView {
                NativeView(view: model.backend.statisticsView())
                    .frame(width: width, height: model.backend.statisticsHeight(forWidth: width))
                    .frame(maxWidth: .infinity)
            }
        }
        .onAppear { model.backend.refreshStatistics() }
    }
}

private struct NativeView: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private struct ActionCard: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(tint.gradient)
                .frame(width: 36, height: 36)
                .overlay {
                    Image(systemName: symbol)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }
}

private struct BackupPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        ContentColumn {
            Form {
                Section {
                    ActionCard(symbol: "square.and.arrow.up", tint: Color(nsColor: .systemBlue),
                               title: "导出备份",
                               detail: "把个人词库、学习记录、自定义短语、设置、统计和应用规则保存为一个 .haogoubackup 文件。")
                    ActionCard(symbol: "square.and.arrow.down", tint: Color(nsColor: .systemOrange),
                               title: "从备份恢复",
                               detail: "会替换当前的全部用户数据。恢复前会先自动备份现有数据，并让输入法保存后退出。")
                    HStack {
                        Spacer()
                        Button("打开备份与恢复…") { model.backend.openBackup() }
                            .buttonStyle(.borderedProminent)
                    }
                } footer: {
                    Text("备份不包含程序本体。文件带完整性校验，但不加密，请妥善保管。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
    }
}

private struct GuardPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        ContentColumn {
            Form {
                Section {
                    LabeledContent {
                        HStack(spacing: 8) {
                            PendingTag()
                            Button("打开设置…") { model.backend.openInputSourceGuard() }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("在指定应用中恢复好狗输入法")
                            Text("系统在这些应用里切回 ABC 时，自动换回好狗。")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    Text("这项功能还没有完成真实键盘验收，自动恢复暂时锁住。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
    }
}

private struct PendingTag: View {
    var body: some View {
        Text("待验收")
            .font(.caption.weight(.medium))
            .foregroundStyle(Color(nsColor: .systemOrange))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(nsColor: .systemOrange).opacity(0.15), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

private struct AboutPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        // 放进滚动视图，标题栏分隔线与其他页面一样只在滚动时出现。
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 80, height: 80)
                    Text(model.backend.displayName())
                        .font(.title2.weight(.semibold))
                    Text("版本 \(model.backend.versionDescription()) · 输入引擎 \(model.backend.engineVersion())")
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Text("所有输入、学习与统计都只在本机处理，不联网。")
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Button("打开数据文件夹") { model.backend.revealDataFolder() }
                        Button("恢复全部默认设置…") { model.confirmingRestore = true }
                    }
                    .padding(.top, 14)
                }
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
        .confirmationDialog("恢复全部默认设置？", isPresented: $model.confirmingRestore) {
            Button("恢复默认设置", role: .destructive) { model.backend.restoreAllDefaults() }
        } message: {
            Text("所有设置项会回到初始值。")
        }
    }
}
