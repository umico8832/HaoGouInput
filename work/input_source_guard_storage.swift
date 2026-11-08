import Darwin
import Foundation

enum GuardFileStore {
    static func isCanonical(_ url: URL) -> Bool {
        url.isFileURL && url.standardizedFileURL.path == url.path && url.resolvingSymlinksInPath().path == url.path
    }

    static func read(_ url: URL, limit: Int) throws -> Data {
        guard isCanonical(url) else { throw GuardError.invalidProfile }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw GuardError.invalidProfile }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1,
              info.st_size >= 0, info.st_size <= limit else { throw GuardError.invalidProfile }
        var bytes = [UInt8](repeating: 0, count: limit + 1)
        let capacity = bytes.count
        var size = 0
        while size < capacity {
            let count = bytes.withUnsafeMutableBytes { buffer in
                Darwin.read(descriptor, buffer.baseAddress!.advanced(by: size), capacity - size)
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw GuardError.invalidProfile
            }
            if count == 0 { break }
            size += count
        }
        guard size <= limit else { throw GuardError.invalidProfile }
        return Data(bytes.prefix(size))
    }

    static func load(_ directory: URL) throws -> InputSourceGuardConfiguration {
        guard isCanonical(directory) else { throw GuardError.invalidProfile }
        let path = directory.appendingPathComponent("configuration.json")
        var info = stat()
        if lstat(path.path, &info) != 0 {
            guard errno == ENOENT else { throw GuardError.invalidProfile }
            return .disabled
        }
        return try InputSourceGuardConfiguration.decode(read(path, limit: 32_768))
    }

    static func save(_ value: InputSourceGuardConfiguration, directory: URL) throws {
        let value = try value.validated()
        guard isCanonical(directory) else { throw GuardError.invalidProfile }
        var info = stat()
        if lstat(directory.path, &info) != 0 {
            guard errno == ENOENT else { throw GuardError.invalidProfile }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { throw GuardError.invalidProfile }
        let path = directory.appendingPathComponent("configuration.json")
        if lstat(path.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1
            else { throw GuardError.invalidProfile }
        } else if errno != ENOENT { throw GuardError.invalidProfile }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        guard data.count <= 32_768 else { throw GuardError.invalidConfiguration }
        let temporary = directory.appendingPathComponent(".guard-" + UUID().uuidString)
        let descriptor = open(temporary.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw GuardError.invalidProfile }
        defer { close(descriptor); unlink(temporary.path) }
        var position = 0
        while position < data.count {
            let written = data.withUnsafeBytes { bytes in
                Darwin.write(descriptor, bytes.baseAddress!.advanced(by: position), data.count - position)
            }
            if written < 0 && errno == EINTR { continue }
            guard written > 0 else { throw GuardError.invalidProfile }
            position += written
        }
        guard fsync(descriptor) == 0, rename(temporary.path, path.path) == 0 else { throw GuardError.invalidProfile }
    }
}
