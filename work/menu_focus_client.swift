import AppKit
import Carbon
import Darwin
import Foundation

guard CommandLine.arguments.count == 3 else {exit(2)}
let sourceID = CommandLine.arguments[1]
let settingsID = CommandLine.arguments[2]
guard sourceID.hasPrefix("dev.ht"), settingsID.hasPrefix("dev.ht") else {exit(2)}
let originalApplication=NSWorkspace.shared.frontmostApplication
let originalSource=TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
var originalWindow:CFTypeRef?
if let originalApplication {
    AXUIElementCopyAttributeValue(AXUIElementCreateApplication(originalApplication.processIdentifier),kAXFocusedWindowAttribute as CFString,&originalWindow)
}
guard let screen=NSScreen.screens.first(where:{screen in
    guard let number=screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {return false}
    return CGDisplayIsBuiltin(number.uint32Value) != 0
}) else {exit(5)}
let filter = [kTISPropertyInputSourceID as String: sourceID] as CFDictionary
guard let sources = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource], let source = sources.first else {exit(3)}
let application = NSApplication.shared
application.setActivationPolicy(.regular)
let window = NSWindow(contentRect: NSRect(x: screen.visibleFrame.midX-200, y: screen.visibleFrame.midY-60, width: 400, height: 120), styleMask: [.titled, .closable], backing: .buffered, defer: false)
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
func restoreEnvironment() {
    if let current=TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),let raw=TISGetInputSourceProperty(current,kTISPropertyInputSourceID),
       Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String==sourceID,let originalSource {TISSelectInputSource(originalSource)}
    let current=NSWorkspace.shared.frontmostApplication
    if current?.processIdentifier==ProcessInfo.processInfo.processIdentifier || current?.bundleIdentifier==settingsID {
        originalApplication?.activate(options:[])
        if let originalWindow {AXUIElementPerformAction(originalWindow as! AXUIElement,kAXRaiseAction as CFString)}
    }
}
FileHandle.standardInput.readabilityHandler = {handle in
    let data = handle.availableData
    guard !data.isEmpty else {DispatchQueue.main.async {restoreEnvironment();application.terminate(nil)};return}
    let command = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    DispatchQueue.main.async {
        if command == "focus" {focusClient()}
        else if command == "quit" {restoreEnvironment();application.terminate(nil)}
    }
}
signal(SIGTERM,SIG_IGN)
let termination=DispatchSource.makeSignalSource(signal:SIGTERM,queue:.main)
termination.setEventHandler {restoreEnvironment();application.terminate(nil)}
termination.resume()
application.run()
