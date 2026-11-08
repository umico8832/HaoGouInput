import AppKit
import Carbon
import Foundation

func value(_ source: TISInputSource, _ key: CFString) -> AnyObject? {
    guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
    return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue()
}

func currentID() -> String {
    guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return "" }
    return value(source, kTISPropertyInputSourceID) as? String ?? ""
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let action = arguments.first else { exit(2) }
switch action {
case "query":
    let all = TISCreateInputSourceList(nil, true)?.takeRetainedValue() as? [TISInputSource] ?? []
    let rows = all.compactMap { source -> [String: Any]? in
        let bundle = value(source, kTISPropertyBundleID) as? String ?? ""
        guard ["dev.sgoff.inputmethod.sogou", "dev.haogou.inputmethod"].contains(bundle) else { return nil }
        return ["bundle": bundle, "id": value(source, kTISPropertyInputSourceID) as? String ?? "",
                "enabled": value(source, kTISPropertyInputSourceIsEnabled) as? Bool ?? false]
    }
    print(String(data: try JSONSerialization.data(withJSONObject: ["current": currentID(), "sources": rows]), encoding: .utf8)!)
case "neutral":
    guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
          TISSelectInputSource(source) == noErr else { exit(3) }
    print(currentID())
case "select":
    guard arguments.count == 2 else { exit(2) }
    let filter = [kTISPropertyInputSourceID as String: arguments[1]] as CFDictionary
    guard let sources = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
          let source = sources.first, TISSelectInputSource(source) == noErr else { exit(4) }
    print(currentID())
case "quit":
    let installed = "/Library/Input Methods/SGOffInput.app"
    let apps = NSWorkspace.shared.runningApplications.filter {
        guard let path = $0.bundleURL?.path else { return false }
        return path == installed || path.hasPrefix(installed + "/")
    }
    if apps.contains(where: { $0.bundleIdentifier == "dev.sgoff.SGOffPreference" }) {
        fputs("请先关闭好狗设置窗口，再更新程序。\n", stderr)
        exit(5)
    }
    for app in apps where !app.isTerminated {
        guard app.terminate() else { exit(6) }
    }
default:
    exit(2)
}
