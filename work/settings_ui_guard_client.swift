import AppKit
import Combine

@MainActor
final class SettingsGuardClient: ObservableObject {
    struct Miss: Equatable {
        let appName: String
        let reason: String
        let detail: String?
        let date: Date
    }

    struct ExcludedApp: Identifiable {
        let bundleID: String
        let displayName: String
        let icon: NSImage
        var id: String { bundleID }

        init(_ id: String) {
            bundleID = id
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                displayName = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                    ?? url.deletingPathExtension().lastPathComponent
                icon = NSWorkspace.shared.icon(forFile: url.path)
            } else {
                displayName = id
                icon = NSWorkspace.shared.icon(for: .applicationBundle)
            }
        }
    }

    @Published private(set) var enabled = false
    @Published private(set) var paused = false
    @Published private(set) var running = false
    @Published private(set) var accessibilityGranted = false
    @Published private(set) var lastMiss: Miss?
    @Published private(set) var excluded: [ExcludedApp] = []
    @Published private(set) var error: String?
    // 收到辅助程序的状态快照后为真；启动或通信失败时回到假。
    @Published private(set) var loaded = false

    private struct Command {
        let sequence: Int
        let action: String
        let value: String?
    }

    private let helperURL = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Contents/Helpers/HaoGouInputGuard.app")
    private let token = UUID().uuidString
    private let source: String?
    private var observer: NSObjectProtocol?
    private var helper: NSRunningApplication?
    private var termination: NSKeyValueObservation?
    private var commands: [Command] = []
    private var sequence = 0
    private var revision = 0
    private var operationError: String?
    private var readError: String?
    private var disconnectWhenIdle = false

    init() {
        source = Bundle(url: helperURL)?.object(forInfoDictionaryKey: "HaoGouGuardTargetSource") as? String
        guard let source else { return }
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(source + ".guardControlState"), object: token, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated { self?.receive(note) }
        }
    }

    deinit {
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
        if let pid = helper?.processIdentifier, let source {
            Self.post(source: source, token: token, pid: pid, sequence: sequence + 1, action: "disconnect", value: nil)
        }
    }

    func refresh() { enqueue("refresh") }
    func setEnabled(_ enabled: Bool) { enqueue(enabled ? "enable" : "disable") }
    func pause() { enqueue("pause") }
    func resume() { enqueue("resume") }
    func requestAccessibility() { enqueue("requestAccessibility") }
    func add(appURL: URL) {
        guard appURL.isFileURL else { error = "请选择本地应用"; return }
        enqueue("add", value: appURL.path)
    }
    func remove(bundleID: String) { enqueue("remove", value: bundleID) }

    func disconnect() {
        disconnectWhenIdle = true
        if commands.isEmpty { closeConnection() }
    }

    private func enqueue(_ action: String, value: String? = nil) {
        disconnectWhenIdle = false
        if action == "refresh", commands.last?.action == "refresh" { return }
        sequence += 1
        commands.append(Command(sequence: sequence, action: action, value: value))
        if commands.count == 1 { startNext() }
    }

    private func startNext() {
        guard let command = commands.first else {
            if disconnectWhenIdle { closeConnection() }
            return
        }
        guard source != nil else { fail("找不到输入源保持辅助程序"); return }
        // 冷启动回调和跨进程回执共用截止时间；页面离开后也让已发送的写操作收尾。
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            if self.commands.first?.sequence == command.sequence { self.fail("读取输入源保持状态超时，请重试") }
        }
        if let helper, !helper.isTerminated {
            send(command)
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.openApplication(at: helperURL, configuration: config) { [weak self] app, _ in
            DispatchQueue.main.async {
                guard let self, self.commands.first?.sequence == command.sequence else { return }
                guard let app, !app.isTerminated, app.bundleURL?.standardizedFileURL.path == self.helperURL.standardizedFileURL.path else {
                    self.fail("未能启动输入源保持辅助程序，请重试")
                    return
                }
                self.helper = app
                self.revision = 0
                self.termination = app.observe(\.isTerminated, options: [.new]) { [weak self] app, _ in
                    DispatchQueue.main.async {
                        guard let self, app.isTerminated, self.helper === app else { return }
                        self.fail("输入源保持辅助程序已退出，请重试")
                    }
                }
                self.send(command)
            }
        }
    }

    private func send(_ command: Command) {
        guard commands.first?.sequence == command.sequence, let pid = helper?.processIdentifier, let source else { return }
        Self.post(source: source, token: token, pid: pid, sequence: command.sequence, action: command.action, value: command.value)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.send(command) }
    }

    private nonisolated static func post(source: String, token: String, pid: Int32, sequence: Int, action: String, value: String?) {
        var info: [String: Any] = ["source": source, "target": pid, "pid": getpid(), "sequence": sequence, "action": action]
        info["value"] = value
        DistributedNotificationCenter.default().postNotificationName(Notification.Name(source + ".guardControl"),
            object: token, userInfo: info, deliverImmediately: true)
    }

    private func receive(_ note: Notification) {
        guard let info = note.userInfo, info["source"] as? String == source, let helper,
              info["pid"] as? Int32 == helper.processIdentifier, let version = info["revision"] as? Int,
              let enabled = info["enabled"] as? Bool, let paused = info["paused"] as? Bool,
              let running = info["running"] as? Bool, let granted = info["accessibilityGranted"] as? Bool,
              let ids = info["excluded"] as? [String] else { return }
        let ack = info["sequence"] as? Int
        if let ack, ack != commands.first?.sequence { return }
        if version > revision {
            revision = version
            self.enabled = enabled
            self.paused = paused
            self.running = running
            accessibilityGranted = granted
            if excluded.map(\.bundleID) != ids { excluded = ids.map(ExcludedApp.init) }
            if let miss = info["lastMiss"] as? [String: Any], let name = miss["appName"] as? String,
               let reason = miss["reason"] as? String, let date = miss["date"] as? Date {
                lastMiss = Miss(appName: name, reason: reason, detail: miss["detail"] as? String, date: date)
            } else { lastMiss = nil }
            readError = info["readError"] as? String
            loaded = true
        }
        if ack != nil { operationError = info["error"] as? String }
        error = readError ?? operationError
        if ack != nil {
            commands.removeFirst()
            startNext()
        }
    }

    private func closeConnection() {
        if let source, let pid = helper?.processIdentifier {
            sequence += 1
            Self.post(source: source, token: token, pid: pid, sequence: sequence, action: "disconnect", value: nil)
        }
        termination = nil
        helper = nil
    }

    private func fail(_ message: String) {
        commands.removeAll()
        closeConnection()
        paused = false
        running = false
        loaded = false
        lastMiss = nil
        accessibilityGranted = false
        operationError = message
        error = message
    }
}
