import AppKit
import Carbon
import Darwin
import Foundation
import UniformTypeIdentifiers

struct BackupContext {
    let host: URL
    let root: URL
    let profile: URL
    let source: String
    let version: String
    let identifier: String
    let testRoot: URL?

    init(bundle: Bundle = .main) throws {
        let helper = bundle.bundleURL.standardizedFileURL
        host = helper.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        try BackupStorage.canonical(helper)
        guard helper.lastPathComponent == "HaoGouBackup.app", helper.deletingLastPathComponent().lastPathComponent == "Helpers",
              let info = Bundle(url: host)?.infoDictionary,
              info["HaoGouDataBackupProtocol"] as? Int == 1,
              let version = info["HaoGouProjectVersion"] as? String,
              let identifier = bundle.bundleIdentifier,
              let source = bundle.infoDictionary?["HaoGouBackupSource"] as? String else { throw BackupError.incompatible }
        self.source = source; self.version = version
        self.identifier = identifier
#if HAOGOU_BACKUP_TESTING
        guard identifier.range(of: "^dev\\.ht[0-9]{3}t\\.backup$", options: .regularExpression) != nil,
              let work = bundle.infoDictionary?["HaoGouDevelopmentWorkDirectory"] as? String else { throw BackupError.unsafePath }
        let namespace = String(identifier.split(separator: ".")[1].dropLast()).uppercased()
        let session = URL(fileURLWithPath: work).appendingPathComponent("private/" + namespace)
        root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/" + namespace)
        profile = root.appendingPathComponent("InputMethod/" + namespace + "PY")
        // 会话目录在文稿文件夹里，经 NSWorkspace 启动的测试辅助程序每次都是新身份，读写那里会弹系统权限对话框；
        // 所以描述副本和测试报告都放在会话自己的数据根目录。
        guard namespace.range(of: "^HT[0-9]{3}$", options: .regularExpression) != nil,
              session.deletingLastPathComponent().lastPathComponent == "private",
              bundle.infoDictionary?["HaoGouDevelopmentWorkDirectory"] as? String == session.deletingLastPathComponent().deletingLastPathComponent().path,
              identifier == "dev." + namespace.lowercased() + "t.backup",
              let descriptor = try JSONSerialization.jsonObject(with: BackupStorage.read(root.appendingPathComponent("test-session.json"), limit: 1_048_576)) as? [String: Any],
              descriptor["ready"] as? Bool == true, descriptor["archived"] as? Bool != true,
              descriptor["source_id"] as? String == source,
              descriptor["app"] as? String == session.appendingPathComponent("HaoGouInput.app").path,
              host == session.appendingPathComponent("HaoGouInput.app"),
              descriptor["profile"] as? String == profile.path,
              let owner = descriptor["owner_pid"] as? Int32, owner > 1, kill(owner, 0) == 0 else { throw BackupError.unsafePath }
        testRoot = root
#else
        guard host.path == "/Library/Input Methods/SGOffInput.app",
              info["CFBundleIdentifier"] as? String == "dev.sgoff.inputmethod.sogou",
              source == "dev.sgoff.inputmethod.sogou.pinyin", identifier == "dev.haogou.backup" else { throw BackupError.unsafePath }
        root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/HaoGouInput")
        profile = root.appendingPathComponent("InputMethod/HaoGouPY")
        testRoot = nil
#endif
        try BackupStorage.directory(root)
        try BackupStorage.directory(profile)
    }

    func restrictProcess() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        func quote(_ path: String) -> String { "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        var policy = "(version 1)(allow default)(deny network*)(deny process-exec)"
        for path in [host.path, "/Library/Input Methods/SogouInput.app", home + "/Library/LaunchAgents", "/Library/LaunchAgents"] {
            policy += "(deny file-write* (subpath \(quote(path))))"
        }
        for path in [home + "/Library/Application Support/Sogou", home + "/Library/Application Support/com.sogou.inputmethod.sogou", home + "/Library/Application Support/AddressBook"] {
            policy += "(deny file-read* file-write* (subpath \(quote(path))))"
        }
#if HAOGOU_BACKUP_TESTING
        if let destination = Bundle.main.infoDictionary?["HaoGouBackupTestExportDirectory"] as? String {
            policy += "(deny file-read-data (literal \(quote(destination))))"
        }
        for path in ["/Library/Input Methods/SGOffInput.app", home + "/Library/Input Methods/HaoGouInput.app", home + "/Library/Application Support/HaoGouInput", home + "/Library/Application Support/SGOff"] {
            policy += "(deny file-read* file-write* (subpath \(quote(path))))"
        }
#endif
        guard HaoGouBackupSandbox(policy) == 0 else { throw BackupError.unsafePath }
    }
}

