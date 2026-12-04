#if HAOGOU_BACKUP_STORAGE_TESTS
import AppKit
import Darwin
import Foundation

@main enum BackupTests {
    static let exportFolder = "backup-fixture/user-export"
    static var checks: [String] = []
    static func require(_ condition: Bool, _ name: String) throws {
        guard condition else { throw NSError(domain: "BackupTest", code: 1, userInfo: [NSLocalizedDescriptionKey: name]) }
        checks.append(name)
    }
    static func rejects(_ name: String, _ operation: () throws -> Void) throws {
        do { try operation() } catch { checks.append(name); return }
        throw NSError(domain: "BackupTest", code: 2, userInfo: [NSLocalizedDescriptionKey: name])
    }
    static func make(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    static func changed(_ original: BackupArchive, schema: Int? = nil, engine: String? = nil, directories: [String]? = nil, files: [BackupFile]? = nil) -> BackupArchive {
        BackupArchive(format: original.format, schema: schema ?? original.schema, engine: engine ?? original.engine,
                      appVersion: original.appVersion, createdAt: original.createdAt, directories: directories ?? original.directories, files: files ?? original.files,
                      applicationLists: schema == 1 ? nil : original.applicationLists)
    }
    static func run(_ session: URL) throws {
        let root = session.appendingPathComponent("backup-fixture")
        try make(root)
        let profile = root.appendingPathComponent("InputMethod/TestPY"), backups = root.appendingPathComponent("Backups")
        try make(profile); try make(backups)
        let nested = profile.appendingPathComponent("InputSourceGuard")
        try make(nested)
        try Data("synthetic dictionary\n".utf8).write(to: profile.appendingPathComponent("sgim_usr.bin"))
        try Data("synthetic phrases\n".utf8).write(to: profile.appendingPathComponent("sgim_phrases.bin"))
        try Data("{\"enabled\":false}".utf8).write(to: nested.appendingPathComponent("configuration.json"))
        try PropertyListSerialization.data(fromPropertyList: ["schema": 2, "daily": ["2026-11-01": 42], "installedAt": Date(timeIntervalSince1970: 1_700_000_000)], format: .binary, options: 0)
            .write(to: profile.appendingPathComponent("LocalInputStatistics.history.plist"))
        try make(profile.appendingPathComponent("empty"))
        let listFolder = profile.deletingLastPathComponent().appendingPathComponent("SogouPY")
        try make(listFolder)
        let names = BackupStorage.applicationListNames
        let firstList = listFolder.appendingPathComponent(names[0]), secondList = listFolder.appendingPathComponent(names[1])
        let thirdList = listFolder.appendingPathComponent(names[2]), neighbor = listFolder.appendingPathComponent("unrelated")
        try Data("first".utf8).write(to: firstList)
        try Data().write(to: secondList)
        try Data("neighbor".utf8).write(to: neighbor)
        let archive = try BackupStorage.snapshot(profile, version: "0.5.26")
        try require(archive.schema == 2 && archive.applicationLists?.map(\.path) == Array(names.prefix(2)),
                    "only the two present allowlisted files are archived, including the empty file")
        let encoded = try BackupStorage.encode(archive)
        try require(BackupStorage.sameContents(archive, try BackupStorage.decode(encoded)), "archive roundtrip includes history, phrases, guard settings and empty directories")
        let output = root.appendingPathComponent("test.haogoubackup")
        try BackupStorage.export(archive, to: output)
        let selectedFolder = session.appendingPathComponent(exportFolder)
        try make(selectedFolder)
        let directoryFD = open(selectedFolder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        let directoryError = errno
        if directoryFD >= 0 { close(directoryFD) }
        try require(directoryFD < 0 && (directoryError == EPERM || directoryError == EACCES), "user destination directory cannot be opened for reading")
        let selectedFile = selectedFolder.appendingPathComponent("test.haogoubackup")
        try BackupStorage.export(archive, to: selectedFile)
        try rejects("export never overwrites an existing backup") { try BackupStorage.export(archive, to: selectedFile) }
        try require(try BackupStorage.read(selectedFile) == encoded, "export and import work when directory reads are denied, and existing export remains intact")
        let first = try BackupStorage.export(archive, in: selectedFolder)
        let second = try BackupStorage.export(archive, in: selectedFolder)
        let stem = first.deletingPathExtension().lastPathComponent
        try require(stem.range(of: "^好狗备份-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}$", options: .regularExpression) != nil
                    && second.lastPathComponent == stem + "-2.haogoubackup", "timestamp and collision suffix require no directory listing")
        try require(try BackupStorage.read(first) == encoded && BackupStorage.read(second) == encoded, "numbered export leaves the first archive intact")
        try rejects("truncated archive rejected") { _ = try BackupStorage.decode(Data(encoded.prefix(encoded.count / 2))) }
        var envelope = try PropertyListSerialization.propertyList(from: encoded, format: nil) as! [String: Any]
        var payload = envelope["payload"] as! Data; payload[0] ^= 1; envelope["payload"] = payload
        try rejects("payload checksum mismatch rejected") { _ = try BackupStorage.decode(PropertyListSerialization.data(fromPropertyList: envelope, format: .binary, options: 0)) }
        try rejects("future format rejected") { try BackupStorage.validate(changed(archive, schema: 3)) }
        let listBytes = Data("synthetic list".utf8)
        let list = BackupFile(path: names[0], bytes: listBytes, sha256: BackupStorage.digest(listBytes))
        func withLists(_ lists: [BackupFile]?, schema: Int = 2) -> BackupArchive {
            BackupArchive(format: archive.format, schema: schema, engine: archive.engine, appVersion: archive.appVersion,
                          createdAt: archive.createdAt, directories: [], files: [], applicationLists: lists)
        }
        try rejects("schema 2 requires an explicit list inventory") { try BackupStorage.validate(withLists(nil)) }
        try rejects("schema 1 cannot carry a list inventory") { try BackupStorage.validate(withLists([], schema: 1)) }
        try rejects("duplicate application list rejected") { try BackupStorage.validate(withLists([list, list])) }
        for name in ["../other", "unrelated.plist", names[0].uppercased()] {
            try rejects("non-native list path rejected") {
                try BackupStorage.validate(withLists([BackupFile(path: name, bytes: listBytes, sha256: list.sha256)]))
            }
        }
        try rejects("application list checksum mismatch rejected") {
            try BackupStorage.validate(withLists([BackupFile(path: names[0], bytes: Data(), sha256: list.sha256)]))
        }
        try rejects("different engine rejected") { try BackupStorage.validate(changed(archive, engine: "different")) }
        for path in ["../outside", "/absolute", "a/../../escape", "a//b", "a\\b", "a:b", "a\u{0}b"] {
            try rejects("unsafe archive path rejected: " + path.debugDescription) {
                try BackupStorage.validate(changed(archive, files: [BackupFile(path: path, bytes: Data(), sha256: BackupStorage.digest(Data()))]))
            }
        }
        try rejects("case-insensitive duplicate rejected") {
            try BackupStorage.validate(changed(archive, files: [BackupFile(path: "A", bytes: Data(), sha256: BackupStorage.digest(Data())), BackupFile(path: "a", bytes: Data(), sha256: BackupStorage.digest(Data()))]))
        }
        try rejects("file cannot also be a parent directory") {
            try BackupStorage.validate(changed(archive, directories: [], files: [BackupFile(path: "a/b", bytes: Data(), sha256: BackupStorage.digest(Data()))]))
        }
        try rejects("file checksum mismatch rejected") {
            try BackupStorage.validate(changed(archive, files: [BackupFile(path: "a", bytes: Data(), sha256: "wrong")]))
        }
        let link = profile.appendingPathComponent("outside")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: output)
        try rejects("profile symlink rejected without reading target") { _ = try BackupStorage.snapshot(profile, version: "test") }
        try FileManager.default.removeItem(at: link)
        try FileManager.default.linkItem(at: output, to: link)
        try rejects("hard linked file rejected") { _ = try BackupStorage.snapshot(profile, version: "test") }
        try FileManager.default.removeItem(at: link)
        guard mkfifo(link.path, 0o600) == 0 else { throw BackupError.io }
        try rejects("FIFO rejected without blocking") { _ = try BackupStorage.snapshot(profile, version: "test") }
        try FileManager.default.removeItem(at: link)
        do {
            let shared = try BackupLease(root: root, exclusive: false)
            try rejects("live reader blocks exclusive restore") { _ = try BackupLease(root: root, exclusive: true) }
            withExtendedLifetime(shared) {}
        }
        do {
            let exclusive = try BackupLease(root: root, exclusive: true)
            try rejects("restore blocks a newly started input process") { _ = try BackupLease(root: root, exclusive: false) }
            try rejects("restore blocks another restore") { _ = try BackupLease(root: root, exclusive: true) }
            withExtendedLifetime(exclusive) {}
        }
        let lease = try BackupLease(root: root, exclusive: true)
        defer { withExtendedLifetime(lease) {} }
        try Data("new data\n".utf8).write(to: profile.appendingPathComponent("sgim_usr.bin"))
        try Data("extra\n".utf8).write(to: profile.appendingPathComponent("extra.bin"))
        try Data("changed".utf8).write(to: firstList)
        try FileManager.default.removeItem(at: secondList)
        try Data("new".utf8).write(to: thirdList)
        let current = try BackupStorage.snapshot(profile, version: "test")
        let checkpoints = ["recoverySaved", "prepared"] + names.map { "list:" + $0 } + ["swapped", "verified"]
        for failure in checkpoints {
            try rejects("injected failure at " + failure) {
                _ = try BackupStorage.restore(archive, profile: profile, backups: backups, version: "test") { stage in
                    if stage == failure { throw BackupError.io }
                }
            }
            try require(BackupStorage.sameContents(current, try BackupStorage.snapshot(profile, version: "test")), "old profile retained after " + failure)
        }
        let recovery = try BackupStorage.restore(archive, profile: profile, backups: backups, version: "test")
        try require(BackupStorage.sameContents(archive, try BackupStorage.snapshot(profile, version: "test")), "whole-profile restore replaces data and removes stale extra files")
        try require(BackupStorage.sameContents(current, try BackupStorage.decode(BackupStorage.read(recovery))), "automatic pre-restore backup matches original bytes")
        try rejects("failed recovery backup stops restore") {
            _ = try BackupStorage.restore(current, profile: profile, backups: output, version: "test")
        }
        try require(BackupStorage.sameContents(archive, try BackupStorage.snapshot(profile, version: "test")), "failed recovery backup leaves profile unchanged")
        let legacy = try BackupStorage.decode(BackupStorage.encode(changed(current, schema: 1)))
        let legacyRecovery = try BackupStorage.restore(legacy, profile: profile, backups: backups, version: "test")
        let afterLegacy = try BackupStorage.snapshot(profile, version: "test")
        try require(afterLegacy.files == current.files && afterLegacy.applicationLists == archive.applicationLists,
                    "schema 1 restores profile and preserves present, empty and absent lists")
        try require(BackupStorage.sameContents(archive, try BackupStorage.decode(BackupStorage.read(legacyRecovery))),
                    "recovery before a legacy import contains all current lists")
        try require(try BackupStorage.read(neighbor) == Data("neighbor".utf8), "unlisted sibling remains intact")
        try FileManager.default.createSymbolicLink(at: thirdList, withDestinationURL: neighbor)
        try rejects("linked list cannot enter a backup") { _ = try BackupStorage.snapshot(profile, version: "test") }
        try FileManager.default.removeItem(at: thirdList)
        let parked = listFolder.deletingLastPathComponent().appendingPathComponent("parked")
        try FileManager.default.moveItem(at: listFolder, to: parked)
        try FileManager.default.createSymbolicLink(at: listFolder, withDestinationURL: parked)
        try rejects("linked list folder cannot redirect a restore") {
            _ = try BackupStorage.restore(archive, profile: profile, backups: backups, version: "test")
        }
        try FileManager.default.removeItem(at: listFolder)
        try rejects("newly created list directory rolls back") {
            _ = try BackupStorage.restore(archive, profile: profile, backups: backups, version: "test") { point in
                if point == "swapped" { throw BackupError.io }
            }
        }
        try require(!FileManager.default.fileExists(atPath: listFolder.path), "missing list directory retained after failure")
        _ = try BackupStorage.restore(archive, profile: profile, backups: backups, version: "test")
        try require(BackupStorage.sameContents(archive, try BackupStorage.snapshot(profile, version: "test")), "missing list folder recreated")
        var permissions = stat(); _ = stat(output.path, &permissions)
        try require(permissions.st_mode & 0o777 == 0o600, "backup is private to its owner")
        let report: [String: Any] = ["passed": true, "checks": checks, "personal_data_used": false]
        try JSONSerialization.data(withJSONObject: report, options: .prettyPrinted).write(to: session.appendingPathComponent("backup-storage-tests.json"))
    }

    static func main() {
        do {
            guard CommandLine.arguments.count == 3 else { throw BackupError.unsafePath }
            let root = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
            guard root.lastPathComponent.range(of: "^HT[0-9]{3}$", options: .regularExpression) != nil,
                  root.deletingLastPathComponent().lastPathComponent == "private" else { throw BackupError.unsafePath }
            let descriptor = try JSONSerialization.jsonObject(with: BackupStorage.read(root.appendingPathComponent("session.json"), limit: 1_048_576)) as! [String: Any]
            guard descriptor["ready"] as? Bool == true, descriptor["archived"] as? Bool != true else { throw BackupError.unsafePath }
            let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/" + root.lastPathComponent)
            let profile = base.appendingPathComponent("InputMethod/" + root.lastPathComponent + "PY")
            guard descriptor["profile"] as? String == profile.path else { throw BackupError.unsafePath }
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            var policy = "(version 1)(allow default)(deny network*)(deny process-exec)"
            for path in ["/Library/Input Methods/SGOffInput.app", "/Library/Input Methods/SogouInput.app", home + "/Library/Input Methods/HaoGouInput.app",
                         home + "/Library/Application Support/HaoGouInput", home + "/Library/Application Support/SGOff", home + "/Library/Application Support/Sogou"] {
                let quoted = "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
                policy += "(deny file-read* file-write* (subpath \(quoted)))"
            }
            let selectedFolder = root.appendingPathComponent(exportFolder).path
            let quotedFolder = "\"" + selectedFolder.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
            policy += "(deny file-read-data (literal \(quotedFolder)))"
            guard HaoGouBackupSandbox(policy) == 0 else { throw BackupError.unsafePath }
            let lease = try BackupLease(root: base, exclusive: true)
            defer { withExtendedLifetime(lease) {} }
            let destination = root.appendingPathComponent("native.haogoubackup")
            let domain = "dev." + root.lastPathComponent.lowercased() + "t.backup"
            switch CommandLine.arguments[2] {
            case "tests": try run(root)
            case "export", "failed-export":
                let archive = try BackupStorage.snapshot(profile, version: "0.5.26")
                if CommandLine.arguments[2] == "export" {
                    let folder = root.appendingPathComponent("native-export", isDirectory: true)
                    try make(folder)
                    let exported = try BackupStorage.exportUserBackup(archive, in: folder, domain: domain)
                    try require(exported.preferencesSaved && BackupStorage.lastExportFolder(domain: domain)?.path == folder.path,
                                "successful export records its completion date and destination folder")
                    try FileManager.default.moveItem(at: exported.url, to: destination)
                } else {
                    try rejects("export rejects a file as a destination directory") {
                        _ = try BackupStorage.exportUserBackup(archive, in: destination, domain: domain)
                    }
                    try require(BackupStorage.lastExportFolder(domain: domain)?.lastPathComponent == "native-export", "failed export preserves the previous destination")
                }
            case "restore", "crash-restore":
                let before = root.appendingPathComponent("native-recovery"); try make(before)
                let archive = try BackupStorage.decode(BackupStorage.read(destination))
                _ = try BackupStorage.restore(archive, profile: profile, backups: before, version: "0.5.26") { stage in
                    if CommandLine.arguments[2] == "crash-restore" && stage == "swapped" { _exit(73) }
                }
                try require(BackupStorage.sameContents(archive, try BackupStorage.snapshot(profile, version: "0.5.26")), "native profile restored byte for byte")
            case "check":
                let archive = try BackupStorage.decode(BackupStorage.read(destination))
                try require(BackupStorage.sameContents(archive, try BackupStorage.snapshot(profile, version: "0.5.26")), "interrupted atomic swap leaves a complete restored profile")
            default: throw BackupError.unsafePath
            }
        } catch { fputs("\(error); completed checks: \(checks)\n", stderr); exit(1) }
    }
}

#else
import AppKit
import Combine
import CryptoKit

// 仅编入 HT 设置副本，可在页面未切换、没有额外 reload 的情况下检查实际呈现模型。
@MainActor
private final class BackupWindowProbe {
    let controller: SettingsWindowController
    let root: URL
    let profile: URL
    let visible: Bool
    var subscription: AnyCancellable?
    var closeObserver: AnyCancellable?
    var stayedOpen = true
    var transitions: [[String: Bool]] = []
    var model: SettingsModel { controller.model }

