import Carbon
import Foundation

let appRelative = "Library/Input Methods/SGOffInput.app"
let bundleID = "dev.sgoff.inputmethod.sogou"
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

func trash(_ path: String) throws {
    try realParents(path)
    var result: NSURL?
    try fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &result)
}

func preflight(_ root: String) throws {
    let app = URL(fileURLWithPath: root).appendingPathComponent(appRelative).path
    try realParents(app)
    try require(!exists(app), "已装有好狗输入法。请先在系统设置里移除它，用活动监视器退出好狗的进程，再把 /Library/Input Methods/SGOffInput.app 移到废纸篓，然后重新安装。")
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
            default:
                throw InstallError("未知操作。")
            }
        } catch {
            fputs("\(error)\n", stderr)
            exit(1)
        }
    }
}