final class BackupCoordinator {
    let context: BackupContext
    private var originalSource: String?
    private var neutralSource: String?
    private var operationLock: Int32 = -1
    private var lease: BackupLease?
    private var pausedSettings = Set<pid_t>()

    func begin() throws {
        operationLock = HaoGouOpenBackupOperationLock(context.root.path, 1)
        guard operationLock >= 0 else { throw BackupError.busy }
    }

    private func isSettings(_ app: NSRunningApplication) -> Bool {
        let name = context.testRoot == nil ? "SGOffPreference.app" : "HaoGouSettings.app"
        return app.bundleURL?.path == context.host.appendingPathComponent("Contents/" + name).path
    }

    func pauseSettings() throws {
        stage = "pauseSettings"
        for app in running().filter(isSettings) where !pausedSettings.contains(app.processIdentifier) {
            let request = UUID().uuidString
            let center = DistributedNotificationCenter.default()
            var paused: Bool?
            let observer = center.addObserver(forName: Notification.Name(context.source + ".settingsBackupPaused"), object: request, queue: .main) { note in
                if note.userInfo?["pid"] as? Int32 == app.processIdentifier { paused = note.userInfo?["paused"] as? Bool }
            }
            defer { center.removeObserver(observer) }
            center.postNotificationName(Notification.Name(context.source + ".pauseForDataBackup"), object: nil,
                userInfo: ["request": request, "source": context.source, "pid": getpid(), "target": app.processIdentifier], deliverImmediately: true)
            try wait { paused != nil || Self.gone(app) }
            if Self.gone(app) { continue }
            guard paused == true else { throw BackupError.busy }
            pausedSettings.insert(app.processIdentifier)
        }
    }

    private func remainingWriters() -> [NSRunningApplication] {
        running().filter { !(isSettings($0) && pausedSettings.contains($0.processIdentifier)) }
    }

    private(set) var stage = "idle"
    init(_ context: BackupContext) { self.context = context }

