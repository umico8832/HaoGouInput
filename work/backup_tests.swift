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
                      appVersion: original.appVersion, createdAt: original.createdAt, directories: directories ?? original.directories, files: files ?? original.files)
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
        let archive = try BackupStorage.snapshot(profile, version: "0.5.26")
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
        try rejects("future format rejected") { try BackupStorage.validate(changed(archive, schema: 2)) }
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
        let current = try BackupStorage.snapshot(profile, version: "test")
        for failure in ["recoverySaved", "prepared", "swapped", "verified"] {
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
