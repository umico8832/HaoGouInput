import CoreFoundation
import CryptoKit
import Darwin
import Foundation

enum BackupError: Error, LocalizedError {
    case invalid, incompatible, unsafePath, busy, io, changed, rollback(URL)
    var errorDescription: String? {
        switch self {
        case .invalid: return "备份不完整、已损坏或格式不正确。"
        case .incompatible: return "此备份的格式或输入引擎版本与当前好狗不兼容。"
        case .unsafePath: return "目录或文件不符合要求，请选择本机上的普通文件夹。"
        case .busy: return "好狗仍在使用数据，或已有备份操作正在进行。请稍后重试。"
        case .io: return "文件操作未完成，请检查可用空间和文件夹权限。"
        case .changed: return "操作期间数据发生变化，已停止操作。"
        case .rollback(let url): return "恢复未完成，旧数据仍保存在：\(url.path)。请保留该目录和恢复前备份。"
        }
    }
}

struct BackupFile: Codable, Equatable {
    let path: String
    let bytes: Data
    let sha256: String
}

struct BackupArchive: Codable {
    let format: String
    let schema: Int
    let engine: String
    let appVersion: String
    let createdAt: Date
    let directories: [String]
    let files: [BackupFile]
    let applicationLists: [BackupFile]?
}

private struct BackupEnvelope: Codable {
    let payload: Data
    let sha256: String
}

final class BackupLease {
    private let fd: Int32
    init(root: URL, exclusive: Bool) throws {
        fd = HaoGouOpenDataLock(root.path, exclusive ? 1 : 0)
        guard fd >= 0 else { throw BackupError.busy }
    }
    deinit { close(fd) }
}

enum BackupStorage {
    static let limit = 512 * 1024 * 1024
    static let fileLimit = 10000
    static let format = "dev.haogou.profile-backup"
    static let engine = "6.25.1.11973"

    static let applicationListNames = ["cnUseEnSymAppsSet.plist", "hideInlineUserSet.plist", "autoEngUserSet.plist"]

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func canonical(_ url: URL) throws {
        guard url.isFileURL, url.standardizedFileURL.path == url.path,
              url.resolvingSymlinksInPath().path == url.path else { throw BackupError.unsafePath }
    }

    static func directory(_ url: URL) throws {
        try canonical(url)
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid(), info.st_mode & 0o022 == 0 else { throw BackupError.unsafePath }
    }

