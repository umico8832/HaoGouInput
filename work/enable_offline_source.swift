import Carbon
import Foundation

let identifier = "dev.sgoff.inputmethod.sogou"
let filter = [kTISPropertyBundleID as String: identifier] as CFDictionary
func sources() -> [TISInputSource] {
    TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource] ?? []
}
func sourceID(_ source: TISInputSource) -> String {
    guard let p = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return "" }
    return Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
}
let path = "/Library/Input Methods/SGOffInput.app"
print("register", TISRegisterInputSource(URL(fileURLWithPath: path) as CFURL))
for id in [identifier, identifier + ".pinyin"] {
    guard let source = sources().first(where: { sourceID($0) == id }) else { print("missing", id); continue }
    print("enable", id, TISEnableInputSource(source))
    RunLoop.current.run(until: Date().addingTimeInterval(0.5))
}
