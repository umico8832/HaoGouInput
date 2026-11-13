import AppKit
import Carbon
import Foundation

let appRelative = "Library/Input Methods/SGOffInput.app"
let bundleID = "dev.sgoff.inputmethod.sogou"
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
    if let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
       property(current, kTISPropertyBundleID) as? String == bundleID {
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

func stopApps(_ app: String) throws {
    let applications = NSWorkspace.shared.runningApplications.filter {
        guard let path = $0.bundleURL?.path else { return false }
        return path == app || path.hasPrefix(app + "/")
    }
    try require(!applications.contains { $0.bundleIdentifier == "dev.sgoff.SGOffPreference" },
                "请先关闭好狗设置窗口，再卸载。")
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
    process.arguments = ["-axo", "comm="]
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    try require(process.terminationStatus == 0, "无法检查进程状态。")
    let rows = String(decoding: data, as: UTF8.self).split(separator: "\n")
    try require(!rows.contains { $0.hasPrefix(app + "/") },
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

func removeApp(_ app: String, home: String) throws {
    let directory = home + "/.Trash"
    try realParents(directory + "/item")
    try fm.createDirectory(atPath: directory, withIntermediateDirectories: true,
                           attributes: [.posixPermissions: 0o700])
    let destination = directory + "/SGOffInput-" + UUID().uuidString + ".app"
    // 管理员授权只用于移动固定安装路径和清除安装收据，个人数据始终由当前用户处理。
    let command = "set -eu\n" +
        "test ! -L " + quote(app) + "\n" +
        "test \"$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' " + quote(app + "/Contents/Info.plist") + ")\" = " + quote(bundleID) + "\n" +
        "/bin/mv -n " + quote(app) + " " + quote(destination) + "\n" +
        "test ! -e " + quote(app) + "\n" +
        "if /usr/sbin/pkgutil --pkg-info " + quote(receiptID) + " >/dev/null 2>&1; then /usr/sbin/pkgutil --forget " + quote(receiptID) + " >/dev/null; fi"
    let escaped = command.replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
        .replacingOccurrences(of: "\n", with: "\\n")
    try require(try run("/usr/bin/osascript", ["-e", "do shell script \"" + escaped + "\" with administrator privileges"]) == 0,
                "程序移除或收据清理未完成。个人数据清理未执行。")
    try require(!exists(app) && exists(destination), "程序移入废纸篓未完成。")
}

func uninstall(_ arguments: [String]) throws {
    var purge = false
    var root = "/"
    var index = 0
    while index < arguments.count {
        switch arguments[index] {
        case "--trash-data": purge = true
        case "--test-root":
            index += 1
            try require(index < arguments.count, "--test-root 缺少目录。")
            root = arguments[index]
            try require(root.hasPrefix("/") && root != "/" && !root.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
                        "合成测试根目录必须为绝对路径。")
            try realParents(root + "/item")
            try require(exists(root + "/.haogou-installer-test"), "缺少合成环境标记。")
        case "--help":
            print("用法 ./卸载好狗输入法.command [--trash-data]\n默认保留个人数据。--trash-data 将当前账户的好狗数据移入废纸篓。\n请以当前登录用户运行，程序移除时会请求管理员授权。")
            return
        default: throw InstallError("未知参数。使用 --help 查看用法。")
        }
        index += 1
    }
    let synthetic = root != "/"
    try require(synthetic || geteuid() != 0, "请以当前登录用户运行脚本，由脚本请求管理员授权。")
    let app = URL(fileURLWithPath: root).appendingPathComponent(appRelative).path
    let home = synthetic ? root + "/home" : NSHomeDirectory()
    let dataPaths = ["Library/Application Support/HaoGouInput", "Library/Application Support/SGOff",
                     "Library/Preferences/dev.sgoff.inputmethod.sogou.plist",
                     "Library/Preferences/dev.sgoff.SGOffPreference.plist",
                     "Library/Caches/dev.sgoff.inputmethod.sogou",
                     "Library/Caches/dev.sgoff.SGOffPreference"]
    let hadApp = exists(app)
    if hadApp { try validateApp(app) }
    if purge {
        for relative in dataPaths { try realParents(home + "/" + relative) }
        let alias = home + "/Library/Application Support/SGOff"
        if exists(alias) {
            let target = try fm.destinationOfSymbolicLink(atPath: alias)
            let resolved = URL(fileURLWithPath: target, relativeTo: URL(fileURLWithPath: alias).deletingLastPathComponent()).standardizedFileURL.path
            let expected = URL(fileURLWithPath: home + "/Library/Application Support/HaoGouInput").standardizedFileURL.path
            try require(resolved == expected, "SGOff 链接不指向好狗数据，已停止。")
        }
    }
    if synthetic {
        print("合成环境跳过系统输入源与进程操作。")
        if exists(app) { try trash(app, syntheticTrash: home + "/.Trash") }
    } else {
        try detachInputSource()
        try stopApps(app)
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        if exists(app) {
            try require(try run(lsregister, ["-u", app]) == 0, "取消 Launch Services 登记失败。")
            try validateApp(app)
            try removeApp(app, home: home)
        }
    }
    if purge {
        // 先移走兼容链接，防止程序数据目录移动后留下悬空链接。
        for relative in [dataPaths[1], dataPaths[0]] + Array(dataPaths.dropFirst(2)) {
            let path = home + "/" + relative
            if exists(path) { try trash(path, syntheticTrash: synthetic ? home + "/.Trash" : nil) }
        }
    }
    print(hadApp ? "程序已移入废纸篓。" : "目标程序已不存在。")
    print(purge ? "当前账户的好狗数据已移入废纸篓。" : "个人数据已保留。")
    print("其他账户如曾启用好狗，请分别在系统设置的输入源列表中移除。")
}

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
    case "register-user": try registerUser("/" + appRelative)
    case "uninstall": try uninstall(Array(arguments.dropFirst()))
    case "trash-temporary":
        try require(arguments.count == 2 && URL(fileURLWithPath: arguments[1]).lastPathComponent.hasPrefix("haogou-uninstall."), "临时目录身份不匹配。")
        try trash(arguments[1])
    default: throw InstallError("未知操作。")
    }
} catch {
    fputs("\(error)\n", stderr)
    exit(1)
}
