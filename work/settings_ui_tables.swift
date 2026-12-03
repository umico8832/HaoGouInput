import AppKit
import SwiftUI
import UniformTypeIdentifiers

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
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "HaoGouSettingsUI" }),
              window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self else { return }
            self.backend.addApplicationURLs(panel.urls)
            self.reloadApplications()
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

// 表格页不整体滚动：上面的开关卡片固定，下面的表格卡片占满剩余高度，只有表格自己滚动。
struct TableCard<Header: View, Table: View, Footer: View>: View {
    @ViewBuilder let header: Header
    @ViewBuilder let table: Table
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(spacing: 0) {
            header
            table.frame(maxHeight: .infinity)
            Rectangle().fill(Palette.separator).frame(height: 1)
            HStack(spacing: 0) { footer }
                .padding(.horizontal, 6)
                .frame(height: 30)
        }
        .frame(minHeight: 170)
        .cardBackground()
        .clipShape(RoundedRectangle(cornerRadius: Palette.cardRadius, style: .continuous))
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
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 2)
            Text(title).foregroundStyle(.secondary)
            Text(detail).font(.system(size: 11.5)).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

// 卡片里的下拉菜单。分组表单之外没有表单的下拉样式，这里照它画：文字加圆底上下箭头。
struct InlineMenu: View {
    let title: String
    let options: [(String, Int)]
    let selection: Binding<Int>

    var body: some View {
        Menu {
            Picker(title, selection: selection) {
                ForEach(options, id: \.1) { Text($0.0).tag($0.1) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 12) {
                Text(options.first { $0.1 == selection.wrappedValue }?.0 ?? "")
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.primary.opacity(0.09)))
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .padding(.trailing, 4)
        .fixedSize()
    }
}

struct ApplicationsPage: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        PageFill {
            CardSection {
                ForEach(Array(model.applicationRules.enumerated()), id: \.offset) { column, rule in
                    CardRow {
                        RowLabel(ruleTitles[column])
                    } control: {
                        HStack(spacing: 10) {
                            if !rule.editable {
                                Button("编辑名单…") { model.perform(["apps.englishPunctuationList", "apps.hideInlineList", "apps.autoEnglishList"][column]) }
                            }
                            InlineMenu(title: ruleTitles[column],
                                       options: [("关闭", 0)] + (rule.supportsAll ? [("所有应用", 1)] : []) + [("仅表中勾选的应用", 2)],
                                       selection: Binding(get: { rule.scope }, set: { model.setScope($0, column: column) }))
                                .disabled(!rule.editable)
                        }
                    }
                    .background(SettingHighlight(model: model, id: ruleTitles[column]))
                }
                CardRow(divider: false) {
                    RowLabel("浏览器地址栏默认使用英文")
                } control: {
                    Toggle("浏览器地址栏默认使用英文", isOn: model.toggle("apps.browserEnglish"))
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .labelsHidden()
                }
                .background(SettingHighlight(model: model, id: "apps.browserEnglish"))
            }
            VStack(alignment: .leading, spacing: 7) {
                TableCard {
                    EmptyView()
                } table: {
                    ApplicationsTable(model: model)
                        .overlay {
                            if model.applications.isEmpty {
                                EmptyTableMessage(symbol: "square.grid.2x2", title: "还没有按应用调整的规则", detail: "点左下角的 ＋ 选择应用")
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
                    }
                }
                .background(SettingHighlight(model: model, id: "按应用调整"))
                Text("规则设为“仅表中勾选的应用”时，这一列的勾选才生效；三项都不勾的应用不保存。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
            }
        }
        .onAppear { model.reloadApplications(); model.revealSetting() }
        .onChange(of: model.revealedRow) { model.revealSetting() }
        .onDisappear { model.backend.leaveApplicationsPage() }
    }
}

// 表头只画文字和底边一条细线，不画系统表头的灰底和分隔竖线，避免卡片里再套一层框。
final class PlainTableHeaderView: NSTableHeaderView {
    var dimmedColumns = IndexSet()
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
                .foregroundColor: dimmedColumns.contains(index) ? NSColor.tertiaryLabelColor : NSColor.secondaryLabelColor,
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

private struct ApplicationsTable: NSViewRepresentable {
    @ObservedObject var model: SettingsModel
    func makeCoordinator() -> Coordinator { Coordinator(model) }
    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.identifier = NSUserInterfaceItemIdentifier("HaoGouApplicationsTable")
        table.rowHeight = 30
        table.allowsColumnResizing = false
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        for (index, title) in (["应用"] + ruleColumnTitles).enumerated() {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(index)))
            column.title = title
            column.width = index == 0 ? 180 : 92
            column.minWidth = index == 0 ? 110 : 92
            column.maxWidth = index == 0 ? 2000 : 92
            table.addTableColumn(column)
        }
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        let scroll = makeCardTable(table, headerInset: 12)
        (table.headerView as? PlainTableHeaderView)?.centeredColumns = IndexSet(1...3)
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView, let header = table.headerView as? PlainTableHeaderView else { return }
        header.dimmedColumns = IndexSet(model.applicationRules.enumerated().filter { $0.element.scope != 2 }.map { $0.offset + 1 })
        header.removeAllToolTips()
        for (index, rule) in model.applicationRules.enumerated() {
            let scope = rule.scope == 0 ? "已关闭" : rule.scope == 1 ? "对所有应用生效" : "只对勾选的应用生效"
            header.addToolTip(header.headerRect(ofColumn: index + 1), owner: "\(ruleTitles[index])：\(scope)" as NSString, userData: nil)
        }
        header.needsDisplay = true
        context.coordinator.updating = true
        defer { context.coordinator.updating = false }
        table.reloadData()
        // 列宽合计随外框收放，只伸缩应用名一列，不出现横向滚动。
        table.sizeToFit()
        if let identifier = model.selectedApplication, let index = model.applications.firstIndex(where: { $0.identifier == identifier }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        } else { table.deselectAll(nil) }
    }
    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let model: SettingsModel
        var updating = false
        init(_ model: SettingsModel) { self.model = model }
        func numberOfRows(in tableView: NSTableView) -> Int { model.applications.count }
        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table = notification.object as? NSTableView else { return }
            model.selectedApplication = model.applications.indices.contains(table.selectedRow) ? model.applications[table.selectedRow].identifier : nil
        }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
            guard let column = Int(tableColumn?.identifier.rawValue ?? ""), model.applications.indices.contains(index) else { return nil }
            let row = model.applications[index]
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
            let button = NSButton(checkboxWithTitle: "", target: self, action: #selector(checked(_:)))
            button.tag = index * 3 + column - 1
            button.state = row.checks[column - 1].boolValue ? .on : .off
            button.isEnabled = model.applicationRules[column - 1].scope == 2 && model.applicationRules[column - 1].editable
            button.setAccessibilityLabel(row.name + " · " + ruleTitles[column - 1])
            button.translatesAutoresizingMaskIntoConstraints = false
            let cell = NSView()
            cell.addSubview(button)
            NSLayoutConstraint.activate([button.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
                                         button.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            return cell
        }
        @objc func checked(_ button: NSButton) {
            let row = model.applications[button.tag / 3]
            model.setChecked(button.state == .on, identifier: row.identifier, column: button.tag % 3)
        }
    }
}

