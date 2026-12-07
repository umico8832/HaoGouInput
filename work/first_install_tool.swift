import AppKit
import Carbon
import Foundation

let appRelative = "Library/Input Methods/SGOffInput.app"
let bundleID = "dev.sgoff.inputmethod.sogou"
let settingsID = "dev.sgoff.SGOffPreference"
let settingsRelative = "Contents/SGOffPreference.app"
let embeddedToolRelative = settingsRelative + "/Contents/Helpers/HaoGouUninstall.app/Contents/MacOS/HaoGouUninstall"
let receiptID = "dev.sgoff.pkg.first-install"
let fm = FileManager.default

struct InstallError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw InstallError(message) }
}

func exists(_ path: String) -> Bool {
    (try? fm.attributesOfItem(atPath: path)) != nil
}

func realParents(_ path: String) throws {
    var current = URL(fileURLWithPath: path).deletingLastPathComponent()
    while current.path != "/" {
        if exists(current.path) {
            let attributes = try fm.attributesOfItem(atPath: current.path)
            try require(attributes[.type] as? FileAttributeType == .typeDirectory,
                        "路径的父目录必须为真实目录。")
        }
        current.deleteLastPathComponent()
    }
}

func validateApp(_ app: String) throws {
    try realParents(app)
    let attributes = try fm.attributesOfItem(atPath: app)
    try require(attributes[.type] as? FileAttributeType == .typeDirectory, "程序必须为真实目录。")
    let infoPath = app + "/Contents/Info.plist"
    try realParents(infoPath)
    let infoAttributes = try fm.attributesOfItem(atPath: infoPath)
    try require(infoAttributes[.type] as? FileAttributeType == .typeRegular, "程序元数据必须为普通文件。")
    let info = NSDictionary(contentsOfFile: infoPath)
    try require(info?["CFBundleIdentifier"] as? String == bundleID, "程序身份不匹配，已停止。")
}

@discardableResult
func run(_ executable: String, _ arguments: [String]) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
}

func quote(_ text: String) -> String {
    "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

func trash(_ path: String, syntheticTrash: String? = nil) throws {
    try realParents(path)
    if let directory = syntheticTrash {
        try fm.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try fm.moveItem(atPath: path, toPath: directory + "/" + UUID().uuidString + "-" + URL(fileURLWithPath: path).lastPathComponent)
    } else {
        var result: NSURL?
        try fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &result)
    }
}

func property(_ source: TISInputSource, _ key: CFString) -> AnyObject? {
    guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
    return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue()
}

func sources() -> [TISInputSource] {
    let filter = [kTISPropertyBundleID as String: bundleID] as CFDictionary
    return TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource] ?? []
}

func detachInputSource() throws {
    guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
        throw InstallError("无法确认当前输入源。请从登录桌面运行卸载工具。")
    }
    if property(current, kTISPropertyBundleID) as? String == bundleID {
        guard let neutral = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() else {
            throw InstallError("请先添加并切换到 ABC 输入源。")
        }
        try require(TISSelectInputSource(neutral) == noErr, "切换到 ABC 失败。")
        guard let selected = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
            throw InstallError("无法确认当前输入源。")
        }
        try require(property(selected, kTISPropertyBundleID) as? String != bundleID, "好狗输入源仍被选中，请手动切换到 ABC。")
    }
    for source in sources() where property(source, kTISPropertyInputSourceIsEnabled) as? Bool == true {
        try require(TISDisableInputSource(source) == noErr, "停用好狗输入源失败。")
    }
    try require(!sources().contains { property($0, kTISPropertyInputSourceIsEnabled) as? Bool == true },
                "好狗输入源仍启用，请在系统设置中移除后重试。")
}

