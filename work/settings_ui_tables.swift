import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
func presentApplicationPicker(onSelection: @escaping ([URL]) -> Void) {
    presentOpenPanel({ panel in
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
    }, onSelection: onSelection)
}

// 选择窗口以 sheet 挂在设置窗口上。
@MainActor
func presentOpenPanel(_ configure: (NSOpenPanel) -> Void, onSelection: @escaping ([URL]) -> Void) {
    guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "HaoGouSettingsUI" }),
          window.attachedSheet == nil else { return }
    let screen = window.screen
    let origin = window.frame.origin
    var dragged = false
    let observer = NotificationCenter.default.addObserver(forName: NSWindow.willMoveNotification, object: window, queue: .main) { _ in
        if NSEvent.pressedMouseButtons & 1 != 0 { dragged = true }
    }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = false
    configure(panel)
    panel.beginSheetModal(for: window) { response in
        NotificationCenter.default.removeObserver(observer)
        // 靠近屏幕边缘时，AppKit 会平移母窗口给较宽的选择器让位。
        if !dragged, window.screen == screen, window.frame.origin != origin {
            window.setFrameOrigin(origin)
        }
        if response == .OK { onSelection(panel.urls) }
    }
}

@MainActor
extension SettingsModel {
    func reloadApplications() {
        applicationRules = backend.applicationRules()
        applications = backend.applicationRows()
    }

    func setScope(_ value: Int, column: Int) {
        applicationError = backend.setApplicationScope(value, column: column)
        reloadApplications()
        reload()
    }

    func setChecked(_ value: Bool, identifier: String, column: Int) {
        applicationError = backend.setApplicationChecked(value, identifier: identifier, column: column)
        reloadApplications()
    }

    func chooseApplications() {
        presentApplicationPicker { [weak self] urls in
            self?.backend.addApplicationURLs(urls)
            self?.reloadApplications()
        }
    }

    func removeApplication() {
        guard let identifier = selectedApplication else { return }
        applicationError = backend.removeApplication(identifier)
        reloadApplications()
        if applicationError == nil { selectedApplication = nil }
    }

    func loadPhrases() {
        let loaded = backend.phraseRows()
        let previousLoadError = lastPhraseLoadError
        lastPhraseLoadError = backend.phraseLoadError()
        if let error = lastPhraseLoadError {
            phraseError = error
            return
        }
        if phraseError == previousLoadError { phraseError = nil }
        let retained = phrases.filter { unsavedPhrases.contains($0.identifier) || newPhraseIDs.contains($0.identifier) }
        let retainedIDs = Set(retained.map(\.identifier))
        phrases = loaded.filter { !retainedIDs.contains($0.identifier) } + retained
    }

    var filteredPhrases: [HaoGouPhraseRow] {
        phrases.filter {
            phraseQuery.isEmpty || $0.abbreviation.localizedCaseInsensitiveContains(phraseQuery)
                || $0.phrase.localizedCaseInsensitiveContains(phraseQuery)
        }
    }

    func addPhrase() {
        guard phraseTable?.finishEditing() != false else { return }
        phraseQuery = ""
        let row = HaoGouPhraseRow()
        row.identifier = UUID().uuidString
        row.abbreviation = ""
        row.phrase = ""
        row.position = "1"
        phrases.append(row)
        newPhraseIDs.insert(row.identifier)
        selectedPhrases = [row.identifier]
        pendingPhraseFocus = row.identifier
    }

    func commitPhrase(_ row: HaoGouPhraseRow) -> Bool {
        if newPhraseIDs.contains(row.identifier) && (row.abbreviation.isEmpty || row.phrase.isEmpty) {
            phraseError = nil
            return true
        }
        if let error = backend.validatePhrase(row) {
            phraseError = error
            return false
        }
        phraseError = backend.savePhrase(row)
        newPhraseIDs.remove(row.identifier)
        if phraseError == nil {
            unsavedPhrases.remove(row.identifier)
            newPhraseIDs.remove(row.identifier)
        } else {
            unsavedPhrases.insert(row.identifier)
        }
        objectWillChange.send()
        return true
    }