    static func sourceID(_ source: TISInputSource) -> String? {
        guard let value = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
    }
    static func currentSource() -> String? {
        TISCopyCurrentKeyboardInputSource().map { sourceID($0.takeRetainedValue()) } ?? nil
    }
    func applications() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            guard $0.processIdentifier != getpid(), let path = $0.bundleURL?.path else { return false }
            return path == context.host.path || path.hasPrefix(context.host.path + "/")
        }
    }
    // 正式环境里别的进程退出后，NSRunningApplication.isTerminated 可能一直不刷新；以内核里进程是否还在为准。
    static func gone(_ app: NSRunningApplication) -> Bool {
        app.isTerminated || (kill(app.processIdentifier, 0) != 0 && errno == ESRCH)
    }
    func running() -> [NSRunningApplication] { applications().filter { !Self.gone($0) } }
    func wait(until predicate: () -> Bool, seconds: Double = 8) throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !predicate() {
            guard Date() < deadline else { throw BackupError.busy }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }
    func requestQuit(_ app: NSRunningApplication) {
        DistributedNotificationCenter.default().postNotificationName(Notification.Name(context.source + ".quitForDataBackup"), object: nil,
            userInfo: ["request": UUID().uuidString, "pid": getpid(), "target": app.processIdentifier, "source": context.source], deliverImmediately: true)
    }
    func prepare() throws {
        stage = "switchSource"
        guard Thread.isMainThread else { throw BackupError.busy }
        if Self.currentSource() == context.source {
            originalSource = context.source
            guard let neutral = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
                  Self.sourceID(neutral) != context.source, TISSelectInputSource(neutral) == noErr else { throw BackupError.busy }
            neutralSource = Self.sourceID(neutral)
        }
        try pauseSettings()
        let otherApps = remainingWriters().filter { $0.bundleURL?.path != context.host.path }
        stage = "quitHelpers"
        for app in otherApps { requestQuit(app) }
        try wait { otherApps.allSatisfy(Self.gone) }
        let inputs = applications().filter { $0.bundleURL?.path == context.host.path }
        for app in inputs {
            stage = "flushInput"
            let request = UUID().uuidString
            var acknowledgement: Bool?
            let observer = DistributedNotificationCenter.default().addObserver(forName: Notification.Name(context.source + ".dataBackupPrepared"), object: nil, queue: .main) { note in
                if note.userInfo?["request"] as? String == request, note.userInfo?["pid"] as? Int32 == app.processIdentifier {
                    acknowledgement = note.userInfo?["saved"] as? Bool
                }
            }
            defer { DistributedNotificationCenter.default().removeObserver(observer) }
            DistributedNotificationCenter.default().postNotificationName(Notification.Name(context.source + ".prepareDataBackup"), object: nil,
                userInfo: ["request": request, "pid": getpid(), "source": context.source], deliverImmediately: true)
            try wait { acknowledgement != nil || Self.gone(app) }
            guard acknowledgement == true else { throw BackupError.io }
            stage = "terminateInput"
            requestQuit(app)
        }
        stage = "waitForExit"
        try wait { self.remainingWriters().isEmpty }
        stage = "exclusiveLock"
        lease = try BackupLease(root: context.root, exclusive: true)
        guard remainingWriters().isEmpty else { lease = nil; throw BackupError.busy }
        stage = "ready"
    }
    // 失败时给用户看的位置说明：卡在哪一步、哪些好狗程序还没退出、当前输入源。不含数据内容。
    var failureDetail: String {
        let steps = ["switchSource": "切换到英文键盘布局", "pauseSettings": "等待设置暂停编辑并释放数据锁", "quitHelpers": "等待辅助程序退出", "flushInput": "等待输入法保存数据",
                     "terminateInput": "请求输入法退出", "waitForExit": "等待好狗输入法退出", "exclusiveLock": "独占数据目录"]
        let names = remainingWriters().map { $0.bundleURL?.lastPathComponent ?? String($0.processIdentifier) }
        return "卡在：" + (steps[stage] ?? stage) + (names.isEmpty ? "" : "\n仍在运行：" + names.joined(separator: "、"))
            + "\n当前输入源：" + (Self.currentSource() ?? "未知")
    }
    @discardableResult func finish() -> Bool {
        lease = nil
        defer {
            originalSource = nil; neutralSource = nil
            if operationLock >= 0 { close(operationLock); operationLock = -1 }
        }
        guard let originalSource, Self.currentSource() == neutralSource else { return true }
        let filter = [kTISPropertyInputSourceID as String: originalSource] as CFDictionary
        guard let sources = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource], let source = sources.first else { return false }
        return TISSelectInputSource(source) == noErr && Self.currentSource() == originalSource
    }
}

final class BackupApplication: NSObject, NSApplicationDelegate {
    private enum Action { case choose, export, `import` }
    let context: BackupContext
    let coordinator: BackupCoordinator
    private var started = false
    private var failureDetail: String?
#if HAOGOU_BACKUP_TESTING
    private var testSteps: [String] = []
    private var testFailure: String?
    private let testScenario: String?
    private let testExportDirectory = Bundle.main.infoDictionary?["HaoGouBackupTestExportDirectory"] as? String
    private let testChooseExport = Bundle.main.infoDictionary?["HaoGouBackupTestChooseExport"] as? Bool == true
    private var testPanel: [String: Any] = [:]
    private var testCompletionButtons: [String] = []
#endif
    init(_ context: BackupContext) {
        self.context = context
        coordinator = BackupCoordinator(context)
#if HAOGOU_BACKUP_TESTING
        testScenario = context.testRoot.flatMap { try? String(contentsOf: $0.appendingPathComponent("backup-test-scenario"), encoding: .utf8) }
#endif
    }