func detachAndStopApps(_ app: String, settingsPID: pid_t?, helperPID: pid_t) throws {
    let applications = NSWorkspace.shared.runningApplications.filter {
        guard let path = $0.bundleURL?.path else { return false }
        return (path == app || path.hasPrefix(app + "/")) && $0.processIdentifier != settingsPID &&
            $0.processIdentifier != helperPID && $0.processIdentifier != getpid()
    }
    try require(!applications.contains { $0.bundleIdentifier == settingsID },
                "请先关闭好狗设置窗口，再卸载。")
    try require(!applications.contains { $0.bundleIdentifier == "dev.haogou.backup" },
                "请先结束好狗的备份或恢复，再卸载。")
    try detachInputSource()
    for application in applications where !application.isTerminated {
        try require(application.terminate(), "好狗进程未能退出。")
    }
    let deadline = Date().addingTimeInterval(5)
    while applications.contains(where: { !$0.isTerminated }) && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    try require(applications.allSatisfy { $0.isTerminated }, "好狗进程仍在运行，请退出后重试。")
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/ps")
    process.arguments = ["-ww", "-axo", "pid=,comm="]
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    try require(process.terminationStatus == 0, "无法检查进程状态。")
    let rows = String(decoding: data, as: UTF8.self).split(separator: "\n")
    let allowedExecutables: [pid_t: String] = [helperPID: app + "/" + embeddedToolRelative,
                                             getpid(): app + "/" + embeddedToolRelative]
    try require(!rows.contains { row in
        let fields = row.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard fields.count == 2, let pid = pid_t(fields[0]), fields[1].hasPrefix(app + "/") else { return false }
        let executable = String(fields[1])
        if pid == settingsPID { return executable != app + "/" + settingsRelative + "/Contents/MacOS/SGOffPreference" }
        return executable != allowedExecutables[pid]
    },
                "仍有好狗进程运行，其他已登录用户也需要先退出好狗。")
}

func preflight(_ root: String) throws {
    let app = URL(fileURLWithPath: root).appendingPathComponent(appRelative).path
    try realParents(app)
    try require(!exists(app), "已有 SGOffInput.app。首次安装包拒绝覆盖，请使用项目更新流程。")
}

func registerUser(_ app: String) throws {
    try require(geteuid() != 0, "输入源登记需要登录用户会话。")
    try validateApp(app)
    try require(LSRegisterURL(URL(fileURLWithPath: app) as CFURL, true) == noErr,
                "Launch Services 登记失败。")
    try require(TISRegisterInputSource(URL(fileURLWithPath: app) as CFURL) == noErr,
                "输入源登记失败。")
    print("已请求登记好狗输入源。请在系统设置中添加并启用。")
}

func postinstall(_ root: String) throws {
    let app = URL(fileURLWithPath: root).appendingPathComponent(appRelative).path
    try validateApp(app)
    if root != "/" {
        print("隔离目标根目录载荷检查通过，跳过系统登记。")
        return
    }
    try require(geteuid() == 0, "安装后脚本需要由 Installer 执行。")
    do {
        let attributes = try fm.attributesOfItem(atPath: "/dev/console")
        let uid = (attributes[.ownerAccountID] as? NSNumber)?.uint32Value ?? 0
        if uid < 501 {
            print("当前没有桌面用户。登录后请在系统设置中添加好狗输入法。")
            return
        }
        guard let account = getpwuid(uid) else { throw InstallError("找不到当前登录账户。") }
        let name = String(cString: account.pointee.pw_name)
        // Installer 的脚本沙盒可能只有 root 可访问，用户会话使用独立的临时副本。
        let directory = "/private/tmp/haogou-registration-" + UUID().uuidString
        try fm.createDirectory(atPath: directory, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o755])
        defer {
            do { try trash(directory) }
            catch { fputs("登记工具临时目录保留于 \(directory)\n", stderr) }
        }
        let tool = directory + "/tool"
        try fm.copyItem(atPath: CommandLine.arguments[0], toPath: tool)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool)
        let status = try run("/bin/launchctl", ["asuser", String(uid), "/usr/bin/su", name,
                                              "-c", quote(tool) + " register-user"])
        if status != 0 {
            print("程序已安装，用户会话登记待确认。请重新登录后在系统设置中添加好狗输入法。")
        }
    } catch {
        print("程序已安装，用户会话登记待确认。请重新登录后在系统设置中添加好狗输入法。\n\(error)")
    }
}

struct UninstallRequest {
    var trashData = false
    var testRoot: String?
    var testAuthorization: String?
    var settingsPID: pid_t?

    init(_ arguments: [String]) throws {
        var remaining = arguments[...]
        while let argument = remaining.popFirst() {
            switch argument {
            case "--trash-data":
                trashData = true
            case "--test-root":
                guard let root = remaining.popFirst() else { throw InstallError("--test-root 缺少目录。") }
                let parts = root.split(separator: "/")
                try require(root.hasPrefix("/") && !parts.isEmpty && !parts.contains(where: { $0 == "." || $0 == ".." }),
                            "合成测试根目录必须为绝对路径。")
                let path = "/" + parts.joined(separator: "/")
                try realParents(path + "/item")
                try require(exists(path + "/.haogou-installer-test"), "缺少合成环境标记。")
                testRoot = path
            case "--test-authorization":
                guard let outcome = remaining.popFirst(), ["cancel", "fail"].contains(outcome) else {
                    throw InstallError("合成授权结果无效。")
                }
                testAuthorization = outcome
            case "--settings-pid":
                guard let value = remaining.popFirst(), let pid = pid_t(value), pid > 1 else {
                    throw InstallError("设置进程标识无效。")
                }
                settingsPID = pid
            default:
                throw InstallError("未知参数。使用 --help 查看用法。")
            }
        }
        try require(testAuthorization == nil || testRoot != nil, "合成授权只能在隔离测试目录使用。")
        try require(testRoot == nil || settingsPID == nil, "合成测试不能使用正式设置进程。")
    }
}

