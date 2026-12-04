import AppKit
import Foundation

final class GuardApplicationDelegate: NSObject, NSApplicationDelegate {
    let context: GuardRuntimeContext
    let settingsRequested: Bool
    let developer: Bool
    let awaitsRequest: Bool
    private(set) var runtime: GuardRuntime?
    private lazy var requests = GuardAppRequests(host: self)

    init(context: GuardRuntimeContext, settingsRequested: Bool, developer: Bool, awaitsRequest: Bool) {
        self.context = context; self.settingsRequested = settingsRequested; self.developer = developer
        self.awaitsRequest = awaitsRequest
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do { try GuardRuntime(session: context).restrictProcess() }
        catch { NSApp.terminate(nil); return }
        requests.observeAppRequests()
        if context.validated, (try? context.configuration().enabled) == true {
            do { try startRuntime(prepared: false) }
            catch { runtime = nil }
        }
        if settingsRequested {
            requests.openRequestedSettings()
        }
        else if runtime == nil {
            if awaitsRequest { DispatchQueue.main.asyncAfter(deadline:.now()+5) { [weak self] in self?.terminateIfIdle() } }
            else { NSApp.terminate(nil) }
        }
    }

    private func startRuntime(prepared: Bool) throws {
        if runtime != nil { return }
        let service = GuardRuntime(session: context)
        service.onTerminateRequest = { NSApp.terminate(nil) }
        service.onFinish = { [weak self] in
            guard let self else { return }
            self.runtime = nil
            self.requests.reloadSettings()
            self.terminateIfIdle()
        }
        do { try service.start(prepared: prepared); runtime = service }
        catch { service.onFinish = {}; service.finish(); throw error }
    }

    func connect(_ controller: GuardSettingsController) {
        controller.prepareRuntime = { [weak self] in
            guard let self else { throw GuardError.invalidSession }
            try self.startRuntime(prepared: true)
        }
        controller.stopPreparedRuntime = { [weak self] in self?.runtime?.finish() }
        controller.onPause = { [weak self] in self?.runtime?.togglePause() ?? false }
        controller.onClose = { [weak self] in DispatchQueue.main.async { self?.terminateIfIdle() } }
    }

    private func terminateIfIdle() {
        if runtime == nil && !requests.windowVisible { NSApp.terminate(nil) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { false }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { runtime == nil }
    func applicationWillTerminate(_ notification: Notification) {
        runtime?.onFinish = {}; runtime?.finish()
        requests.stopObserving()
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
