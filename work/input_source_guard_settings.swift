import AppKit
import ApplicationServices
import Foundation
import UniformTypeIdentifiers

final class GuardSettingsModel {
    let context: GuardRuntimeContext
    private(set) var configuration = InputSourceGuardConfiguration.disabled
    fileprivate(set) var operationMessage: String?
    var targetAvailable: () -> Bool
    var permissionAvailable: () -> Bool = { AXIsProcessTrusted() }
    var prepareRuntime: (() throws -> Void)?
    var stopPreparedRuntime: (() -> Void)?
    var onPause: (() -> Bool)?
    var runtimeRunning: () -> Bool = { false }
    var runtimePaused: () -> Bool = { false }
    var lastMiss: () -> GuardMiss? = { nil }

    var changed: () -> Void = {}
    private(set) var readError: String?

    init(context: GuardRuntimeContext, targetAvailable: @escaping () -> Bool) {
        self.context = context
        self.targetAvailable = targetAvailable
        reload()
    }

    func reload() {
        do {
            configuration = try GuardFileStore.load(context.directory)
            readError = nil
        } catch {
            configuration = .disabled
            readError = "设置读取失败，请重试"
        }
        changed()
    }

    static func reason(_ miss: GuardMiss) -> String {
        let reason: String
        switch miss.reason {
        case .excluded: reason = "在不自动换回的应用里"
        case .secure: reason = "密码框或安全输入"
        case .unrecognized: reason = "不是普通输入框"
        case .recentlyRestored: reason = "同一输入框刚换回过，15 秒内让步"
        case .rateLimited: reason = "短时间内切换太频繁"
        case .targetUnavailable: reason = "好狗输入法未启用"
        case .verificationFailed: reason = "换回前焦点或输入法又变了"
        case .selectionFailed: reason = "系统拒绝切换"
        case .untrusted: reason = "没有辅助功能权限"
        case .unreadable: reason = "读不到当前输入框"
        }
        return reason
    }

    // 辅助功能角色是排查用的技术信息，不放进原因正文，设置页作为悬停提示显示。
    static func detail(_ miss: GuardMiss) -> String? {
        if case .unrecognized(let role?) = miss.reason { return "辅助功能角色：\(role)" }
        return nil
    }

    static func appName(_ id: String?) -> String {
        let url = id.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
        return url.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String }
            ?? url?.deletingPathExtension().lastPathComponent ?? id ?? "未知应用"
    }

    func addApplication(_ url: URL) throws { try addApplications([url]) }

    func addApplications(_ urls: [URL]) throws {
        guard !urls.isEmpty else { throw GuardError.invalidConfiguration }
        var identifiers = configuration.excluded
        for selected in urls {
            let scoped = selected.startAccessingSecurityScopedResource()
            defer { if scoped { selected.stopAccessingSecurityScopedResource() } }
            let url = selected.resolvingSymlinksInPath()
            guard url.pathExtension.lowercased() == "app", let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
                  !id.hasPrefix("dev.haogou.inputguard"), id != Bundle.main.bundleIdentifier
            else { operationMessage = "无法识别所选应用，请选择应用程序包"; changed(); throw GuardError.invalidConfiguration }
            identifiers.append(id)
        }
        let applications = Array(Set(identifiers)).sorted()
        do {
            try persist(InputSourceGuardConfiguration(schema: 2, enabled: configuration.enabled,
                                                      excluded: applications, source: configuration.source ?? context.source))
        } catch {
            operationMessage = "应用列表未保存，请重试"; changed(); throw error
        }
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            if configuration.enabled && runtimeRunning() { return }
            guard context.validated, targetAvailable(), permissionAvailable()
            else { throw GuardError.invalidSession }
            guard let prepareRuntime else { throw GuardError.invalidSession }
            try persist(InputSourceGuardConfiguration(schema: 2, enabled: false,
                                                      excluded: configuration.excluded, source: context.source))
            do {
                try prepareRuntime()
                try persist(InputSourceGuardConfiguration(schema: 2, enabled: true,
                                                          excluded: configuration.excluded, source: context.source))
            } catch {
                stopPreparedRuntime?()
                reload()
                throw error
            }
        } else {
            try persist(InputSourceGuardConfiguration(schema: 2, enabled: false,
                                                      excluded: configuration.excluded, source: configuration.source ?? context.source))
            stopPreparedRuntime?()
        }
    }

    func removeApplications(_ ids: Set<String>) throws {
        do {
            try persist(InputSourceGuardConfiguration(schema: 2, enabled: configuration.enabled,
                excluded: configuration.excluded.filter { !ids.contains($0) }, source: configuration.source))
        } catch {
            operationMessage = "应用列表未保存，请重试"; changed(); throw error
        }
    }

    func setPaused(_ paused: Bool) throws {
        guard configuration.enabled, runtimeRunning() else { throw GuardError.invalidSession }
        if runtimePaused() != paused {
            guard onPause?() == paused else { throw GuardError.invalidSession }
        }
        changed()
    }

    var requestPermission: () -> Void = {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    private func persist(_ value: InputSourceGuardConfiguration) throws {
        try GuardFileStore.save(value, directory: context.directory)
        configuration = value
        operationMessage = nil
        readError = nil
        changed()
    }
}

