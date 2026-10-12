import Foundation

let domain = "com.apple.inputsources" as CFString
let key = "AppleEnabledThirdPartyInputSources" as CFString
let app = URL(fileURLWithPath: "/Library/Input Methods/SGOffInput.app")
let infoData = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
guard let info = try PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any],
      let identifier = info["CFBundleIdentifier"] as? String,
      identifier == "dev.sgoff.inputmethod.sogou",
      let modes = info["ComponentInputModeDict"] as? [String: Any],
      let modeList = modes["tsInputModeListKey"] as? [String: Any],
      let mode = modeList.keys.first, modeList.count == 1 else { exit(64) }
let saved = CFPreferencesCopyValue(key, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
let previous = saved as? [[String: Any]] ?? []
let backup = URL(fileURLWithPath: CommandLine.arguments[1])
if !FileManager.default.fileExists(atPath: backup.path) {
    let data = try PropertyListSerialization.data(fromPropertyList: ["existed": saved != nil, "sources": previous], format: .binary, options: 0)
    try data.write(to: backup, options: .atomic)
}
var next = previous
for entry in [
    ["Bundle ID": identifier, "InputSourceKind": "Keyboard Input Method"],
    ["Bundle ID": identifier, "InputSourceKind": "Input Mode", "Input Mode": mode]
] {
    if !next.contains(where: { NSDictionary(dictionary: $0).isEqual(to: entry) }) { next.append(entry) }
}
CFPreferencesSetValue(key, next as CFArray, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else { exit(74) }
print("existing entries preserved:", previous.count, "added:", next.count - previous.count)