    init(_ controller: SettingsWindowController, root: URL, profile: URL, visible: Bool) {
        self.controller = controller
        self.root = root
        self.profile = profile
        self.visible = visible
        let window = controller.window!
        closeObserver = NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: window)
            .sink { [weak self] _ in self?.stayedOpen = false }
        subscription = model.$backupPaused.dropFirst().sink { [weak self] paused in
            DispatchQueue.main.async {
                guard let self else { return }
                let onScreen = window.isVisible && window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
                    .map { CGDisplayIsBuiltin(($0 as! NSNumber).uint32Value) != 0 } == true
                let content = window.contentView!
                let center = NSPoint(x: content.bounds.midX, y: content.bounds.midY)
                let blocked = content.superview?.hitTest(content.convert(center, to: content.superview?.superview))?.identifier?.rawValue == "HaoGouBackupShield"
                var observation = ["paused": paused, "same_window": self.controller.window === window && NSApp.windows.contains(window),
                    "presentation": self.visible ? onScreen : !window.isVisible, "blocked": blocked,
                    "dimmed": window.contentView!.alphaValue < 1, "close_enabled": window.standardWindowButton(.closeButton)!.isEnabled]
                guard self.visible else { self.transitions.append(observation); return }
                // 鼠标事件只进 HT 窗口自己的队列，验证侧栏上的实际输入控件。
                guard let field = self.model.searchField, field.window === window else { return }
                let point = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { return }
                    NSApp.postEvent(event, atStart: false)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                    let editing = field.currentEditor().map { window.firstResponder === $0 } ?? false
                    observation["mouse"] = editing != paused
                    window.makeFirstResponder(nil)
                    self.transitions.append(observation)
                }
            }
        }
    }

    func snapshot() -> [String: Any] {
        let rows = model.phrases.map { [$0.abbreviation, $0.phrase, $0.position] }.sorted { $0.lexicographicallyPrecedes($1) }
        let encoded = try! JSONSerialization.data(withJSONObject: rows)
        return ["phrase_list": Data(SHA256.hash(data: encoded)).base64EncodedString(),
         "setting": model.state("apps.browserEnglish")?.value ?? -1,
         "phrase": model.phrases.contains { $0.abbreviation == "htbackup" },
         "saved_phrase": model.phrases.contains { $0.abbreviation == "htsaved" && $0.phrase == "原备份短语" },
         "app_checks": Dictionary(uniqueKeysWithValues: model.applications.map { ($0.identifier, $0.checks.map(\.boolValue)) }),
         "rule_scope": model.applicationRules.first?.scope ?? -1,
         "temporary_application": model.applications.contains { $0.identifier == "com.apple.TextEdit" },
         "today": model.statistics.today ?? -1, "total": model.statistics.total ?? -1]
    }

    func edit(_ changed: Bool) throws {
        let backend = model.backend
        backend.setSettingValue(changed ? 1 : 0, forKey: "apps.browserEnglish")
        backend.addApplicationURLs([Bundle.main.bundleURL])
        for column in 0..<3 {
            if let error = backend.setApplicationScope(2, column: column) { throw NSError(domain: error, code: 1) }
            if let error = backend.setApplicationChecked(!changed, identifier: Bundle.main.bundleIdentifier!, column: column) {
                throw NSError(domain: error, code: 3)
            }
        }
        if changed {
            backend.addApplicationURLs([URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                        URL(fileURLWithPath: "/System/Applications/Notes.app")])
            for column in 0..<3 {
                if let error = backend.setApplicationChecked(true, identifier: "com.apple.Notes", column: column) {
                    throw NSError(domain: error, code: 3)
                }
            }
            let previous = backend.phraseRows().filter { $0.abbreviation == "htsaved" }
            if let error = backend.deletePhrases(previous.map(\.identifier)) { throw NSError(domain: error, code: 2) }
        } else {
            if let error = backend.setApplicationScope(1, column: 0) { throw NSError(domain: error, code: 4) }
        }
        let row = HaoGouPhraseRow()
        row.identifier = UUID().uuidString
        row.abbreviation = changed ? "htbackup" : "htsaved"
        row.phrase = changed ? "隔离备份短语" : "原备份短语"
        row.position = "1"
        if let error = backend.savePhrase(row) { throw NSError(domain: error, code: 5) }
        let stats: NSDictionary = ["day": StatisticsCalendar.dayFormat.string(from: Date()), "updated": Date(),
                                   "today": changed ? 4321 : 1, "total": changed ? 9876543 : 321]
        try stats.write(to: profile.appendingPathComponent("LocalInputStatistics.plist"))
        model.reload()
        model.reloadApplications()
        model.loadPhrases()
        model.reloadStatistics()
    }

    func tick() {
        if visible && controller.window?.isVisible != true { stayedOpen = false }
        let command = root.appendingPathComponent("backup-window-command")
        guard let action = try? String(contentsOf: command, encoding: .utf8),
              (try? FileManager.default.removeItem(at: command)) != nil else { return }
        var result: [String: Any] = [:]
        do {
            switch action {
            case "seed": try edit(false)
            case "edit": try edit(true)
            case "export": model.backend.exportBackup()
            case "import": model.backend.importBackup()
            case "readExport":
                // 输入进程在导出前刚写出了统计，记录这份归档实际包含的值。
                model.reloadStatistics()
            case "finish": DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { NSApp.terminate(nil) }
            case "inspect": break
            default: throw NSError(domain: "unknown backup probe command", code: 1)
            }
        } catch { result["error"] = String(describing: error) }
        result["stayed_open"] = stayedOpen
        result["values"] = snapshot()
        result["transitions"] = transitions
        result["pid"] = ProcessInfo.processInfo.processIdentifier
        let data = try! JSONSerialization.data(withJSONObject: result)
        try! data.write(to: root.appendingPathComponent("backup-window-reply.json"), options: .atomic)
    }
}

extension SettingsWindowController {
    @objc func startBackupWindowProbe() {
        let env = ProcessInfo.processInfo.environment
        let root = URL(fileURLWithPath: env["HAOGOU_BACKUP_TEST_ROOT"]!)
        let profile = URL(fileURLWithPath: env["HAOGOU_BACKUP_TEST_PROFILE"]!)
        let probe = BackupWindowProbe(self, root: root, profile: profile, visible: env["HAOGOU_BACKUP_VISIBLE"] == "1")
        model.show(.apps)
        let timer = Timer(timeInterval: 0.03, repeats: true) { _ in MainActor.assumeIsolated { probe.tick() } }
        RunLoop.main.add(timer, forMode: .common)
    }
}
#endif
