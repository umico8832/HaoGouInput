import AppKit
import Foundation

private final class GuardApplicationDelegate: NSObject, NSApplicationDelegate {
    let context: GuardRuntimeContext
    let settingsRequested: Bool
    let developer: Bool
    let awaitsRequest: Bool
    private var runtime: GuardRuntime?
    private var settings: GuardSettingsController?
    private var showObserver: NSObjectProtocol?
    private var backupObserver: NSObjectProtocol?
    private var recentRequests: [String:Bool] = [:]
    private var requestOrder: [String] = []

    init(context: GuardRuntimeContext, settingsRequested: Bool, developer: Bool, awaitsRequest: Bool) {
        self.context = context; self.settingsRequested = settingsRequested; self.developer = developer
        self.awaitsRequest = awaitsRequest
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do { try GuardRuntime(session: context).restrictProcess() }
        catch { NSApp.terminate(nil); return }
        backupObserver = DistributedNotificationCenter.default().addObserver(forName: Notification.Name(context.source + ".quitForDataBackup"), object: nil, queue: .main) { [weak self] note in
            guard let self, let request = note.userInfo?["request"] as? String, UUID(uuidString: request) != nil,
                  note.userInfo?["source"] as? String == self.context.source,
                  note.userInfo?["target"] as? Int32 == getpid(), let pid = note.userInfo?["pid"] as? Int32, pid > 1 else { return }
            let peer = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("HaoGouBackup.app")
            guard NSRunningApplication(processIdentifier: pid)?.bundleURL?.path == peer.path else { return }
            self.runtime?.finish()
            NSApp.terminate(nil)
        }
        let name = context.source + ".showGuardSettings"
        showObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(name), object: nil, queue: .main
        ) { [weak self] note in
            guard let self, let request = note.userInfo?["request"] as? String, UUID(uuidString: request) != nil else { return }
            guard note.userInfo?["source"] as? String == self.context.source else { return }
            if let opened=self.recentRequests[request] {
                self.acknowledge(request,opened:opened)
            } else {
                let opened=self.showSettings(appearance: note.userInfo?["appearance"] as? String, pinned: note.userInfo?["pinned"] as? Bool ?? false)
                self.remember(request,opened:opened)
                self.acknowledge(request,opened:opened)
            }
        }
        if context.validated, (try? context.configuration().enabled) == true {
            do { try startRuntime(prepared: false) }
            catch { runtime = nil }
        }
        if settingsRequested {
            let request=ProcessInfo.processInfo.environment["HAOGOU_GUARD_SETTINGS_REQUEST"]
            let opened=showSettings(appearance: ProcessInfo.processInfo.environment["HAOGOU_GUARD_APPEARANCE"], pinned: ProcessInfo.processInfo.environment["HAOGOU_GUARD_PINNED"] == "1")
            if let request,UUID(uuidString:request) != nil {remember(request,opened:opened);acknowledge(request,opened:opened)}
        }
        else if runtime == nil {
            if awaitsRequest { DispatchQueue.main.asyncAfter(deadline:.now()+5) { [weak self] in self?.terminateIfIdle() } }
            else { NSApp.terminate(nil) }
        }
    }

    private func acknowledge(_ request:String,opened:Bool) {
        DistributedNotificationCenter.default().postNotificationName(Notification.Name(context.source+".guardSettingsOpened"),object:nil,
            userInfo:["request":request,"source":context.source,"opened":opened],deliverImmediately:true)
    }

    private func remember(_ request:String,opened:Bool) {
        recentRequests[request]=opened;requestOrder.append(request)
        if requestOrder.count>32 { recentRequests.removeValue(forKey:requestOrder.removeFirst()) }
    }

    private func startRuntime(prepared: Bool) throws {
        if runtime != nil { return }
        let service = GuardRuntime(session: context)
        service.onTerminateRequest = { NSApp.terminate(nil) }
        service.onFinish = { [weak self] in
            guard let self else { return }
            self.runtime = nil
            self.settings?.reload()
            self.terminateIfIdle()
        }
        do { try service.start(prepared: prepared); runtime = service }
        catch { service.onFinish = {}; service.finish(); throw error }
    }

    private func showSettings(appearance: String?, pinned: Bool) -> Bool {
        if settings == nil {
            let environment = GuardMacEnvironment(targetID: context.source)
            let controller = GuardSettingsController(context: context, targetAvailable: { environment.targetAvailable() })
            controller.prepareRuntime = { [weak self] in
                guard let self else { throw GuardError.invalidSession }
                try self.startRuntime(prepared: true)
            }
            controller.stopPreparedRuntime = { [weak self] in self?.runtime?.finish() }
            controller.onPause = { [weak self] in self?.runtime?.togglePause() ?? false }
            controller.runtimeRunning = { [weak self] in self?.runtime != nil }
            controller.runtimePaused = { [weak self] in self?.runtime?.paused ?? false }
            controller.lastMiss = { [weak self] in self?.runtime?.coordinator.lastMiss }
            controller.onClose = { [weak self] in DispatchQueue.main.async { self?.terminateIfIdle() } }
            settings = controller
        }
        if appearance == "dark" { settings?.window?.appearance = NSAppearance(named: .darkAqua) }
        else if appearance == "light" { settings?.window?.appearance = NSAppearance(named: .aqua) }
        settings?.window?.level = pinned ? .floating : .normal
        if developer {
            guard let screen = NSScreen.screens.first(where: {
                guard let number = $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
                return CGDisplayIsBuiltin(number.uint32Value) != 0
            }), let window = settings?.window else { return false }
            let area = screen.visibleFrame.insetBy(dx: 12, dy: 12)
            window.setFrame(NSRect(x: area.midX - min(540, area.width) / 2, y: area.midY - min(380, area.height) / 2,
                                   width: min(540, area.width), height: min(380, area.height)), display: false)
        }
        settings?.reload(); settings?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        return settings?.window?.isVisible == true
    }

    private func terminateIfIdle() {
        if runtime == nil && settings?.window?.isVisible != true { NSApp.terminate(nil) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { false }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { runtime == nil }
    func applicationWillTerminate(_ notification: Notification) {
        runtime?.onFinish = {}; runtime?.finish()
        if let showObserver { DistributedNotificationCenter.default().removeObserver(showObserver) }
    }
}

@main
enum InputSourceGuardProductionMain {
    static func main() {
        do {
            let arguments = CommandLine.arguments
            let command = try GuardLaunchCommand(arguments:arguments)
            let context: GuardRuntimeContext
            let developer: Bool
            if case .testSettings(let root) = command {
                context = try GuardTestSession(path: root); developer = true
            } else if command == .awaitRequest,
                      Bundle.main.bundleIdentifier?.range(of:"^dev\\.ht[0-9]{3}t\\.inputguard$",options:.regularExpression) != nil {
                let root=Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                context=try GuardTestSession(path:root.path);developer=true
            } else {
                context = try GuardProductionContext(); developer = false
            }
            let app = NSApplication.shared
            let dataRoot = developer ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/" + context.source.components(separatedBy: ".")[1].dropLast().uppercased()) : context.directory.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let dataLock = HaoGouOpenDataLock(dataRoot.path, 0)
            guard dataLock >= 0 else { throw GuardError.invalidProfile }
            defer { close(dataLock) }
            app.setActivationPolicy(.accessory)
            let directSettings:Bool
            switch command {case .settings,.testSettings:directSettings=true;default:directSettings=false}
            let delegate = GuardApplicationDelegate(context: context, settingsRequested: directSettings, developer: developer,awaitsRequest:command == .awaitRequest)
            app.delegate = delegate
            app.run()
            withExtendedLifetime(delegate) {}
        } catch { exit(78) }
    }
}
