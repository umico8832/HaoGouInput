import AppKit
import SwiftUI

struct SpikePage: View {
    var body: some View {
        Form { Section("验证") { Toggle("SwiftUI 在设置进程内运行", isOn: .constant(true)) } }.formStyle(.grouped)
    }
}

@_cdecl("HaoGouSettingsUIShow")
public func HaoGouSettingsUIShow() -> UnsafeMutableRawPointer? {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.contentViewController = NSHostingController(rootView: SpikePage())
    return Unmanaged.passRetained(window).toOpaque()
}
