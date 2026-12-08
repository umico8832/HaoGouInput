import AppKit
import SwiftUI
import UniformTypeIdentifiers

// 浅色深色跟随系统。设置都用系统分组表单；只有表格和统计这类表单画不了的才自绘卡片（D7）。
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
        .disabled(model.backupPaused)
    }
}

// 关于不占侧栏分组，固定在侧栏底部。
private struct AboutButton: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let selected = model.query.isEmpty && model.page == .about
        Button { model.show(.about) } label: {
            Label {
                Text("关于")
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
        .disabled(model.backupPaused)
    }
}

// 统计页的滚动容器，边距与系统分组表单一致。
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

// 设置里的时间一律写成 2026-12-05 15:08，24 小时制，不用“昨天”这类相对说法。
enum SettingsTimeFormat {
    private static let format: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = .current
        format.dateFormat = "yyyy-MM-dd HH:mm"
        return format
    }()

    static func string(from date: Date) -> String { format.string(from: date) }
}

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
    @State private var uninstalling = false
    @State private var importing = false

    private var settingsWindow: NSWindow? {
        NSApp.windows.first(where: { $0.identifier?.rawValue == "HaoGouSettingsUI" })
    }

    // 导入结果跟备份、恢复一样用提示框告诉用户，不只在页面上留一行字。
    private func showResult(_ title: String, _ text: String) {
        guard let window = settingsWindow else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "好")
        alert.beginSheetModal(for: window)
    }

    private func chooseDictionary() {
        presentOpenPanel({ panel in
            panel.message = "在搜狗输入法的偏好设置里，从“词库 → 中文用户词库 → 导出”得到 .bin 文件"
            panel.prompt = "导入"
            panel.allowedContentTypes = [UTType(filenameExtension: "bin") ?? .data]
            panel.allowsMultipleSelection = false
        }, onSelection: { urls in
            if let url = urls.first { importDictionary(url) }
        })
    }

    // 原生导入没有进度，导入期间和备份一样把窗口置灰，备份、恢复也就点不了。
    private func importDictionary(_ url: URL) {
        importing = true
        model.backupPaused = true
        HaoGouImportChineseDictionary(url) { added, error in
            importing = false
            model.backupPaused = false
            if let error {
                showResult("没能导入", error.localizedDescription)
            } else {
                showResult("词库已导入", (added.map { "加入了 \($0.intValue) 个词。" } ?? "")
                           + "搜狗词库里的词已加到好狗现有的词库里，打字时就能用到。")
            }
        }
    }

    // 确认后由卸载工具弹管理员密码框；成功时设置自己退出，取消时什么都不变。
    private func confirmUninstall() {
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "HaoGouSettingsUI" }),
              window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "卸载好狗输入法？"
        alert.informativeText = "词库、学习记录、短语和输入统计默认保留，重新安装后可以继续使用。卸载需要输入管理员密码。"
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "同时删除个人数据（移到废纸篓）"
        alert.suppressionButton?.state = .off
        alert.addButton(withTitle: "卸载").hasDestructiveAction = true
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            let trashData = alert.suppressionButton?.state == .on
            uninstalling = true
            Task { @MainActor in
                let result = await SettingsUninstaller.uninstall(trashData: trashData)
                uninstalling = false
                if case .failure(let message) = result { showUninstallFailure(message, in: window) }
            }
        }
    }

    private func showUninstallFailure(_ message: String, in window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = "没能卸载"
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.beginSheetModal(for: window)
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("上次备份") {
                    Text(model.lastBackup.map(SettingsTimeFormat.string(from:)) ?? "还没有备份")
                }
                .background(SettingHighlight(model: model, id: "上次备份").padding(-6))
                LabeledContent("备份") {
                    Button("备份…") { model.backend.exportBackup() }
                }
                .background(SettingHighlight(model: model, id: "备份").padding(-6))
                LabeledContent("从备份恢复") {
                    Button("恢复…") { model.backend.importBackup() }
                }
                .background(SettingHighlight(model: model, id: "从备份恢复").padding(-6))
            } header: {
                Text("备份")
            }
            Section {
                LabeledContent {
                    if importing {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("正在导入…").foregroundStyle(.secondary)
                        }
                    } else {
                        Button("导入…") { chooseDictionary() }
                    }
                } label: {
                    Text("导入搜狗词库")
                    Text("选择搜狗输入法导出的 .bin 文件，词会加到现有词库里")
                }
                .background(SettingHighlight(model: model, id: "导入搜狗词库").padding(-6))
            }
            Section {
                LabeledContent("数据文件夹") {
                    Button("在访达中显示") { model.backend.revealDataFolder() }
                }
                .background(SettingHighlight(model: model, id: "数据文件夹").padding(-6))
                LabeledContent("恢复全部默认设置") {
                    Button("重置…") { model.backend.restoreAllDefaults() }
                }
                .background(SettingHighlight(model: model, id: "恢复全部默认设置").padding(-6))
            }
            Section {
                LabeledContent("卸载好狗输入法") {
                    HStack(spacing: 8) {
                        if uninstalling { ProgressView().controlSize(.small) }
                        Button("卸载…") { confirmUninstall() }
                            .disabled(uninstalling)
                    }
                }
                .background(SettingHighlight(model: model, id: "卸载好狗输入法").padding(-6))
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

// 开关、暂停、名单和授权都发给输入源保持辅助程序执行，页面只显示它回传的状态。
private struct GuardPage: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var client = SettingsGuardClient()
    @State private var selection: String?

    private enum Status { case failed(String), stopped, needsPermission, paused, on }

    // 没权限时开关关着也要显示，开启前得先授权；读不到状态时给重试。
    private var status: Status? {
        guard client.loaded else { return client.error.map(Status.failed) }
        if !client.accessibilityGranted { return .needsPermission }
        guard client.enabled else { return nil }
        if !client.running { return .stopped }
        return client.paused ? .paused : .on
    }

    // 状态行已经说明的错误不在卡片下面重复。
    private var footerError: String? {
        guard client.loaded, let error = client.error else { return nil }
        return client.accessibilityGranted || !error.contains("辅助功能") ? error : nil
    }

    var body: some View {
        let row = SettingsCatalog.sections(.inputSourceGuard)[0].rows[0]
        FormTablePage {
            Section {
                Toggle(isOn: Binding(get: { client.enabled }, set: { client.setEnabled($0) })) {
                    Text(row.title)
                    if let detail = row.detail { Text(detail) }
                }
                .disabled(!client.loaded)
                .background(SettingHighlight(model: model, id: row.id).padding(-6))
                if let status {
                    LabeledContent("状态") { statusControl(status) }
                }
                if client.enabled, let miss = client.lastMiss {
                    LabeledContent("上次没换回") {
                        Text("\(miss.appName) · \(miss.reason) · \(SettingsTimeFormat.string(from: miss.date))")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(miss.detail ?? "")
                    }
                }
            } footer: {
                if let error = footerError {
                    Text(error).foregroundStyle(.red)
                }
            }
        } below: {
            if client.loaded && client.enabled {
                TableCard(title: "不自动换回的应用", height: client.excluded.isEmpty ? 84 : nil) {
                    EmptyView()
                } table: {
                    GuardExcludedTable(client: client, selection: $selection)
                        .overlay {
                            if client.excluded.isEmpty { EmptyTableMessage(title: "点 ＋ 添加") }
                        }
                } footer: {
                    BarButton(symbol: "plus", help: "添加应用") { chooseApplications() }
                    BarButton(symbol: "minus", help: "移除选中的应用") {
                        if let selection { client.remove(bundleID: selection) }
                        selection = nil
                    }
                    .disabled(selection == nil)
                    Spacer()
                }
                .background(SettingHighlight(model: model, id: "不自动换回的应用"))
            }
        }
        .onAppear {
            client.refresh()
            model.revealSetting()
        }
        .onDisappear { client.disconnect() }
        // 从系统设置授权回来时重新读一次状态。
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in client.refresh() }
        .onChange(of: model.revealedRow) { model.revealSetting() }
    }

    private func statusControl(_ status: Status) -> some View {
        let (text, color, action, perform): (String, Color, String, () -> Void) = switch status {
        case .failed(let message): (message, Color(nsColor: .systemRed), "重试", client.refresh)
        case .stopped: ("没在运行", Color(nsColor: .systemRed), "重试", client.refresh)
        case .needsPermission: ("需要辅助功能权限", Color(nsColor: .systemOrange), "授权…", client.requestAccessibility)
        case .paused: ("已暂停", Color(nsColor: .systemOrange), "继续", client.resume)
        case .on: ("已开启", Color(nsColor: .systemGreen), "暂停", client.pause)
        }
        return HStack(spacing: 10) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(text).foregroundStyle(.secondary).lineLimit(1)
            }
            Button(action, action: perform)
        }
    }

    private func chooseApplications() {
        presentApplicationPicker { urls in
            for url in urls { client.add(appURL: url) }
        }
    }
}

