import AppKit
import ApplicationServices
import Foundation
import UniformTypeIdentifiers

final class GuardSettingsController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    let context: GuardRuntimeContext
    let checkbox = NSButton(checkboxWithTitle: "自动换回好狗输入法", target: nil, action: nil)
    let table = NSTableView()
    let emptyLabel = NSTextField(labelWithString: "所有应用都会自动换回")
    let removeButton = NSButton(title: "移除", target: nil, action: nil)
    let pauseButton = NSButton(title: "临时暂停", target: nil, action: nil)
    let permissionButton = NSButton(title: "授权辅助功能…", target: nil, action: nil)
    let status = NSTextField(labelWithString: "")
    private(set) var configuration = InputSourceGuardConfiguration.disabled
    private var operationMessage: String?
    var targetAvailable: () -> Bool
    var permissionAvailable: () -> Bool = { AXIsProcessTrusted() }
    var prepareRuntime: (() throws -> Void)?
    var stopPreparedRuntime: (() -> Void)?
    var onPause: (() -> Bool)?
    var onClose: (() -> Void)?
    var runtimeRunning: () -> Bool = { false }
    var runtimePaused: () -> Bool = { false }
    var lastMiss: () -> GuardMiss? = { nil }

    init(context: GuardRuntimeContext, targetAvailable: @escaping () -> Bool) {
        self.context = context
        self.targetAvailable = targetAvailable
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
        reload()
    }

    required init?(coder: NSCoder) { nil }

    func reload() {
        do { configuration = try GuardFileStore.load(context.directory); refresh() }
        catch { configuration = .disabled; operationMessage = "设置读取失败，保持功能已停用"; refresh() }
    }

    func refresh() {
        checkbox.state = configuration.enabled ? .on : .off
        checkbox.isEnabled = configuration.enabled || (context.validated && targetAvailable() && permissionAvailable())
        pauseButton.isEnabled = configuration.enabled && context.validated && runtimeRunning()
        let paused = runtimeRunning() && runtimePaused()
        pauseButton.title = paused ? "继续保持" : "临时暂停"
        removeButton.isEnabled = !configuration.excluded.isEmpty && !table.selectedRowIndexes.isEmpty
        permissionButton.isHidden = !context.validated || permissionAvailable()
        status.stringValue = operationMessage ?? (!context.validated ? "此版本暂未开放自动保持" :
            !permissionAvailable() ? "需要辅助功能权限" : !targetAvailable() ? "请先启用好狗输入法" :
            configuration.enabled ? (runtimeRunning() ? (paused ? "已临时暂停" : "已开启") : "尚未运行") : "已关闭")
        if operationMessage == nil, runtimeRunning(), let miss = lastMiss() {
            status.stringValue += "\n" + Self.describe(miss)
        }
        emptyLabel.isHidden = !configuration.excluded.isEmpty
        table.reloadData()
    }

    static func describe(_ miss: GuardMiss) -> String {
        let reason: String
        switch miss.reason {
        case .excluded: reason = "在不自动换回的应用里"
        case .secure: reason = "密码框或安全输入"
        case .unrecognized(let role): reason = "认不出是输入框" + (role.map { "（\($0)）" } ?? "")
        case .recentlyRestored: reason = "同一输入框刚换回过，15 秒内让步"
        case .rateLimited: reason = "短时间内切换太频繁"
        case .targetUnavailable: reason = "好狗输入法未启用"
        case .verificationFailed: reason = "执行前焦点或输入源已变化"
        case .selectionFailed: reason = "系统拒绝切换"
        case .untrusted: reason = "没有辅助功能权限"
        case .unreadable: reason = "读不到当前输入框"
        }
        let url = miss.applicationID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
        let name = url.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String }
            ?? url?.deletingPathExtension().lastPathComponent ?? miss.applicationID ?? "未知应用"
        let time = DateFormatter.localizedString(from: miss.date, dateStyle: .none, timeStyle: .short)
        return "上次没换回：\(name) · \(reason) · \(time)"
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
            else { operationMessage = "无法识别所选应用，请选择应用程序包"; refresh(); throw GuardError.invalidConfiguration }
            identifiers.append(id)
        }
        let applications = Array(Set(identifiers)).sorted()
        do {
            try persist(InputSourceGuardConfiguration(schema: 2, enabled: configuration.enabled,
                                                      excluded: applications, source: configuration.source ?? context.source))
        } catch {
            operationMessage = "应用列表未保存，请重试"; refresh(); throw error
        }
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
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

    private func persist(_ value: InputSourceGuardConfiguration) throws {
        try GuardFileStore.save(value, directory: context.directory)
        configuration = value
        operationMessage = nil
        refresh()
    }

    @objc private func toggleEnabled() {
        do { try setEnabled(checkbox.state == .on) }
        catch { operationMessage = "未能更改，保持原有设置"; refresh() }
    }
    @objc private func chooseApplications() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.applicationBundle]; panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.canChooseDirectories = false; panel.canChooseFiles = true
        panel.beginSheetModal(for: window!) { [weak self] response in
            guard response == .OK, let self else { return }
            do { try self.addApplications(panel.urls) }
            catch { self.refresh() }
        }
    }
    @objc private func removeApplications() {
        let applications = configuration.excluded.enumerated().filter { !table.selectedRowIndexes.contains($0.offset) }.map(\.element)
        do {
            try persist(InputSourceGuardConfiguration(schema: 2, enabled: configuration.enabled,
                                                      excluded: applications, source: configuration.source))
        } catch { operationMessage = "应用列表未保存，请重试"; refresh() }
    }
    @objc private func togglePause() {
        guard onPause?() != nil else { return }
        refresh()
    }
    @objc private func requestPermission() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }
    func numberOfRows(in tableView: NSTableView) -> Int { configuration.excluded.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = configuration.excluded[row]
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
        let name = url.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String } ?? url?.deletingPathExtension().lastPathComponent ?? id
        return NSTextField(labelWithString: name)
    }
    func tableViewSelectionDidChange(_ notification: Notification) { removeButton.isEnabled = !configuration.excluded.isEmpty && !table.selectedRowIndexes.isEmpty }
    func windowDidBecomeKey(_ notification: Notification) { refresh() }
    func windowWillClose(_ notification: Notification) { onClose?() }
}