    func discardIncompletePhrases(except identifier: String? = nil) {
        let discarded = phrases.filter {
            $0.identifier != identifier && newPhraseIDs.contains($0.identifier)
                && ($0.abbreviation.isEmpty || $0.phrase.isEmpty)
        }.map(\.identifier)
        phrases.removeAll { discarded.contains($0.identifier) }
        newPhraseIDs.subtract(discarded)
        selectedPhrases.subtract(discarded)
    }

    func confirmDeletePhrases() {
        guard phraseTable?.finishEditing() != false else { return }
        let identifiers = selectedPhrases
        guard !identifiers.isEmpty,
              let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "HaoGouSettingsUI" }),
              window.attachedSheet == nil else { return }
        let alert = NSAlert()
        // 只删一条时写出是哪条，免得选错行也看不出来。
        if identifiers.count == 1, let row = phrases.first(where: { identifiers.contains($0.identifier) }), !row.abbreviation.isEmpty {
            alert.messageText = "删除短语“\(row.abbreviation)”？"
            alert.informativeText = row.phrase
        } else {
            alert.messageText = "删除 \(identifiers.count) 条短语？"
        }
        alert.addButton(withTitle: "删除").hasDestructiveAction = true
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            self.deletePhrases(identifiers)
        }
    }

    func deletePhrases(_ identifiers: Set<String>) {
        phraseError = backend.deletePhrases(Array(identifiers.subtracting(newPhraseIDs)))
        if phraseError == nil {
            phrases.removeAll { identifiers.contains($0.identifier) }
            newPhraseIDs.subtract(identifiers)
            unsavedPhrases.subtract(identifiers)
            selectedPhrases.subtract(identifiers)
        }
    }
}

private let ruleTitles = ["英文标点", "隐藏行内拼音", "自动切换到英文"]
private let ruleColumnTitles = ["英文标点", "隐藏行内拼音", "自动切换英文"]

@MainActor
extension SettingsModel {
    // 设为“仅表中勾选的应用”的规则。表里只给这些规则列，其余规则勾了也不起作用。
    var limitedRuleColumns: [Int] { applicationRules.indices.filter { applicationRules[$0].scope == 2 } }

    // 预设名单里没装的应用默认收起，名单本身不删。
    var visibleApplications: [HaoGouApplicationRow] {
        showUninstalledApps ? applications : applications.filter { $0.path != nil }
    }

    var uninstalledApplicationCount: Int { applications.lazy.filter { $0.path == nil }.count }
}

// 表格页：上面的设置用系统分组表单，按内容高度显示、不单独滚动；下面是表格卡片，占满剩下的高度。
// 表格卡片的左右边距、圆角和组标题照分组表单（macOS 27 实测：边距 20pt、圆角 12pt、文字缩进 10pt）。
struct FormTablePage<FormContent: View, Below: View>: View {
    @ViewBuilder let form: FormContent
    @ViewBuilder let below: Below
    @State private var formHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form { form }
                .formStyle(.grouped)
                .scrollDisabled(true)
                .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentSize.height }) { _, height in
                    if abs(formHeight - height) > 0.5 { formHeight = height }
                }
                .frame(height: formHeight > 0 ? formHeight : 160)
            below
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        // 下方没有表格时，表单也贴在页面顶部。
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// 表格卡片：组标题在卡片外，和分组表单的组标题一样；卡片里是表格和底栏，占满剩余高度，表格数据在卡片内滚动。
struct TableCard<Accessory: View, Table: View, Footer: View>: View {
    let title: String
    // 给了高度就不再占满剩余空间，用在空名单这种只有一行提示的卡片上。
    var height: CGFloat? = nil
    @ViewBuilder let accessory: Accessory
    @ViewBuilder let table: Table
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 10)
                accessory
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 22)
            VStack(spacing: 0) {
                table.frame(maxHeight: .infinity)
                Rectangle().fill(Palette.separator).frame(height: 1)
                HStack(spacing: 0) { footer }
                    .padding(.horizontal, 6)
                    .frame(height: 30)
            }
            .frame(minHeight: height ?? 150, maxHeight: height ?? .infinity)
            .cardBackground()
            .clipShape(RoundedRectangle(cornerRadius: Palette.cardRadius, style: .continuous))
        }
    }
}