private struct GuardExcludedTable: NSViewRepresentable {
    @ObservedObject var client: SettingsGuardClient
    @Binding var selection: String?
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.identifier = NSUserInterfaceItemIdentifier("HaoGouGuardExcludedTable")
        table.rowHeight = 30
        table.allowsColumnResizing = false
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("app"))
        column.title = "不自动换回的应用"
        column.width = 300
        column.minWidth = 110
        column.maxWidth = 2000
        table.addTableColumn(column)
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        let scroll = makeCardTable(table, headerInset: 12)
        table.headerView = nil
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        context.coordinator.parent = self
        context.coordinator.updating = true
        defer { context.coordinator.updating = false }
        table.reloadData()
        table.sizeToFit()
        if let selection, let index = client.excluded.firstIndex(where: { $0.bundleID == selection }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        } else { table.deselectAll(nil) }
    }
    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: GuardExcludedTable
        var updating = false
        init(_ parent: GuardExcludedTable) { self.parent = parent }
        func numberOfRows(in tableView: NSTableView) -> Int { parent.client.excluded.count }
        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table = notification.object as? NSTableView else { return }
            let rows = parent.client.excluded
            parent.selection = rows.indices.contains(table.selectedRow) ? rows[table.selectedRow].bundleID : nil
        }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
            let rows = parent.client.excluded
            guard rows.indices.contains(index) else { return nil }
            let app = rows[index]
            let label = NSTextField(labelWithString: app.displayName)
            label.lineBreakMode = .byTruncatingMiddle
            label.toolTip = app.bundleID
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let icon = NSImageView(image: app.icon)
            icon.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 20), icon.heightAnchor.constraint(equalToConstant: 20)])
            let stack = NSStackView(views: [icon, label])
            stack.spacing = 8
            return stack
        }
    }
}

