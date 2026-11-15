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
        let retained = phrases.filter { unsavedPhrases.contains($0.identifier) || newPhraseIDs.contains($0.identifier) }
        let retainedIDs = Set(retained.map(\.identifier))
        phrases = backend.phraseRows().filter { !retainedIDs.contains($0.identifier) } + retained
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

private struct SettingTableAnchor: View {
    @ObservedObject var model: SettingsModel
    let id: String
    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.accentColor.opacity(model.highlightedRow == id ? 0.16 : 0))
            .background(RowAnchor(id: id, anchors: model.rowAnchors))
    }
}

private let ruleTitles = ["英文标点", "隐藏行内拼音", "自动切换到英文"]

struct ApplicationsPage: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        Form {
            Section("规则") {
                ForEach(Array(model.applicationRules.enumerated()), id: \.offset) { column, rule in
                    Picker(ruleTitles[column], selection: Binding(get: { rule.scope }, set: { model.setScope($0, column: column) })) {
                        Text("关闭").tag(0)
                        if rule.supportsAll { Text("所有应用").tag(1) }
                        Text("仅表中勾选的应用").tag(2)
                    }
                    .disabled(!rule.editable)
                    .background(SettingTableAnchor(model: model, id: ruleTitles[column]))
                }
                Toggle("浏览器地址栏默认使用英文", isOn: model.toggle("apps.browserEnglish"))
                    .background(SettingTableAnchor(model: model, id: "apps.browserEnglish"))
            }
            Section("按应用调整") {
                ApplicationsTable(model: model).frame(height: 300)
                    .background(SettingTableAnchor(model: model, id: "按应用调整"))
                    .overlay {
                        if model.applications.isEmpty {
                            Text("还没有按应用调整的规则，点＋添加应用。")
                                .foregroundStyle(.secondary).padding(.top, 40).allowsHitTesting(false)
                        }
                    }
                HStack(spacing: 0) {
                    Button("＋") { model.chooseApplications() }
                    Button("－") { model.removeApplication() }.disabled(model.selectedApplication == nil)
                    Spacer()
                }
                Text("三项都不勾的应用不会保存，下次打开时不再显示。")
                    .font(.callout).foregroundStyle(.secondary)
                if let error = model.applicationError { Text(error).foregroundStyle(.red).font(.callout) }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: 620).frame(maxWidth: .infinity)
        .onAppear { model.reloadApplications(); model.revealSetting() }
        .onChange(of: model.revealedRow) { _ in model.revealSetting() }
        .onDisappear { model.backend.leaveApplicationsPage() }
    }
}

private final class ApplicationRuleHeaderCell: NSTableHeaderCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let parts = stringValue.components(separatedBy: "\n")
        let title = parts.first ?? ""
        let saved = stringValue
        stringValue = ""
        super.draw(withFrame: cellFrame, in: controlView)
        stringValue = saved
        let titleRect = NSRect(x: cellFrame.minX + 5, y: cellFrame.minY + 4, width: cellFrame.width - 10, height: 16)
        (title as NSString).draw(in: titleRect, withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.labelColor])
        if parts.count > 1 {
            let scopeRect = NSRect(x: titleRect.minX, y: titleRect.maxY, width: titleRect.width, height: 14)
            (parts[1] as NSString).draw(in: scopeRect, withAttributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.secondaryLabelColor])
        }
    }
}