struct BarButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 26, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(help)
    }
}

struct EmptyTableMessage: View {
    let title: String
    var detail: String? = nil
    var symbol: String? = nil

    var body: some View {
        VStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(.tertiary)
                    .padding(.bottom, 2)
            }
            Text(title).foregroundStyle(.secondary)
            if let detail {
                Text(detail).font(.system(size: 11.5)).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

struct ApplicationsPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let limited = model.limitedRuleColumns
        FormTablePage {
            Section {
                ForEach(Array(model.applicationRules.enumerated()), id: \.offset) { column, rule in
                    ruleRow(column, rule)
                        .background(SettingHighlight(model: model, id: ruleTitles[column]).padding(-6))
                }
                Toggle("浏览器地址栏默认使用英文", isOn: model.toggle("apps.browserEnglish"))
                    .background(SettingHighlight(model: model, id: "apps.browserEnglish").padding(-6))
            } footer: {
                if limited.isEmpty {
                    // 没有表格时，搜索“按应用调整”落到这句说明上。
                    Text("上面的规则都没有设为“仅表中勾选的应用”。设为它以后，这里会出现应用表，可以逐个应用勾选。")
                        .background(SettingHighlight(model: model, id: "按应用调整").padding(-4))
                } else {
                    Text("设为“仅表中勾选的应用”的规则在下表各占一列，只对勾选的应用生效。")
                }
            }
        } below: {
            if !limited.isEmpty {
                TableCard(title: "按应用调整") {
                    EmptyView()
                } table: {
                    ApplicationsTable(model: model)
                        .overlay {
                            if model.applications.isEmpty {
                                EmptyTableMessage(title: "还没有添加应用", detail: "点 ＋ 添加", symbol: "square.grid.2x2")
                                    .padding(.top, 28)
                            } else if model.visibleApplications.isEmpty {
                                EmptyTableMessage(title: "名单里的应用都没有安装", detail: "点 ＋ 添加", symbol: "square.grid.2x2")
                                    .padding(.top, 28)
                            }
                        }
                } footer: {
                    BarButton(symbol: "plus", help: "添加应用") { model.chooseApplications() }
                    BarButton(symbol: "minus", help: "移除选中的应用") { model.removeApplication() }
                        .disabled(model.selectedApplication == nil)
                    Spacer()
                    if let error = model.applicationError {
                        Text(error).font(.system(size: 11.5)).foregroundStyle(.red).lineLimit(1).padding(.trailing, 6)
                    } else if model.uninstalledApplicationCount > 0 {
                        Button(model.showUninstalledApps ? "隐藏未安装的应用" : "另有 \(model.uninstalledApplicationCount) 个未安装的应用") {
                            model.showUninstalledApps.toggle()
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .padding(.trailing, 6)
                    }
                }
                .background(SettingHighlight(model: model, id: "按应用调整"))
            }
        }
        .onAppear { model.reloadApplications(); model.revealSetting() }
        .onChange(of: model.revealedRow) { model.revealSetting() }
        .onDisappear { model.backend.leaveApplicationsPage() }
    }

    // 范围用表单的弹出菜单，和其他页一致。名单不能在表里改时，旁边给“编辑名单…”。
    @ViewBuilder private func ruleRow(_ column: Int, _ rule: HaoGouApplicationRule) -> some View {
        let options = [("关闭", 0)] + (rule.supportsAll ? [("所有应用", 1)] : []) + [("仅表中勾选的应用", 2)]
        let scope = Binding(get: { rule.scope }, set: { model.setScope($0, column: column) })
        if rule.editable {
            Picker(selection: scope) {
                ForEach(options, id: \.1) { Text($0.0).tag($0.1) }
            } label: { Text(ruleTitles[column]) }
            .pickerStyle(.menu)
        } else {
            LabeledContent(ruleTitles[column]) {
                HStack(spacing: 8) {
                    Button("编辑名单…") { model.perform(["apps.englishPunctuationList", "apps.hideInlineList", "apps.autoEnglishList"][column]) }
                    Picker(ruleTitles[column], selection: scope) {
                        ForEach(options, id: \.1) { Text($0.0).tag($0.1) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                    .disabled(true)
                }
            }
        }
    }
}

// 表头只画文字和底边一条细线，不画系统表头的灰底和分隔竖线，避免卡片里再套一层框。
final class PlainTableHeaderView: NSTableHeaderView {
    var centeredColumns = IndexSet()
    var textInset: CGFloat = 10

    override func draw(_ dirtyRect: NSRect) {
        guard let table = tableView else { return }
        for (index, column) in table.tableColumns.enumerated() {
            let rect = headerRect(ofColumn: index)
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = centeredColumns.contains(index) ? .center : .left
            paragraph.lineBreakMode = .byTruncatingTail
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ]
            let title = column.title as NSString
            let height = title.size(withAttributes: attributes).height
            let inset = centeredColumns.contains(index) ? 2 : textInset
            title.draw(in: NSRect(x: rect.minX + inset, y: rect.midY - height / 2, width: rect.width - inset - 2, height: height),
                       withAttributes: attributes)
        }
        Palette.separatorColor.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }
}

// 卡片里的表格：透明底、无外框、无斑马纹，滚动条自动隐藏。
@MainActor func makeCardTable(_ table: NSTableView, headerInset: CGFloat) -> NSScrollView {
    table.style = .inset
    table.backgroundColor = .clear
    table.usesAlternatingRowBackgroundColors = false
    table.gridStyleMask = []
    table.allowsColumnReordering = false
    let header = PlainTableHeaderView(frame: NSRect(x: 0, y: 0, width: 400, height: 28))
    header.textInset = headerInset
    table.headerView = header
    table.cornerView = nil
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.borderType = .noBorder
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.documentView = table
    return scroll
}

// 列标识：0 是应用名，1…3 对应三条规则；只建设为“仅表中勾选的应用”的规则列。
private struct ApplicationsTable: NSViewRepresentable {
    @ObservedObject var model: SettingsModel
    func makeCoordinator() -> Coordinator { Coordinator(model) }
    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.identifier = NSUserInterfaceItemIdentifier("HaoGouApplicationsTable")
        table.rowHeight = 30
        table.allowsColumnResizing = false
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.addTableColumn(Self.column(0))
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        return makeCardTable(table, headerInset: 12)
    }
    static func column(_ index: Int) -> NSTableColumn {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(index)))
        column.title = index == 0 ? "应用" : ruleColumnTitles[index - 1]
        column.width = index == 0 ? 180 : 92
        column.minWidth = index == 0 ? 110 : 92
        column.maxWidth = index == 0 ? 2000 : 92
        return column
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView, let header = table.headerView as? PlainTableHeaderView else { return }
        let wanted = ["0"] + model.limitedRuleColumns.map { String($0 + 1) }
        if table.tableColumns.map(\.identifier.rawValue) != wanted {
            for column in table.tableColumns.dropFirst() { table.removeTableColumn(column) }
            for identifier in wanted.dropFirst() { table.addTableColumn(Self.column(Int(identifier)!)) }
            header.centeredColumns = IndexSet(integersIn: 1..<wanted.count)
            header.needsDisplay = true
        }
        context.coordinator.updating = true
        defer { context.coordinator.updating = false }
        table.reloadData()
        // 列宽合计随外框收放，只伸缩应用名一列，不出现横向滚动。
        table.sizeToFit()
        let rows = model.visibleApplications
        if let identifier = model.selectedApplication, let index = rows.firstIndex(where: { $0.identifier == identifier }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        } else { table.deselectAll(nil) }
    }
    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let model: SettingsModel
        var updating = false
        init(_ model: SettingsModel) { self.model = model }
        func numberOfRows(in tableView: NSTableView) -> Int { model.visibleApplications.count }
        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table = notification.object as? NSTableView else { return }
            let rows = model.visibleApplications
            model.selectedApplication = rows.indices.contains(table.selectedRow) ? rows[table.selectedRow].identifier : nil
        }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
            let rows = model.visibleApplications
            guard let column = Int(tableColumn?.identifier.rawValue ?? ""), rows.indices.contains(index) else { return nil }
            let row = rows[index]
            if column == 0 {
                let label = NSTextField(labelWithString: "")
                let name = NSMutableAttributedString(string: row.name, attributes: [
                    .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
                    .foregroundColor: row.path == nil ? NSColor.secondaryLabelColor : NSColor.labelColor,
                ])
                if row.path == nil {
                    name.append(NSAttributedString(string: "  未安装", attributes: [
                        .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.tertiaryLabelColor,
                    ]))
                }
                // 单行显示，截断放中间，保住名单标识的结尾和“未安装”标注；富文本要在段落样式里设截断。
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineBreakMode = .byTruncatingMiddle
                name.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: name.length))
                label.attributedStringValue = name
                label.usesSingleLineMode = true
                label.maximumNumberOfLines = 1
                label.lineBreakMode = .byTruncatingMiddle
                label.toolTip = row.path == nil ? "未安装：" + row.identifier : row.identifier
                label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                let icon = NSImageView()
                icon.image = row.path.map { NSWorkspace.shared.icon(forFile: $0) } ?? NSWorkspace.shared.icon(for: .applicationBundle)
                icon.alphaValue = row.path == nil ? 0.5 : 1
                icon.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 20), icon.heightAnchor.constraint(equalToConstant: 20)])
                let stack = NSStackView(views: [icon, label])
                stack.spacing = 8
                return stack
            }
            let rule = column - 1
            let button = NSButton(checkboxWithTitle: "", target: self, action: #selector(checked(_:)))
            button.tag = index * 3 + rule
            button.state = row.checks[rule].boolValue ? .on : .off
            button.isEnabled = model.applicationRules[rule].editable
            button.setAccessibilityLabel(row.name + " · " + ruleTitles[rule])
            button.translatesAutoresizingMaskIntoConstraints = false
            let cell = NSView()
            cell.addSubview(button)
            NSLayoutConstraint.activate([button.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
                                         button.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            return cell
        }
        @objc func checked(_ button: NSButton) {
            let rows = model.visibleApplications
            guard rows.indices.contains(button.tag / 3) else { return }
            model.setChecked(button.state == .on, identifier: rows[button.tag / 3].identifier, column: button.tag % 3)
        }
    }
}