func validateSettingsClient(_ pid: pid_t) throws {
    let app = "/" + appRelative
    try require(Bundle.main.executableURL?.path == app + "/" + embeddedToolRelative,
                "卸载工具必须位于已安装的好狗设置程序内。")
    guard let client = NSRunningApplication(processIdentifier: pid) else {
        throw InstallError("好狗设置已经退出，请重新打开后再试。")
    }
    try require(client.bundleIdentifier == settingsID && client.bundleURL?.path == app + "/" + settingsRelative,
                "设置程序身份不匹配。")
}

func dataToTrash(home: String) throws -> [String] {
    let data = home + "/Library/Application Support/HaoGouInput"
    let alias = home + "/Library/Application Support/SGOff"
    let paths = [alias, data,
                 home + "/Library/Preferences/" + bundleID + ".plist",
                 home + "/Library/Preferences/" + settingsID + ".plist",
                 home + "/Library/Caches/" + bundleID,
                 home + "/Library/Caches/" + settingsID]
    for path in paths { try realParents(path) }
    if exists(data) {
        try require(try fm.attributesOfItem(atPath: data)[.type] as? FileAttributeType == .typeDirectory,
                    "好狗数据必须为真实目录。")
    }
    if exists(alias) {
        let target = try fm.destinationOfSymbolicLink(atPath: alias)
        let resolved = URL(fileURLWithPath: target, relativeTo: URL(fileURLWithPath: alias).deletingLastPathComponent()).standardizedFileURL.path
        let expected = URL(fileURLWithPath: data).standardizedFileURL.path
        try require(resolved == expected, "SGOff 链接不指向好狗数据，已停止。")
    }
    return paths
}