private struct ApplicationsTable: NSViewRepresentable {
    @ObservedObject var model: SettingsModel
    func makeCoordinator() -> Coordinator { Coordinator(model) }
    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.identifier = NSUserInterfaceItemIdentifier("HaoGouApplicationsTable")
        table.rowHeight = 26
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        for (index, title) in (["应用"] + ruleTitles).enumerated() {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(index)))
            column.headerCell = ApplicationRuleHeaderCell(textCell: title)
            column.width = index == 0 ? 180 : 96
            column.minWidth = index == 0 ? 120 : 80
            table.addTableColumn(column)
        }
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = table
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        for (index, rule) in model.applicationRules.enumerated() {
            let scope = rule.scope == 0 ? "已关闭" : rule.scope == 1 ? "所有应用" : ""
            table.tableColumns[index + 1].title = ruleTitles[index] + (scope.isEmpty ? "" : "\n" + scope)
            let tag = 100 + index
            table.headerView?.viewWithTag(tag)?.removeFromSuperview()
            if !rule.editable {
                let button = NSButton(title: "编辑名单…", target: context.coordinator, action: #selector(Coordinator.editNative(_:)))
                button.tag = tag
                button.frame = table.headerView!.headerRect(ofColumn: index + 1).insetBy(dx: 2, dy: 1)
                table.headerView?.addSubview(button)
            }
        }
        table.headerView?.frame.size.height = 40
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
                let label = NSTextField(labelWithString: row.name + (row.path == nil ? "（未安装）" : ""))
                label.textColor = row.path == nil ? .secondaryLabelColor : .labelColor
                // 截断放中间，保住名单标识的结尾和“未安装”标注。
                label.lineBreakMode = .byTruncatingMiddle
                label.toolTip = row.path == nil ? "未安装：" + row.identifier : row.identifier
                let icon = NSImageView()
                icon.image = row.path.map { NSWorkspace.shared.icon(forFile: $0) } ?? NSWorkspace.shared.icon(for: .applicationBundle)
                icon.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 16), icon.heightAnchor.constraint(equalToConstant: 16)])
                let stack = NSStackView(views: [icon, label])
                stack.spacing = 5
                return stack
            }
            let button = NSButton(checkboxWithTitle: "", target: self, action: #selector(checked(_:)))
            button.tag = index * 3 + column - 1
            button.state = row.checks[column - 1].boolValue ? .on : .off
            button.isEnabled = model.applicationRules[column - 1].scope == 2 && model.applicationRules[column - 1].editable
            button.setAccessibilityLabel(row.name + " · " + ruleTitles[column - 1])
            return button
        }
        @objc func checked(_ button: NSButton) {
            let row = model.applications[button.tag / 3]
            model.setChecked(button.state == .on, identifier: row.identifier, column: button.tag % 3)
        }
        @objc func editNative(_ button: NSButton) {
            let keys = ["apps.englishPunctuationList", "apps.hideInlineList", "apps.autoEnglishList"]
            model.perform(keys[button.tag - 100])
        }
    }
}

struct PhrasesPage: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        Form {
            Section("自定义短语") {
                Toggle("启用自定义短语", isOn: model.toggle("phrase.enabled"))
                    .background(SettingTableAnchor(model: model, id: "phrase.enabled"))
                Toggle("启用内置默认短语", isOn: model.toggle("phrase.builtin"))
                    .background(SettingTableAnchor(model: model, id: "phrase.builtin"))
            }
            Section("我的短语") {
                PhraseSearch(model: model)
                PhrasesTable(model: model).frame(height: 300)
                    .background(SettingTableAnchor(model: model, id: "我的短语"))
                    .overlay {
                        if model.phrases.isEmpty {
                            Text("还没有自己的短语，点＋添加。")
                                .foregroundStyle(.secondary).padding(.top, 40).allowsHitTesting(false)
                        }
                    }
                HStack(spacing: 0) {
                    Button("＋") { model.addPhrase() }
                    Button("－") { model.confirmDeletePhrases() }.disabled(model.selectedPhrases.isEmpty)
                    Spacer()
                    if model.phraseError == nil {
                        Text("共 \(model.phrases.count) 条 · \(model.unsavedPhrases.isEmpty && model.newPhraseIDs.isEmpty ? "已保存" : "未保存")")
                            .foregroundStyle(.secondary).font(.callout)
                    }
                }
                if let error = model.phraseError { Text(error).foregroundStyle(.red).font(.callout) }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: 620).frame(maxWidth: .infinity)
        .onAppear { model.loadPhrases(); model.revealSetting() }
        .onChange(of: model.revealedRow) { _ in model.revealSetting() }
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
        let wasEditing = editedRow >= 0
        super.mouseDown(with: event)
        // 保存未通过时仍停在原格编辑，不切换选择。
        guard clickedRow >= 0, editedRow < 0 else { return }
        // 编辑中点别的行，原生只结束编辑、选择留在原行，随后按 － 会删错行；这里补上选择。
        if wasEditing, event.modifierFlags.intersection([.command, .shift]).isEmpty,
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
        table.rowHeight = 25
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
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
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = table
        return scroll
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
            model.pendingPhraseFocus = nil
            DispatchQueue.main.async { [weak table] in
                table?.scrollRowToVisible(index)
                table?.editColumn(0, row: index, with: nil, select: true)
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
            guard !updating, let table = notification.object as? NSTableView else { return }
            model.selectedPhrases = Set(table.selectedRowIndexes.filter { rows.indices.contains($0) }.map { rows[$0].identifier })
            model.discardIncompletePhrases(except: table.selectedRow >= 0 && rows.indices.contains(table.selectedRow) ? rows[table.selectedRow].identifier : nil)
        }
    }
}