struct PhrasesPage: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        FormTablePage {
            Section {
                Toggle("启用自定义短语", isOn: model.toggle("phrase.enabled"))
                    .background(SettingHighlight(model: model, id: "phrase.enabled").padding(-6))
                Toggle("启用内置默认短语", isOn: model.toggle("phrase.builtin"))
                    .background(SettingHighlight(model: model, id: "phrase.builtin").padding(-6))
            }
        } below: {
            TableCard(title: "我的短语") {
                PhraseSearch(model: model).frame(width: 190)
            } table: {
                ZStack {
                    if !model.phrases.isEmpty {
                        PhrasesTable(model: model)
                    }
                    if model.filteredPhrases.isEmpty {
                        if model.phraseQuery.isEmpty {
                            EmptyTableMessage(title: "还没有自己的短语", detail: "点 ＋ 添加")
                        } else {
                            EmptyTableMessage(title: "没有匹配的短语")
                        }
                    }
                }
            } footer: {
                BarButton(symbol: "plus", help: "添加短语") { model.addPhrase() }
                BarButton(symbol: "minus", help: "删除选中的短语") { model.confirmDeletePhrases() }
                    .disabled(model.selectedPhrases.isEmpty)
                Spacer()
                Group {
                    if let error = model.phraseError {
                        Text(error).foregroundStyle(.red).lineLimit(1)
                    } else if !model.phrases.isEmpty {
                        Text("共 \(model.phrases.count) 条 · \(model.unsavedPhrases.isEmpty && model.newPhraseIDs.isEmpty ? "已保存" : "未保存")")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 11.5))
                .padding(.trailing, 6)
            }
            .background(SettingHighlight(model: model, id: "我的短语"))
        }
        .onAppear { model.loadPhrases(); model.revealSetting() }
        .onChange(of: model.revealedRow) { model.revealSetting() }
        .onDisappear { model.discardIncompletePhrases() }
    }
}

