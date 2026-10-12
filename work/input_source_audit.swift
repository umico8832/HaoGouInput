import Carbon
import Foundation

func value(_ source: TISInputSource, _ key: CFString) -> Any? {
    guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
    return Unmanaged<CFTypeRef>.fromOpaque(pointer).takeUnretainedValue()
}

let identifiers = ["com.sogou.inputmethod.sogou", "dev.sgoff.inputmethod.sogou", "dev.haogou.inputmethod"]
let fields: [(String, CFString)] = [
    ("id", kTISPropertyInputSourceID),
    ("bundle", kTISPropertyBundleID),
    ("type", kTISPropertyInputSourceType),
    ("enabled", kTISPropertyInputSourceIsEnabled),
    ("selectable", kTISPropertyInputSourceIsSelectCapable),
    ("enable_capable", kTISPropertyInputSourceIsEnableCapable),
    ("selected", kTISPropertyInputSourceIsSelected),
    ("mode", kTISPropertyInputModeID)
]
var output = [[String: Any]]()
for identifier in identifiers {
    let filter = [kTISPropertyBundleID as String: identifier] as CFDictionary
    let sources = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource] ?? []
    for source in sources {
        var record = [String: Any]()
        for (name, key) in fields { if let v = value(source, key) { record[name] = v } }
        output.append(record)
    }
}
if let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(), let id = value(current, kTISPropertyInputSourceID) {
    output.append(["current": id])
}
let data = try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
FileHandle.standardOutput.write(data)