final class GuardSettingsController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    let checkbox = NSButton(checkboxWithTitle: "自动换回好狗输入法", target: nil, action: nil)
    let table = NSTableView()
    let emptyLabel = NSTextField(labelWithString: "所有应用都会自动换回")
    let removeButton = NSButton(title: "移除", target: nil, action: nil)
    let pauseButton = NSButton(title: "临时暂停", target: nil, action: nil)
    let permissionButton = NSButton(title: "授权辅助功能…", target: nil, action: nil)
    let status = NSTextField(labelWithString: "")
    let model: GuardSettingsModel
    private var displayedIDs: [String] = []
    var onClose: (() -> Void)?

    init(model: GuardSettingsModel) {
        self.model = model
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 380),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "输入源保持"; window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 480, height: 350)
        super.init(window: window)
        window.delegate = self
        let root = window.contentView!
        let explanation = NSTextField(wrappingLabelWithString: "只在系统切成 ABC 时工作，Shift 切换中英文照常使用。密码框会跳过；同一输入框刚换回又被切走时，15 秒内不再抢。")
        explanation.textColor = .secondaryLabelColor
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("application"))
        column.title = "不自动换回的应用"; column.minWidth = 280
        table.addTableColumn(column); table.dataSource = self; table.delegate = self
        table.allowsMultipleSelection = true
        scroll.documentView = table
        scroll.contentView.addSubview(emptyLabel)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.contentView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.contentView.centerYAnchor)
        ])
        let add = NSButton(title: "添加应用…", target: self, action: #selector(chooseApplications))
        removeButton.target = self; removeButton.action = #selector(removeApplications)
        checkbox.target = self; checkbox.action = #selector(toggleEnabled)
        pauseButton.target = self; pauseButton.action = #selector(togglePause)
        permissionButton.target = self; permissionButton.action = #selector(requestPermission)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byWordWrapping; status.maximumNumberOfLines = 3
        for view in [checkbox, explanation, scroll, add, removeButton, pauseButton, permissionButton, status] {
            root.addSubview(view); view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            checkbox.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20), checkbox.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            checkbox.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),
            explanation.leadingAnchor.constraint(equalTo: checkbox.leadingAnchor), explanation.topAnchor.constraint(equalTo: checkbox.bottomAnchor, constant: 8),
            explanation.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            scroll.leadingAnchor.constraint(equalTo: checkbox.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: explanation.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: explanation.bottomAnchor, constant: 16), scroll.bottomAnchor.constraint(equalTo: add.topAnchor, constant: -10),
            add.leadingAnchor.constraint(equalTo: checkbox.leadingAnchor), add.bottomAnchor.constraint(equalTo: status.topAnchor, constant: -12),
            removeButton.leadingAnchor.constraint(equalTo: add.trailingAnchor, constant: 8), removeButton.centerYAnchor.constraint(equalTo: add.centerYAnchor),
            pauseButton.trailingAnchor.constraint(equalTo: explanation.trailingAnchor), pauseButton.centerYAnchor.constraint(equalTo: add.centerYAnchor),
            status.leadingAnchor.constraint(equalTo: checkbox.leadingAnchor), status.trailingAnchor.constraint(lessThanOrEqualTo: permissionButton.leadingAnchor, constant: -8),
            status.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18), status.heightAnchor.constraint(greaterThanOrEqualToConstant: 30),
            permissionButton.trailingAnchor.constraint(equalTo: explanation.trailingAnchor), permissionButton.centerYAnchor.constraint(equalTo: status.centerYAnchor)
        ])
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    func refresh() {
        checkbox.state = model.configuration.enabled ? .on : .off
        checkbox.isEnabled = model.configuration.enabled || (model.context.validated && model.targetAvailable() && model.permissionAvailable())
        pauseButton.isEnabled = model.configuration.enabled && model.context.validated && model.runtimeRunning()
        let paused = model.runtimeRunning() && model.runtimePaused()
        pauseButton.title = paused ? "继续保持" : "临时暂停"
        permissionButton.isHidden = !model.context.validated || model.permissionAvailable()
        status.stringValue = model.readError ?? model.operationMessage ?? (!model.context.validated ? "此版本暂未开放自动保持" :
            !model.permissionAvailable() ? "需要辅助功能权限" : !model.targetAvailable() ? "请先启用好狗输入法" :
            model.configuration.enabled ? (model.runtimeRunning() ? (paused ? "已临时暂停" : "已开启") : "尚未运行") : "已关闭")
        if model.operationMessage == nil, model.runtimeRunning(), let miss = model.lastMiss() {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            let time = formatter.string(from: miss.date)
            status.stringValue += "\n上次没换回：\(GuardSettingsModel.appName(miss.applicationID)) · \(GuardSettingsModel.reason(miss)) · \(time)"
        }
        emptyLabel.isHidden = !model.configuration.excluded.isEmpty
        if displayedIDs != model.configuration.excluded {
            let selected = selectedIDs
            displayedIDs = model.configuration.excluded
            table.reloadData()
            let rows = IndexSet(displayedIDs.indices.filter { selected.contains(displayedIDs[$0]) })
            table.selectRowIndexes(rows, byExtendingSelection: false)
        }
        removeButton.isEnabled = !table.selectedRowIndexes.isEmpty
    }

    @objc private func toggleEnabled() {
        do { try model.setEnabled(checkbox.state == .on) }
        catch { model.operationMessage = "未能更改，保持原有设置"; refresh() }
    }
    @objc private func chooseApplications() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.applicationBundle]; panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.canChooseDirectories = false; panel.canChooseFiles = true
        panel.beginSheetModal(for: window!) { [weak self] response in
            guard response == .OK, let self else { return }
            do { try self.model.addApplications(panel.urls) }
            catch { self.refresh() }
        }
    }
    private var selectedIDs: Set<String> {
        Set(table.selectedRowIndexes.compactMap { displayedIDs.indices.contains($0) ? displayedIDs[$0] : nil })
    }
    @objc private func removeApplications() { try? model.removeApplications(selectedIDs) }
    @objc private func togglePause() { try? model.setPaused(!model.runtimePaused()) }
    @objc private func requestPermission() { model.requestPermission() }
    func numberOfRows(in tableView: NSTableView) -> Int { displayedIDs.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = displayedIDs[row]
        return NSTextField(labelWithString: GuardSettingsModel.appName(id))
    }
    func tableViewSelectionDidChange(_ notification: Notification) { removeButton.isEnabled = !model.configuration.excluded.isEmpty && !table.selectedRowIndexes.isEmpty }
    func windowDidBecomeKey(_ notification: Notification) { refresh() }
    func windowWillClose(_ notification: Notification) { onClose?() }
}
