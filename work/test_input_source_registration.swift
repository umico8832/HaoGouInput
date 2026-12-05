import Carbon
import Foundation

guard CommandLine.arguments.count == 4 else { exit(64) }
let path = URL(fileURLWithPath: CommandLine.arguments[1])
let id = CommandLine.arguments[2]
let action = CommandLine.arguments[3]
guard id.range(of: #"^dev\.ht[0-9]{3}t\.inputmethod\.test\.pinyin$"#, options: .regularExpression) != nil,
      ["register", "rediscover"].contains(action) else { exit(64) }
let namespace = id.split(separator: ".")[1].dropLast().uppercased()
let expected = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Input Methods/HaoGouTest" + namespace + ".app")
guard path.path == expected.path, path.resolvingSymlinksInPath().path == expected.path,
      Bundle(url: path)?.bundleIdentifier == String(id.dropLast(".pinyin".count)) else { exit(64) }
let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary

func hasMode() -> Bool {
    guard let sources = TISCreateInputSourceList(filter, true)?.takeRetainedValue() else { return false }
    return CFArrayGetCount(sources) > 0
}

var status: OSStatus?
if action == "register" || !hasMode() {
    status = TISRegisterInputSource(path as CFURL)
}
let deadline = ProcessInfo.processInfo.systemUptime + (action == "register" ? 1 : 4)
var available = hasMode()
while !available && ProcessInfo.processInfo.systemUptime < deadline {
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
    available = hasMode()
}

let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
let raw = current.flatMap { TISGetInputSourceProperty($0, kTISPropertyInputSourceID) }
let original = raw.map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? ""
let result: [String: Any] = ["action": action, "registration_status": status.map { $0 as Any } ?? NSNull(),
                             "available": available, "current_source": original]
print(String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self))
