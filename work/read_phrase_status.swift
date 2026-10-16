import AppKit
import Foundation

guard CommandLine.arguments.count == 3 else { exit(2) }
let source = CommandLine.arguments[1]
let target = CommandLine.arguments[2]
let known = ["dev.sgoff.inputmethod.sogou.pinyin": "dev.sgoff.SGOffPreference",
             "dev.haogou.inputmethod.pinyin": "dev.haogou.preferences"]
let testPrefix = source.replacingOccurrences(of: ".inputmethod.pinyin", with: "")
let isolated = source.range(of: #"^dev\.ht[0-9]{3}t\.inputmethod\.pinyin$"#, options: .regularExpression) != nil
guard known[source] == target || (isolated && target == testPrefix + ".preferences") else { exit(2) }
let request = UUID().uuidString
var response: [String: Any]?
let center = DistributedNotificationCenter.default()
let observer = center.addObserver(forName: Notification.Name(source + ".customPhraseStatus"), object: target, queue: .main) { note in
    guard note.userInfo?["request"] as? String == request else { return }
    var result: [String: Any] = [:]
    for key in ["engine_ready", "engine_init_calls", "resources_available", "save_attempted", "save_stage", "system_error"] {
        if let number = note.userInfo?[key] as? NSNumber { result[key] = number }
    }
    if let version = note.userInfo?["version"] as? String,
       version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil { result["version"] = version }
    if let codes = note.userInfo?["engine_codes"] as? [NSNumber], codes.count == 3 { result["engine_codes"] = codes }
    response = result
}
center.postNotificationName(Notification.Name(source + ".requestCustomPhraseStatus"), object: nil,
                            userInfo: ["target": target, "request": request], deliverImmediately: true)
let deadline = Date().addingTimeInterval(3)
while response == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
center.removeObserver(observer)
guard let response else { print("{\"available\":false}"); exit(3) }
print(String(data: try JSONSerialization.data(withJSONObject: response, options: .sortedKeys), encoding: .utf8)!)
