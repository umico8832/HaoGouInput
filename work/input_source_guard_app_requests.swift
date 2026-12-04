import AppKit

final class GuardAppRequests {
    private unowned let host: GuardApplicationDelegate
    private var context: GuardRuntimeContext { host.context }
    private var settings: GuardSettingsController?
    private var showObserver: NSObjectProtocol?
    private var backupObserver: NSObjectProtocol?
    private var recentRequests: [String: Bool] = [:]
    private var requestOrder: [String] = []

    init(host: GuardApplicationDelegate) { self.host = host }

    var windowVisible: Bool { settings?.window?.isVisible == true }

    func reloadSettings() { settings?.reload() }

    func stopObserving() {
        let center = DistributedNotificationCenter.default()
        if let showObserver { center.removeObserver(showObserver) }
        if let backupObserver { center.removeObserver(backupObserver) }
    }

    func observeAppRequests() {
        backupObserver = DistributedNotificationCenter.default().addObserver(forName: Notification.Name(context.source + ".quitForDataBackup"), object: nil, queue: .main) { [weak self] note in
            guard let self, let request = note.userInfo?["request"] as? String, UUID(uuidString: request) != nil,
                  note.userInfo?["source"] as? String == self.context.source,
                  note.userInfo?["target"] as? Int32 == getpid(), let pid = note.userInfo?["pid"] as? Int32, pid > 1 else { return }
            let peer = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("HaoGouBackup.app")
            guard NSRunningApplication(processIdentifier: pid)?.bundleURL?.path == peer.path else { return }
            self.host.runtime?.finish()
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
    }

    func openRequestedSettings() {
        let request=ProcessInfo.processInfo.environment["HAOGOU_GUARD_SETTINGS_REQUEST"]
        let opened=showSettings(appearance: ProcessInfo.processInfo.environment["HAOGOU_GUARD_APPEARANCE"], pinned: ProcessInfo.processInfo.environment["HAOGOU_GUARD_PINNED"] == "1")
        if let request,UUID(uuidString:request) != nil {remember(request,opened:opened);acknowledge(request,opened:opened)}
    }

    private func acknowledge(_ request:String,opened:Bool) {
        DistributedNotificationCenter.default().postNotificationName(Notification.Name(context.source+".guardSettingsOpened"),object:nil,
            userInfo:["request":request,"source":context.source,"opened":opened],deliverImmediately:true)
    }

    private func remember(_ request:String,opened:Bool) {
        recentRequests[request]=opened;requestOrder.append(request)
        if requestOrder.count>32 { recentRequests.removeValue(forKey:requestOrder.removeFirst()) }
    }

    private func showSettings(appearance: String?, pinned: Bool) -> Bool {
        if settings == nil {
            let environment = GuardMacEnvironment(targetID: context.source)
            let controller = GuardSettingsController(context: context, targetAvailable: { environment.targetAvailable() })
            host.connect(controller)
            controller.runtimeRunning = { [weak self] in self?.host.runtime != nil }
            controller.runtimePaused = { [weak self] in self?.host.runtime?.paused ?? false }
            controller.lastMiss = { [weak self] in self?.host.runtime?.coordinator.lastMiss }
            settings = controller
        }
        if appearance == "dark" { settings?.window?.appearance = NSAppearance(named: .darkAqua) }
        else if appearance == "light" { settings?.window?.appearance = NSAppearance(named: .aqua) }
        settings?.window?.level = pinned ? .floating : .normal
        if host.developer {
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
}