func prepareUninstall(helperPID: pid_t, settingsPID: pid_t?) throws {
    try require(geteuid() != 0 && helperPID != getpid(), "卸载准备必须在当前登录用户会话中执行。")
    if let settingsPID { try validateSettingsClient(settingsPID) }
    let app = "/" + appRelative
    if exists(app) { try validateApp(app) }
    try detachAndStopApps(app, settingsPID: settingsPID, helperPID: helperPID)
    if exists(app) {
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        try require(try run(lsregister, ["-u", app]) == 0, "取消 Launch Services 登记失败。")
        let directory = NSHomeDirectory() + "/.Trash"
        try realParents(directory + "/item")
        try fm.createDirectory(atPath: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
    }
}

func authorizeRemoval(app: String, home: String, settingsPID: pid_t?) throws -> Bool {
    let directory = home + "/.Trash"
    let destination = "./SGOffInput-" + UUID().uuidString + ".app"
    let uid = String(getuid())
    let worker = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
    let preparation = ["/bin/launchctl", "asuser", uid, "/usr/bin/sudo", "-n", "-u", "#" + uid, "--",
                       worker, "prepare-uninstall", String(getpid()), String(settingsPID ?? 0)]
        .map(quote).joined(separator: " ")
    // 同一次管理员授权覆盖准备和程序移除。准备阶段先回到登录用户的权限和图形会话。
    let command = """
    set -eu
    \(preparation)
    if [ -e \(quote(app)) ] || [ -L \(quote(app)) ]; then
        test ! -L '/Library/Input Methods'
        test ! -L \(quote(app))
        test ! -L \(quote(app + "/Contents"))
        test ! -L \(quote(app + "/Contents/Info.plist"))
        test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' \(quote(app + "/Contents/Info.plist")))" = \(quote(bundleID))
        cd -P \(quote(directory))
        test "$(/bin/pwd -P)" = \(quote(directory))
        test "$(/usr/bin/stat -f %u .)" = \(quote(uid))
        test ! -e \(quote(destination))
        test ! -L \(quote(destination))
        /bin/mv -nh \(quote(app)) \(quote(destination))
        test ! -e \(quote(app))
        test -d \(quote(destination))
    fi
    if /usr/sbin/pkgutil --pkg-info \(quote(receiptID)) >/dev/null 2>&1; then
        /usr/sbin/pkgutil --forget \(quote(receiptID)) >/dev/null
    fi
    """
    let script = """
    on run argv
        try
            do shell script (item 1 of argv) with administrator privileges
            return "authorized"
        on error messageText number errorNumber
            if errorNumber is -128 then return "cancelled"
            error messageText number errorNumber
        end try
    end run
    """
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    process.arguments = ["-e", script, command]
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    process.waitUntilExit()
    if process.terminationStatus == 0 && output == "cancelled" { return false }
    try require(process.terminationStatus == 0 && output == "authorized",
                "程序移除或收据清理未完成。个人数据清理未执行。\n" + output)
    try require(!exists(app), "程序移入废纸篓未完成。")
    return true
}

func uninstall(_ request: UninstallRequest) throws -> SettingsUninstallResult {
    let app = (request.testRoot ?? "") + "/" + appRelative
    let home = request.testRoot.map { $0 + "/home" } ?? NSHomeDirectory()
    let trashDirectory = home + "/.Trash"
    let hadApp = exists(app)
    if hadApp { try validateApp(app) }
    if request.trashData { _ = try dataToTrash(home: home) }
    try realParents(trashDirectory + "/item")

    let authorized: Bool
    if request.testRoot != nil {
        try require(request.testAuthorization != "fail", "合成管理员授权失败。")
        authorized = request.testAuthorization != "cancel"
    } else {
        try require(geteuid() != 0, "请以当前登录用户运行，由卸载工具请求管理员授权。")
        if let pid = request.settingsPID {
            try require(hadApp, "已找不到好狗输入法安装。")
            try validateSettingsClient(pid)
        }
        authorized = try authorizeRemoval(app: app, home: home, settingsPID: request.settingsPID)
    }
    guard authorized else { return .cancelled }
    if request.testRoot != nil && hadApp { try trash(app, syntheticTrash: trashDirectory) }
    if request.trashData {
        for path in try dataToTrash(home: home) where exists(path) {
            try trash(path, syntheticTrash: request.testRoot == nil ? nil : trashDirectory)
        }
    }
    print(hadApp ? "程序已移入废纸篓。" : "目标程序已不存在。")
    print(request.trashData ? "当前账户的好狗数据已移入废纸篓。" : "个人数据已保留。")
    print("其他账户如曾启用好狗，请分别在系统设置的输入源列表中移除。")
    return .success
}

func settingsUninstall(_ arguments: [String]) throws {
    guard let reply = arguments.first else { throw InstallError("缺少卸载结果路径。") }
    let result: SettingsUninstallResult
    do {
        let request = try UninstallRequest(Array(arguments.dropFirst()))
        try require(request.settingsPID != nil || request.testRoot != nil, "缺少设置进程。")
        result = try uninstall(request)
    } catch {
        result = .failure(String(describing: error))
    }
    try JSONEncoder().encode(result).write(to: URL(fileURLWithPath: reply), options: .atomic)
}

@main enum FirstInstallTool {
    static func main() {
        do {
            let arguments = Array(CommandLine.arguments.dropFirst())
            guard let action = arguments.first else { throw InstallError("缺少操作。") }
            switch action {
            case "preflight":
                try require(arguments.count == 2, "缺少安装目标。")
                try preflight(arguments[1])
            case "postinstall":
                try require(arguments.count == 2, "缺少安装目标。")
                try postinstall(arguments[1])
            case "register-user":
                try registerUser("/" + appRelative)
            case "uninstall":
                if arguments.contains("--help") {
                    print("用法 ./卸载好狗输入法.command [--trash-data]\n默认保留个人数据。--trash-data 将当前账户的好狗数据移入废纸篓。\n请以当前登录用户运行，程序移除时会请求管理员授权。")
                    return
                }
                let request = try UninstallRequest(Array(arguments.dropFirst()))
                try require(request.settingsPID == nil, "请先关闭好狗设置窗口，再运行卸载脚本。")
                if case .cancelled = try uninstall(request) {
                    print("已取消卸载。")
                    exit(2)
                }
            case "settings-uninstall":
                try settingsUninstall(Array(arguments.dropFirst()))
            case "prepare-uninstall":
                guard arguments.count == 3, let helperPID = pid_t(arguments[1]), helperPID > 1,
                      let rawPID = pid_t(arguments[2]), rawPID == 0 || rawPID > 1 else {
                    throw InstallError("卸载准备参数无效。")
                }
                try prepareUninstall(helperPID: helperPID, settingsPID: rawPID == 0 ? nil : rawPID)
            case "trash-temporary":
                try require(arguments.count == 2 && URL(fileURLWithPath: arguments[1]).lastPathComponent.hasPrefix("haogou-uninstall."), "临时目录身份不匹配。")
                try trash(arguments[1])
            default:
                throw InstallError("未知操作。")
            }
        } catch {
            fputs("\(error)\n", stderr)
            exit(1)
        }
    }
}