    @discardableResult func alert(_ title: String, _ text: String, buttons: [String] = ["好"]) -> NSApplication.ModalResponse {
#if HAOGOU_BACKUP_TESTING
        testSteps.append(title)
        if title == "操作未完成" { testFailure = text }
        if title == "备份与恢复", testChooseExport { return .alertFirstButtonReturn }
        if title == "备份已导出" { testCompletionButtons = buttons }
        if title == "准备操作", testScenario != "cancel", Bundle.main.infoDictionary?["HaoGouBackupTestConfirmRestore"] as? Bool == true {
            return .alertFirstButtonReturn
        }
        return title == "备份与恢复" ? .alertThirdButtonReturn : .alertSecondButtonReturn
#else
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = text
        buttons.forEach { alert.addButton(withTitle: $0) }
        return alert.runModal()
#endif
    }

    func chooseFile(_ panel: NSOpenPanel) -> URL? {
#if HAOGOU_BACKUP_TESTING
        testSteps.append(panel.title)
        if panel.canChooseDirectories {
            testPanel = ["files": panel.canChooseFiles, "directories": panel.canChooseDirectories,
                         "multiple": panel.allowsMultipleSelection, "prompt": panel.prompt]
            return testExportDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
        }
        return context.testRoot?.appendingPathComponent("backup-import-fixture.haogoubackup")
#else
        return panel.runModal() == .OK ? panel.url : nil
#endif
    }

    func work<T>(_ title: String, _ action: @escaping () throws -> T) throws -> T {
#if HAOGOU_BACKUP_TESTING
        testSteps.append(title)
        let waitForProgress = { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
        let closeProgress = {}
#else
        let progress = NSAlert(); progress.messageText = title
        progress.informativeText = "请稍候，完成后会显示结果。"
        progress.addButton(withTitle: "正在处理").isEnabled = false
        progress.window.standardWindowButton(.closeButton)?.isEnabled = false
        let waitForProgress = { _ = progress.runModal() }
        let closeProgress = { NSApp.stopModal(); progress.window.orderOut(nil) }
#endif
        var result: Result<T, Error>?
        DispatchQueue.global(qos: .userInitiated).async {
            let value = Result { try action() }
            DispatchQueue.main.async { result = value; closeProgress() }
        }
        while result == nil { waitForProgress() }
        guard let result else { throw BackupError.io }
        return try result.get()
    }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        start(.choose)
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.count == 1, let request = urls.first?.absoluteString else { return }
        switch request {
        case context.identifier + "://export": start(.export)
        case context.identifier + "://import": start(.import)
        default: break
        }
    }

    private func start(_ action: Action) {
        guard !started else { return }
        started = true
        // 等待保存回执和进度窗口结束时都要处理主队列回调，不能在主队列任务内进入这些嵌套事件循环。
        RunLoop.main.perform { self.run(action) }
    }