private struct PhraseSearch: NSViewRepresentable {
    @ObservedObject var model: SettingsModel
    func makeCoordinator() -> Coordinator { Coordinator(model) }
    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "搜索缩写或短语"
        field.sendsSearchStringImmediately = true
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        return field
    }
    func updateNSView(_ field: NSSearchField, context: Context) {
        if field.stringValue != model.phraseQuery { field.stringValue = model.phraseQuery }
    }
    @MainActor final class Coordinator: NSObject {
        let model: SettingsModel
        init(_ model: SettingsModel) { self.model = model }
        @objc func changed(_ field: NSSearchField) {
            if model.phraseTable?.finishEditing() == false { field.stringValue = model.phraseQuery; return }
            model.discardIncompletePhrases()
            model.phraseQuery = field.stringValue
        }
    }
}

final class PhraseTableView: NSTableView {
    var finish: (() -> Bool)?
    func finishEditing() -> Bool { finish?() ?? true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36, selectedRow >= 0 {
            editColumn(0, row: selectedRow, with: nil, select: true)
        } else { super.keyDown(with: event) }
    }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point), clickedColumn = column(at: point)
        super.mouseDown(with: event)
        // 保存未通过时仍停在原格编辑，不切换选择。
        guard clickedRow >= 0, editedRow < 0 else { return }
        // 编辑中点别的行，窗口先结束编辑，表格随后不切换选择，再按 － 会删错行；这里补上选择。
        if event.clickCount == 1, event.modifierFlags.intersection([.command, .shift]).isEmpty,
           !selectedRowIndexes.contains(clickedRow) {
            selectRowIndexes(IndexSet(integer: clickedRow), byExtendingSelection: false)
        }
        if event.clickCount == 2, clickedColumn >= 0 {
            editColumn(clickedColumn, row: clickedRow, with: nil, select: true)
        }
    }
}

