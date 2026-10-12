import Carbon
import CoreServices
import Foundation

let app = URL(fileURLWithPath: CommandLine.arguments[1])
let backup = URL(fileURLWithPath: CommandLine.arguments[2])
let infoData = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
let info = try PropertyListSerialization.propertyList(from: infoData, format: nil) as! [String: Any]
guard let identifier = info["CFBundleIdentifier"] as? String, identifier == "dev.haogou.inputmethod",
      let modes = info["ComponentInputModeDict"] as? [String: Any],
      let list = modes["tsInputModeListKey"] as? [String: Any],
      list.count == 1, let mode = list.keys.first else { exit(64) }

let domain = "com.apple.inputsources" as CFString
let key = "AppleEnabledThirdPartyInputSources" as CFString
let saved = CFPreferencesCopyValue(key, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
let previous = saved as? [[String: Any]] ?? []
if !FileManager.default.fileExists(atPath: backup.path) {
    let data = try PropertyListSerialization.data(fromPropertyList: ["existed": saved != nil, "sources": previous], format: .binary, options: 0)
    try data.write(to: backup, options: .atomic)
}
var next = previous
for entry in [["Bundle ID": identifier, "InputSourceKind": "Keyboard Input Method"],
              ["Bundle ID": identifier, "InputSourceKind": "Input Mode", "Input Mode": mode]] {
    if !next.contains(where: { NSDictionary(dictionary: $0).isEqual(to: entry) }) { next.append(entry) }
}
CFPreferencesSetValue(key, next as CFArray, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
let preferencesSynchronized = CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
let launchServices = LSRegisterURL(app as CFURL, true)
let registration = TISRegisterInputSource(app as CFURL)
let filter = [kTISPropertyBundleID as String: identifier] as CFDictionary
let sources = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource] ?? []
func property(_ source: TISInputSource, _ key: CFString) -> Any? {
    guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
    return Unmanaged<CFTypeRef>.fromOpaque(pointer).takeUnretainedValue()
}
for source in sources { TISEnableInputSource(source) }
RunLoop.current.run(until: Date().addingTimeInterval(0.5))
let records = sources.map { source in
    ["id": property(source, kTISPropertyInputSourceID) ?? "",
     "enabled": property(source, kTISPropertyInputSourceIsEnabled) ?? false,
     "selectable": property(source, kTISPropertyInputSourceIsSelectCapable) ?? false] as [String: Any]
}
let output: [String: Any] = ["launch_services": launchServices, "registration": registration, "preferences_synchronized": preferencesSynchronized, "sources": records, "activation_required": sources.isEmpty]
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys]))