    private func run(_ action: Action) {
        do { try coordinator.begin() } catch { alert("无法开始", BackupError.busy.localizedDescription); NSApp.terminate(nil); return }
#if !HAOGOU_BACKUP_TESTING
        NSApp.activate(ignoringOtherApps: true)
#else
        let sourceBefore = BackupCoordinator.currentSource()
        let inputPIDs = BackupCoordinator(context).running().filter { $0.bundleURL?.path == context.host.path }.map(\.processIdentifier)
#endif
        do {
            try coordinator.pauseSettings()
            switch action {
            case .choose:
                let choice = alert("备份与恢复", "备份个人词库、学习记录、自定义短语、设置和输入统计。", buttons: ["导出备份…", "导入备份…", "取消"])
                if choice == .alertFirstButtonReturn { try exportBackup() }
                else if choice == .alertSecondButtonReturn { try importBackup() }
            case .export: try exportBackup()
            case .import: try importBackup()
            }
        } catch {
            if failureDetail == nil && coordinator.stage == "pauseSettings" { failureDetail = coordinator.failureDetail }
            coordinator.finish()
            let message = (error as? BackupError)?.localizedDescription ?? BackupError.io.localizedDescription
            alert("操作未完成", message + (failureDetail.map { "\n\n" + $0 } ?? ""))
        }
        coordinator.finish()
#if HAOGOU_BACKUP_TESTING
        if let root = context.testRoot {
            let report: [String: Any] = ["passed": testFailure == nil, "source": context.source,
                                        "source_before": sourceBefore ?? "", "source_after": BackupCoordinator.currentSource() ?? "",
                                        "input_pids": inputPIDs, "failure_detail": testFailure ?? "", "no_personal_data_used": true,
                                        "arguments": CommandLine.arguments.count - 1, "steps": testSteps,
                                        "export_panel": testPanel, "completion_buttons": testCompletionButtons]
            try? JSONSerialization.data(withJSONObject: report).write(to: root.appendingPathComponent("backup-launch.json"), options: .atomic)
        }
#endif
        NSApp.terminate(nil)
    }

    func confirm(_ details: String) -> Bool {
        alert("准备操作", details + "\n\n操作期间设置暂停编辑，好狗输入法暂时停用；完成后尝试恢复原输入源。", buttons: ["继续", "取消"]) == .alertFirstButtonReturn
    }
    func exportBackup() throws {
        let panel = NSOpenPanel()
        panel.title = "导出好狗备份"; panel.canCreateDirectories = true
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = "备份到这里"
        panel.directoryURL = BackupStorage.lastExportFolder(domain: context.identifier)
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents", isDirectory: true)
        guard let folder = chooseFile(panel) else { return }
        guard ![context.root, context.host].contains(where: { folder.path == $0.path || folder.path.hasPrefix($0.path + "/") })
        else { throw BackupError.unsafePath }
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        try BackupStorage.directory(folder)
        do { try coordinator.prepare() } catch { failureDetail = coordinator.failureDetail; throw error }
        let result = try work("正在导出备份") { [context] in
            try BackupStorage.exportUserBackup(BackupStorage.snapshot(context.profile, version: context.version),
                                               in: folder, domain: context.identifier)
        }
        let restored = coordinator.finish()
        let choice = alert("备份已导出", result.url.path + (result.preferencesSaved ? "" : "\n无法记录上次备份时间和文件夹。")
            + (restored ? "" : "\n请从系统输入菜单重新选择好狗输入法。"), buttons: ["好", "在访达中显示"])
#if !HAOGOU_BACKUP_TESTING
        if choice == .alertSecondButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting([result.url])
        }
#endif
    }
    func importBackup() throws {
        let panel = NSOpenPanel(); panel.title = "导入好狗备份"
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(exportedAs: "dev.haogou.backup", conformingTo: .data)]
        guard let source = chooseFile(panel) else { return }
        let archive = try work("正在检查备份") { try BackupStorage.decode(BackupStorage.read(source)) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let date = formatter.string(from: archive.createdAt)
        guard confirm("备份时间：\(date)\n好狗版本：\(archive.appVersion)\n\n导入会整体替换当前用户数据。恢复前将自动保存现有数据的备份。") else { return }
        do { try coordinator.prepare() } catch { failureDetail = coordinator.failureDetail; throw error }
        let recovery = try work("正在恢复备份") { [context] in
            let backups = context.root.appendingPathComponent("Backups")
            if !FileManager.default.fileExists(atPath: backups.path) {
                try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            }
#if HAOGOU_BACKUP_TESTING
            if self.testScenario == "crashAfterSwap" {
                return try BackupStorage.restore(archive, profile: context.profile, backups: backups, version: context.version) { stage in
                    if stage == "swapped" { _exit(73) }
                }
            }
#endif
            return try BackupStorage.restore(archive, profile: context.profile, backups: backups, version: context.version)
        }
        let restored = coordinator.finish()
        alert("备份已恢复", "恢复前的数据备份保存在：\n" + recovery.path + (restored ? "" : "\n请从系统输入菜单重新选择好狗输入法。"))
    }
}
