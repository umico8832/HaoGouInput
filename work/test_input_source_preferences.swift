import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 5 else { exit(64) }
let action = arguments[1], bundle = arguments[2], source = arguments[3]
guard bundle.range(of: "^dev\\.ht[0-9]{3}t\\.inputmethod\\.test$", options: .regularExpression) != nil,
      source == bundle + ".pinyin", ["prepare", "restore"].contains(action) else { exit(64) }
let marker = URL(fileURLWithPath: arguments[4])
let key = "AppleEnabledThirdPartyInputSources"

#if HAOGOU_PREFERENCE_TEST
let preferences = marker.deletingLastPathComponent().appendingPathComponent("registration-preferences.plist")
let domain = preferences.path

func preferenceValue() throws -> Any? {
    guard FileManager.default.fileExists(atPath: preferences.path) else { return nil }
    let data = try Data(contentsOf: preferences)
    guard let properties = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
        throw CocoaError(.coderReadCorrupt)
    }
    return properties[key]
}

func savePreference(_ rows: [[String: Any]]?) throws {
    let properties = rows.map { [key: $0] } ?? [:]
    let data = try PropertyListSerialization.data(fromPropertyList: properties, format: .binary, options: 0)
    try data.write(to: preferences, options: .atomic)
}
#else
let domain = "com.apple.inputsources" as CFString

func preferenceValue() throws -> Any? {
    CFPreferencesCopyValue(key as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
}

func savePreference(_ rows: [[String: Any]]?) throws {
    CFPreferencesSetValue(key as CFString, rows.map { $0 as CFArray }, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else { exit(74) }
}
#endif

func read() throws -> [[String: Any]] {
    guard let value = try preferenceValue() else { return [] }
    guard let rows = value as? [[String: Any]] else { throw CocoaError(.coderReadCorrupt) }
    return rows
}
func equal(_ left: [String: Any], _ right: [String: Any]) -> Bool {
    NSDictionary(dictionary: left).isEqual(to: right)
}
func owned(_ row: [String: Any]) -> Bool { row["Bundle ID"] as? String == bundle }

do {
    let before = try read()
    let existed = try preferenceValue() != nil
    var next = before
    var transaction: [String: Any]
    if FileManager.default.fileExists(atPath: marker.path) {
        transaction = try JSONSerialization.jsonObject(with: Data(contentsOf: marker)) as? [String: Any] ?? [:]
        guard transaction["bundle_id"] as? String == bundle,
              let saved = transaction["entries_before"] as? [[String: Any]], saved.allSatisfy(owned),
              let added = transaction["added"] as? [[String: Any]], added.allSatisfy(owned) else { exit(78) }
    } else {
        guard action == "prepare" else { exit(78) }
        transaction = ["bundle_id": bundle, "key_existed": existed,
                       "entries_before": before.filter(owned), "added": [[String: Any]]()]
    }
    if action == "prepare" {
        let required = [["Bundle ID": bundle, "InputSourceKind": "Keyboard Input Method"],
                        ["Bundle ID": bundle, "InputSourceKind": "Input Mode", "Input Mode": source]]
        var added = transaction["added"] as! [[String: Any]]
        for row in required where !next.contains(where: { equal($0, row) }) {
            next.append(row)
            if !added.contains(where: { equal($0, row) }) { added.append(row) }
        }
        transaction["added"] = added
        try JSONSerialization.data(withJSONObject: transaction, options: [.sortedKeys]).write(to: marker, options: .atomic)
    } else {
        let added = transaction["added"] as! [[String: Any]]
        next.removeAll { row in added.contains { equal(row, $0) } }
        for row in transaction["entries_before"] as! [[String: Any]] where !next.contains(where: { equal($0, row) }) {
            next.append(row)
        }
    }
    // 写入前再次核对，避免覆盖用户同时添加或移除的其他输入源。
    guard NSArray(array: try read()).isEqual(to: before) else { exit(75) }
    let removeKey = action == "restore" && next.isEmpty && transaction["key_existed"] as? Bool == false
    try savePreference(removeKey ? nil : next)
    let after = try read()
    let unchanged = NSArray(array: before.filter { !owned($0) }).isEqual(to: after.filter { !owned($0) })
    guard unchanged, NSArray(array: next).isEqual(to: after) else { exit(75) }
    if action == "restore" { try FileManager.default.removeItem(at: marker) }
    let result: [String: Any] = ["domain": domain, "key": key, "action": action,
                                "entries_before": before.filter(owned), "entries_after": after.filter(owned),
                                "other_input_sources_unchanged": unchanged, "synchronized": true]
    print(String(data: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), encoding: .utf8)!)
} catch {
    fputs("HT third-party registration failed: \(error)\n", stderr)
    exit(74)
}