private struct AboutPage: View {
    @ObservedObject var model: SettingsModel
    @State private var copied = false

    // 离线保护拦着打开网页，主页只给文字和复制，不做成链接。
    private static let homepage = "github.com/umico8832/HaoGouInput"

    var body: some View {
        Form {
            Section {
                LabeledContent("版本") {
                    Text(model.backend.versionDescription()).textSelection(.enabled)
                }
                .background(SettingHighlight(model: model, id: "版本").padding(-6))
                LabeledContent("输入引擎") {
                    Text("搜狗 \(model.backend.engineVersion())").textSelection(.enabled)
                }
                .background(SettingHighlight(model: model, id: "输入引擎").padding(-6))
                LabeledContent("项目主页") {
                    HStack(spacing: 6) {
                        Text(Self.homepage).textSelection(.enabled)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("https://" + Self.homepage, forType: .string)
                            copied = true
                        } label: {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .frame(width: 14)
                        }
                        .buttonStyle(.borderless)
                        .help(copied ? "已复制" : "复制地址")
                    }
                }
                .background(SettingHighlight(model: model, id: "项目主页").padding(-6))
            } header: {
                VStack(spacing: 6) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 72, height: 72)
                    Text(model.backend.displayName())
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("搜狗输入引擎 · 全新设置界面 · 去除联网和冗余功能")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 10)
            } footer: {
                Text("个人自用输入法，免费分享")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 14)
            }
        }
        .formStyle(.grouped)
        .onAppear { model.revealSetting() }
        .onChange(of: model.revealedRow) { model.revealSetting() }
    }
}