struct PhrasesTable: NSViewRepresentable {
    @ObservedObject var model: SettingsModel
    func makeCoordinator() -> Coordinator { Coordinator(model) }
    func makeNSView(context: Context) -> NSScrollView {
        let table = PhraseTableView()
        table.identifier = NSUserInterfaceItemIdentifier("HaoGouPhrasesTable")
        table.rowHeight = 26
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .sequentialColumnAutoresizingStyle
        for (index, title) in ["缩写", "短语", "位置"].enumerated() {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(index)))
            column.title = title
            column.width = [90, 300, 60][index]
            column.minWidth = [90, 120, 60][index]
            column.maxWidth = index == 1 ? 2000 : column.width
            column.isEditable = true
            table.addTableColumn(column)
        }
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.finish = { [weak table, weak coordinator = context.coordinator] in
            guard let table, let coordinator else { return true }
            return coordinator.finish(table)
        }
        model.phraseTable = table
        return makeCardTable(table, headerInset: 12)
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? PhraseTableView, table.editedRow < 0 else { return }
        context.coordinator.rows = model.filteredPhrases
        context.coordinator.updating = true
        table.reloadData()
        let selected = IndexSet(context.coordinator.rows.indices.filter { model.selectedPhrases.contains(context.coordinator.rows[$0].identifier) })
        table.selectRowIndexes(selected, byExtendingSelection: false)
        context.coordinator.updating = false
        if let identifier = model.pendingPhraseFocus,
           let index = context.coordinator.rows.firstIndex(where: { $0.identifier == identifier }) {
            DispatchQueue.main.async { [weak table, weak model] in
                guard let table, let model, model.pendingPhraseFocus == identifier,
                      model.selectedPhrases.contains(identifier) else { return }
                table.scrollRowToVisible(index)
                table.editColumn(0, row: index, with: nil, select: true)
                model.pendingPhraseFocus = nil
            }
        }
    }
    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
        let model: SettingsModel
        var rows: [HaoGouPhraseRow] = []
        var updating = false
        var cancelling = false
        var ending = false
        init(_ model: SettingsModel) { self.model = model }
        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
        func value(_ row: HaoGouPhraseRow, _ column: Int) -> String {
            column == 0 ? row.abbreviation : column == 1 ? row.phrase : row.position
        }
        func setValue(_ value: String, row: HaoGouPhraseRow, column: Int) {
            if column == 0 { row.abbreviation = value }
            else if column == 1 { row.phrase = value }
            else { row.position = value }
        }
        func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
            value(rows[row], Int(tableColumn!.identifier.rawValue)!)
        }
        func tableView(_ tableView: NSTableView, setObjectValue object: Any?, for tableColumn: NSTableColumn?, row: Int) {
            if cancelling { return }
            setValue(object as? String ?? "", row: rows[row], column: Int(tableColumn!.identifier.rawValue)!)
        }
        func tableView(_ tableView: NSTableView, shouldEdit tableColumn: NSTableColumn?, row: Int) -> Bool { true }
        func control(_ control: NSControl, textShouldEndEditing fieldEditor: NSText) -> Bool {
            guard !cancelling, !ending, let table = control as? NSTableView, rows.indices.contains(table.editedRow) else { return true }
            return commit(table, text: fieldEditor.string)
        }
        func commit(_ table: NSTableView, text: String) -> Bool {
            guard rows.indices.contains(table.editedRow), table.editedColumn >= 0 else { return true }
            let row = rows[table.editedRow]
            let column = table.editedColumn
            let previous = value(row, column)
            setValue(text, row: row, column: column)
            let emptyDraftCell = model.newPhraseIDs.contains(row.identifier) && column < 2 && text.isEmpty
            if !emptyDraftCell, let error = model.backend.validatePhrase(row, column: column) {
                model.phraseError = error
                setValue(previous, row: row, column: column)
                return false
            }
            if !model.commitPhrase(row) {
                setValue(previous, row: row, column: column)
                return false
            }
            return true
        }
        func finish(_ table: NSTableView) -> Bool {
            guard table.editedRow >= 0 else { return true }
            guard let editor = table.currentEditor(), commit(table, text: editor.string) else { return false }
            ending = true
            defer { ending = false }
            return table.window?.makeFirstResponder(table) ?? true
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard let table = control as? NSTableView else { return false }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                cancelling = true
                table.abortEditing()
                table.window?.makeFirstResponder(table)
                cancelling = false
                model.phraseError = nil
                return true
            }
            let backward = commandSelector == #selector(NSResponder.insertBacktab(_:))
            if backward || commandSelector == #selector(NSResponder.insertTab(_:)) {
                let row = table.editedRow
                let column = (table.editedColumn + (backward ? 2 : 1)) % 3
                guard finish(table) else { return true }
                table.editColumn(column, row: row, with: nil, select: true)
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) { _ = finish(table); return true }
            return false
        }
        func controlTextDidEndEditing(_ notification: Notification) {
            DispatchQueue.main.async { [weak self] in self?.model.objectWillChange.send() }
        }
        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, model.pendingPhraseFocus == nil,
                  let table = notification.object as? NSTableView else { return }
            model.selectedPhrases = Set(table.selectedRowIndexes.filter { rows.indices.contains($0) }.map { rows[$0].identifier })
            model.discardIncompletePhrases(except: table.selectedRow >= 0 && rows.indices.contains(table.selectedRow) ? rows[table.selectedRow].identifier : nil)
        }
    }
}
