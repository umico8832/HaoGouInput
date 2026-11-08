import AppKit
import SwiftUI

@MainActor private var settingsWindow: NSWindow?

@MainActor
@_cdecl("HaoGouSettingsUIShow")
// 返回借用指针，窗口由动态库持有，调用方不释放。
public func HaoGouSettingsUIShow() -> UnsafeMutableRawPointer? {
    if settingsWindow == nil {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 460),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.identifier = NSUserInterfaceItemIdentifier("HaoGouSettingsUI")
        window.title = HaoGouSettingsBackendShared().displayName() + "设置"
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: Text(window.title))
        settingsWindow = window
    }
    guard let window = settingsWindow else { return nil }
    window.level = .normal
    window.makeKeyAndOrderFront(nil)
    return Unmanaged.passUnretained(window).toOpaque()
}
