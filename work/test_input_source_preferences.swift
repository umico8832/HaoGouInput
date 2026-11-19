import Foundation

let arguments = CommandLine.arguments
#if HAOGOU_PREFERENCE_TEST
guard arguments.count == 6, arguments[5].hasPrefix("dev.haogou.preference-tests.") else { exit(64) }
let domain = arguments[5] as CFString
#else
guard arguments.count == 5 else { exit(64) }
let domain = "com.apple.inputsources" as CFString
#endif
let action = arguments[1], bundle = arguments[2], source = arguments[3]
guard bundle.range(of: "^dev\\.ht[0-9]{3}t\\.inputmethod\\.test$", options: .regularExpression) != nil,
      source == bundle + ".pinyin", ["prepare", "restore"].contains(action) else { exit(64) }
let marker = URL(fileURLWithPath: arguments[4])
let key = "AppleEnabledThirdPartyInputSources" as CFString

func read() throws -> [[String: Any]] {
    guard let value = CFPreferencesCopyValue(key, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else { return [] }
    guard let rows = value as? [[String: Any]] else { throw CocoaError(.coderReadCorrupt) }
    return rows
}
func equal(_ left: [String: Any], _ right: [String: Any]) -> Bool {
    NSDictionary(dictionary: left).isEqual(to: right)
}
func owned(_ row: [String: Any]) -> Bool { row["Bundle ID"] as? String == bundle }

do {
    let before = try read()
    let existed = CFPreferencesCopyValue(key, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) != nil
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
    CFPreferencesSetValue(key, removeKey ? nil : next as CFArray, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else { exit(74) }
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