struct PhrasesPage: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        PageFill {
            CardSection {
                CardRow {
                    RowLabel("启用自定义短语")
                } control: {
                    Toggle("启用自定义短语", isOn: model.toggle("phrase.enabled"))
                        .toggleStyle(.switch).controlSize(.small).labelsHidden()
                }
                .background(SettingHighlight(model: model, id: "phrase.enabled"))
                CardRow(divider: false) {
                    RowLabel("启用内置默认短语")
                } control: {
                    Toggle("启用内置默认短语", isOn: model.toggle("phrase.builtin"))
                        .toggleStyle(.switch).controlSize(.small).labelsHidden()
                }
                .background(SettingHighlight(model: model, id: "phrase.builtin"))
            }
            TableCard {
                HStack(spacing: 10) {
                    Text("我的短语").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    PhraseSearch(model: model).frame(width: 190)
                }
                .padding(.leading, 10)
                .padding(.trailing, 8)
                .frame(height: 40)
                Rectangle().fill(Palette.separator).frame(height: 1)
            } table: {
                if model.phrases.isEmpty {
                    EmptyTableMessage(symbol: "text.quote", title: "还没有自己的短语", detail: "点左下角的 ＋ 添加，输入缩写就能打出整段文字")
                } else {
                    PhrasesTable(model: model)
                        .overlay {
                            if model.filteredPhrases.isEmpty {
                                EmptyTableMessage(symbol: "magnifyingglass", title: "没有匹配的短语", detail: "换个缩写或内容试试")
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
