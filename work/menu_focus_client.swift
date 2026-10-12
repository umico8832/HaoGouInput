import AppKit
import Carbon
import Darwin
import Foundation

guard CommandLine.arguments.count == 2 else {exit(2)}
let sourceID = CommandLine.arguments[1]
let filter = [kTISPropertyInputSourceID as String: sourceID] as CFDictionary
guard let sources = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource], let source = sources.first else {exit(3)}
let application = NSApplication.shared
application.setActivationPolicy(.regular)
let window = NSWindow(contentRect: NSRect(x: 240, y: 260, width: 400, height: 120), styleMask: [.titled, .closable], backing: .buffered, defer: false)
window.title = "好狗菜单入口验收"
window.isReleasedWhenClosed = false
let editor = NSTextView(frame: window.contentView!.bounds)
editor.autoresizingMask = [.width, .height]
window.contentView!.addSubview(editor)

func focusClient() {
    application.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(editor)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
        guard application.isActive && window.isKeyWindow && TISSelectInputSource(source) == noErr else {exit(4)}
        print("ready")
        fflush(stdout)
    }
}
FileHandle.standardInput.readabilityHandler = {handle in
    let data = handle.availableData
    guard !data.isEmpty else {DispatchQueue.main.async {application.terminate(nil)};return}
    let command = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    DispatchQueue.main.async {
        if command == "focus" {focusClient()}
        else if command == "quit" {application.terminate(nil)}
    }
}
application.run()