    static func read(_ url: URL, limit: Int = limit) throws -> Data {
        try canonical(url)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw BackupError.io }
        defer { close(fd) }
        var before = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_nlink == 1, before.st_uid == getuid(), before.st_size >= 0,
              before.st_size <= limit else { throw BackupError.unsafePath }
        var data = Data(count: Int(before.st_size))
        try data.withUnsafeMutableBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = Darwin.read(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw BackupError.io }
                offset += count
            }
        }
        var after = stat(), pathInfo = stat()
        guard fstat(fd, &after) == 0, lstat(url.path, &pathInfo) == 0,
              before.st_ino == pathInfo.st_ino, before.st_dev == pathInfo.st_dev,
              before.st_size == after.st_size, before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else { throw BackupError.changed }
        return data
    }

    static func validPath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.count <= 16 && path.utf8.count < 2048 &&
            !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) &&
            parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 && !$0.contains(":") && !$0.contains("\\") }
    }

    static func validate(_ archive: BackupArchive) throws {
        guard archive.format == format, (1...2).contains(archive.schema), archive.engine == engine else { throw BackupError.incompatible }
        guard !archive.appVersion.isEmpty, archive.appVersion.count < 80,
              archive.createdAt.timeIntervalSince1970.isFinite,
              (archive.schema == 2) == (archive.applicationLists != nil),
              archive.files.count + archive.directories.count + (archive.applicationLists?.count ?? 0) <= fileLimit else { throw BackupError.invalid }
        var seenLists = Set<String>(), total = 0
        for list in archive.applicationLists ?? [] {
            guard applicationListNames.contains(list.path), seenLists.insert(list.path).inserted,
                  list.bytes.count <= limit - total, digest(list.bytes) == list.sha256 else { throw BackupError.invalid }
            total += list.bytes.count
        }
        var seen = Set<String>(), directories = Set<String>()
        for path in archive.directories {
            guard validPath(path), seen.insert(path.precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw BackupError.invalid }
            directories.insert(path)
        }
        for file in archive.files {
            guard validPath(file.path), seen.insert(file.path.precomposedStringWithCanonicalMapping.lowercased()).inserted,
                  file.bytes.count <= limit - total, digest(file.bytes) == file.sha256 else { throw BackupError.invalid }
            total += file.bytes.count
        }
        for path in archive.directories + archive.files.map(\.path) {
            let parent = (path as NSString).deletingLastPathComponent
            guard parent.isEmpty || directories.contains(parent) else { throw BackupError.invalid }
        }
    }

    private static func exists(_ url: URL) throws -> Bool {
        var info = stat()
        if lstat(url.path, &info) == 0 { return true }
        if errno == ENOENT { return false }
        throw BackupError.io
    }

    private static func readLists(in folder: URL, limit: Int) throws -> [BackupFile] {
        guard try exists(folder) else { return [] }
        try directory(folder)
        var remaining = limit
        return try applicationListNames.compactMap { name in
            let url = folder.appendingPathComponent(name)
            guard try exists(url) else { return nil }
            let bytes = try read(url, limit: remaining)
            remaining -= bytes.count
            return BackupFile(path: name, bytes: bytes, sha256: digest(bytes))
        }
    }

    static func snapshot(_ profile: URL, version: String) throws -> BackupArchive {
        let folder = profile.deletingLastPathComponent().appendingPathComponent("SogouPY")
        return try snapshot(profile, version: version, lists: readLists(in: folder, limit: limit))
    }

    private static func snapshot(_ profile: URL, version: String, lists: [BackupFile]) throws -> BackupArchive {
        try directory(profile)
        var directories: [String] = [], files: [BackupFile] = [], total = lists.reduce(0) { $0 + $1.bytes.count }
        func walk(_ folder: URL, prefix: String) throws {
            try directory(folder)
            for child in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path }) {
                let path = prefix + child.lastPathComponent
                guard validPath(path), files.count + directories.count + lists.count < fileLimit else { throw BackupError.unsafePath }
                var info = stat()
                guard lstat(child.path, &info) == 0 else { throw BackupError.io }
                if info.st_mode & S_IFMT == S_IFDIR {
                    directories.append(path)
                    try walk(child, prefix: path + "/")
                } else {
                    let bytes = try read(child, limit: limit - total)
                    total += bytes.count
                    files.append(BackupFile(path: path, bytes: bytes, sha256: digest(bytes)))
                }
            }
        }
        try walk(profile, prefix: "")
        let archive = BackupArchive(format: format, schema: 2, engine: engine, appVersion: version,
                                    createdAt: Date(), directories: directories, files: files, applicationLists: lists)
        try validate(archive)
        return archive
    }

    static func encode(_ archive: BackupArchive) throws -> Data {
        try validate(archive)
        let encoder = PropertyListEncoder(); encoder.outputFormat = .binary
        let payload = try encoder.encode(archive)
        let data = try encoder.encode(BackupEnvelope(payload: payload, sha256: digest(payload)))
        guard data.count <= limit else { throw BackupError.invalid }
        return data
    }

    static func decode(_ data: Data) throws -> BackupArchive {
        guard data.count <= limit else { throw BackupError.invalid }
        let decoder = PropertyListDecoder()
        do {
            let envelope = try decoder.decode(BackupEnvelope.self, from: data)
            guard digest(envelope.payload) == envelope.sha256 else { throw BackupError.invalid }
            let archive = try decoder.decode(BackupArchive.self, from: envelope.payload)
            try validate(archive)
            return archive
        } catch let error as BackupError { throw error }
        catch { throw BackupError.invalid }
    }

    static func writeNew(_ data: Data, to url: URL) throws {
        try directory(url.deletingLastPathComponent())
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw BackupError.io }
        var complete = false
        defer { close(fd); if !complete { unlink(url.path) } }
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw BackupError.io }
                offset += count
            }
        }
        guard fsync(fd) == 0 else { throw BackupError.io }
        complete = true
    }

    static func export(_ archive: BackupArchive, to destination: URL) throws {
        try canonical(destination)
        _ = try publish(archive, in: destination.deletingLastPathComponent()) {
            $0 == 1 ? destination.lastPathComponent : nil
        }
    }

    private static func publish(_ archive: BackupArchive, in folder: URL, filename: (Int) -> String?) throws -> URL {
        let data = try encode(archive)
        let temporary = folder.appendingPathComponent(".haogou-export-" + UUID().uuidString)
        try writeNew(data, to: temporary)
        var published = false
        defer { if !published { unlink(temporary.path) } }
        _ = try decode(read(temporary))
        for number in 1...fileLimit {
            guard let name = filename(number) else { break }
            let destination = folder.appendingPathComponent(name)
            if renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) == 0 {
                published = true
                return destination
            }
            guard errno == EEXIST else { throw BackupError.io }
        }
        throw BackupError.io
    }

    static func lastExportFolder(domain: String) -> URL? {
        guard let path = CFPreferencesCopyValue("LastExportFolder" as CFString, domain as CFString,
                                               kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String,
              path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func export(_ archive: BackupArchive, in folder: URL) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let stem = "好狗备份-" + formatter.string(from: archive.createdAt)
        return try publish(archive, in: folder) { number in
            stem + (number == 1 ? "" : "-\(number)") + ".haogoubackup"
        }
    }

    static func exportUserBackup(_ archive: BackupArchive, in folder: URL, domain: String) throws -> (url: URL, preferencesSaved: Bool) {
        let destination = try export(archive, in: folder)
        CFPreferencesSetValue("LastExportFolder" as CFString, folder.path as CFString, domain as CFString,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSetValue("LastBackupDate" as CFString, Date() as NSDate, domain as CFString,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return (destination, CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost))
    }

    static func syncDirectory(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw BackupError.io }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw BackupError.io }
    }

    static func sameContents(_ first: BackupArchive, _ second: BackupArchive) -> Bool {
        Set(first.directories) == Set(second.directories) &&
            first.applicationLists?.sorted(by: { $0.path < $1.path }) == second.applicationLists?.sorted(by: { $0.path < $1.path }) &&
            first.files.sorted(by: { $0.path < $1.path }) == second.files.sorted(by: { $0.path < $1.path })
    }

    static func restore(_ archive: BackupArchive, profile: URL, backups: URL, version: String,
                        checkpoint: (String) throws -> Void = { _ in }) throws -> URL {
        try validate(archive)
        try directory(profile)
        try directory(backups)
        let old = try snapshot(profile, version: version)
        let recovery = backups.appendingPathComponent("恢复前-" + UUID().uuidString + ".haogoubackup")
        try export(old, to: recovery)
        try syncDirectory(backups)
        try checkpoint("recoverySaved")
        let parent = profile.deletingLastPathComponent()
        let listFolder = parent.appendingPathComponent("SogouPY")
        guard let oldLists = old.applicationLists else { throw BackupError.invalid }
        let expectedLists = archive.applicationLists ?? oldLists
        let expected = BackupArchive(format: format, schema: 2, engine: engine, appVersion: version, createdAt: archive.createdAt,
                                     directories: archive.directories, files: archive.files, applicationLists: expectedLists)
        let transaction = parent.appendingPathComponent(".haogou-restore-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: transaction, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let stage = transaction.appendingPathComponent("profile")
        var keepTransaction = false
        defer { if !keepTransaction { try? FileManager.default.removeItem(at: transaction) } }
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var swapped = false, createdListFolder = false
        var undo: [() -> Bool] = []
        let changes = applicationListNames.filter { name in
            oldLists.first { $0.path == name } != expectedLists.first { $0.path == name }
        }
        do {
            for path in archive.directories.sorted(by: { $0.split(separator: "/").count < $1.split(separator: "/").count }) {
                try FileManager.default.createDirectory(at: stage.appendingPathComponent(path), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            }
            for file in archive.files { try writeNew(file.bytes, to: stage.appendingPathComponent(file.path)) }
            for file in expectedLists where changes.contains(file.path) {
                let destination = transaction.appendingPathComponent(file.path)
                try writeNew(file.bytes, to: destination)
                guard try read(destination, limit: file.bytes.count) == file.bytes else { throw BackupError.invalid }
            }
            guard sameContents(expected, try snapshot(stage, version: version, lists: expectedLists)) else { throw BackupError.invalid }
            for path in archive.directories.sorted(by: { $0.count > $1.count }) { try syncDirectory(stage.appendingPathComponent(path)) }
            try syncDirectory(stage)
            try checkpoint("prepared")
            guard sameContents(old, try snapshot(profile, version: version)) else { throw BackupError.changed }
            if !changes.isEmpty {
                if try !exists(listFolder) {
                    try FileManager.default.createDirectory(at: listFolder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                    createdListFolder = true
                }
                try directory(listFolder)
                for name in changes {
                    let live = listFolder.appendingPathComponent(name).path
                    let staged = transaction.appendingPathComponent(name).path
                    let wasPresent = oldLists.contains { $0.path == name }
                    let willBePresent = expectedLists.contains { $0.path == name }
                    if wasPresent && willBePresent {
                        guard HaoGouBackupSwap(staged, live) == 0 else { throw BackupError.io }
                        undo.append { HaoGouBackupSwap(staged, live) == 0 }
                    } else {
                        let (from, to) = wasPresent ? (live, staged) : (staged, live)
                        guard renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 else { throw BackupError.io }
                        undo.append { renamex_np(to, from, UInt32(RENAME_EXCL)) == 0 }
                    }
                    try checkpoint("list:" + name)
                }
                try syncDirectory(listFolder)
            }
            guard HaoGouBackupSwap(profile.path, stage.path) == 0 else { throw BackupError.io }
            swapped = true
            try syncDirectory(parent)
            try checkpoint("swapped")
            guard sameContents(expected, try snapshot(profile, version: version)) else { throw BackupError.invalid }
            try checkpoint("verified")
        } catch {
            var rolledBack = !swapped || HaoGouBackupSwap(profile.path, stage.path) == 0
            for revert in undo.reversed() {
                if !revert() { rolledBack = false }
            }
            if createdListFolder && rmdir(listFolder.path) != 0 { rolledBack = false }
            guard rolledBack else { keepTransaction = true; throw BackupError.rollback(transaction) }
            if !undo.isEmpty && !createdListFolder { try syncDirectory(listFolder) }
            try syncDirectory(parent)
            throw error
        }
        // 交换留下的原数据和名单一起进废纸篓；移动失败则保留事务目录。
        keepTransaction = true
        try? FileManager.default.trashItem(at: transaction, resultingItemURL: nil)
        return recovery
    }
}
