import AppKit

final class GuardAppRequests {
    private unowned let host: GuardApplicationDelegate
    private var context: GuardRuntimeContext { host.context }
    private var settings: GuardSettingsController?
    private var model: GuardSettingsModel?
    private var controlObserver: NSObjectProtocol?
    private var permissionTimer: Timer?
    private var lastPermission: Bool?
    private var pendingPush = false
    private var revision = 0

    private final class Client {
        let process: NSRunningApplication
        var sequence = 0
        var error: String?
        init(_ process: NSRunningApplication) { self.process = process }
    }
    private var clients: [String: Client] = [:]
    var hasClients: Bool { !clients.isEmpty }

    private var showObserver: NSObjectProtocol?
    private var backupObserver: NSObjectProtocol?
    private var recentRequests: [String: Bool] = [:]
    private var requestOrder: [String] = []

    init(host: GuardApplicationDelegate) { self.host = host }

    var windowVisible: Bool { settings?.window?.isVisible == true }

    private func settingsModel() -> GuardSettingsModel {
        if let model { return model }
        let environment = GuardMacEnvironment(targetID: context.source)
        let value = GuardSettingsModel(context: context, targetAvailable: { environment.targetAvailable() })
        host.connect(value)
        value.changed = { [weak self] in self?.stateChanged() }
        model = value
        return value
    }

    func runtimeChanged() { model?.reload() }

    func stateChanged() {
        guard !pendingPush, settings != nil || hasClients else { return }
        pendingPush = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingPush = false
            self.settings?.refresh()
            guard self.hasClients else { return }
            let snapshot = self.snapshot()
            self.lastPermission = snapshot["accessibilityGranted"] as? Bool
            for token in self.clients.keys { self.send(snapshot, to: token) }
        }
    }

    private func snapshot() -> [String: Any] {
        let model = settingsModel()
        revision += 1
        let granted = model.permissionAvailable()
        var state: [String: Any] = ["source": context.source, "pid": getpid(), "revision": revision,
            "enabled": model.configuration.enabled, "paused": model.runtimePaused(), "running": model.runtimeRunning(),
            "accessibilityGranted": granted, "excluded": model.configuration.excluded]
        if let miss = model.lastMiss() {
            var payload: [String: Any] = ["appName": GuardSettingsModel.appName(miss.applicationID),
                                          "reason": GuardSettingsModel.reason(miss), "date": miss.date]
            payload["detail"] = GuardSettingsModel.detail(miss)
            state["lastMiss"] = payload
        }
        state["readError"] = model.readError
        return state
    }

    private func send(_ state: [String: Any], to token: String, sequence: Int? = nil, error: String? = nil) {
        var payload = state
        payload["sequence"] = sequence
        payload["error"] = error
        DistributedNotificationCenter.default().postNotificationName(Notification.Name(context.source + ".guardControlState"),
            object: token, userInfo: payload, deliverImmediately: true)
    }

    private func receive(_ note: Notification) {
        guard let info = note.userInfo, info["source"] as? String == context.source,
              info["target"] as? Int32 == getpid(), let token = note.object as? String, UUID(uuidString: token) != nil,
              let pid = info["pid"] as? Int32, pid > 1, let action = info["action"] as? String,
              let sequence = info["sequence"] as? Int, sequence > 0 else { return }
        let client: Client
        if let existing = clients[token] {
            guard existing.process.processIdentifier == pid, !existing.process.isTerminated else { return }
            client = existing
        } else {
            let contents = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            let name = context.source == "dev.sgoff.inputmethod.sogou.pinyin" ? "SGOffPreference.app" : "HaoGouSettings.app"
            guard action != "disconnect", let process = NSRunningApplication(processIdentifier: pid),
                  process.bundleURL?.standardizedFileURL.path == contents.appendingPathComponent(name).path else { return }
            client = Client(process)
            clients[token] = client
            startPermissionChecks()
        }
        guard sequence >= client.sequence else { return }
        if action == "disconnect" {
            clients.removeValue(forKey: token)
            stopIfUnused()
            return
        }
        if sequence > client.sequence {
            client.sequence = sequence
            client.error = perform(action, value: info["value"])
        }
        send(snapshot(), to: token, sequence: sequence, error: client.error)
    }

    private func perform(_ action: String, value: Any?) -> String? {
        let model = settingsModel()
        if let error = model.readError, action != "refresh", action != "requestAccessibility" { return error }
        do {
            switch action {
            case "refresh":
                model.reload()
                host.retrySavedRuntime()
            case "enable": try model.setEnabled(true)
            case "disable": try model.setEnabled(false)
            case "pause": try model.setPaused(true)
            case "resume": try model.setPaused(false)
            case "requestAccessibility": model.requestPermission()
            case "add":
                guard let path = value as? String, path.hasPrefix("/"), path.utf8.count <= Int(PATH_MAX) else {
                    return "无法识别所选应用"
                }
                try model.addApplication(URL(fileURLWithPath: path))
            case "remove":
                guard let id = value as? String, model.configuration.excluded.contains(id) else { return nil }
                try model.removeApplications([id])
            default: return "无法识别此操作"
            }
            return nil
        } catch {
            switch action {
            case "enable":
                if !context.validated { return "此版本暂未开放自动保持" }
                if !model.permissionAvailable() { return "需要辅助功能权限" }
                if !model.targetAvailable() { return "请先启用好狗输入法" }
                return "未能开启输入源保持，请重试"
            case "add", "remove": return model.operationMessage ?? "应用列表未保存，请重试"
            case "pause", "resume": return "输入源保持尚未运行"
            default: return "未能更改设置，请重试"
            }
        }
    }

    private func startPermissionChecks() {
        guard permissionTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.clients = self.clients.filter { !$0.value.process.isTerminated }
            guard self.hasClients else { self.stopIfUnused(); return }
            if self.model?.permissionAvailable() != self.lastPermission { self.stateChanged() }
        }
        timer.tolerance = 0.4
        permissionTimer = timer
    }

    private func stopIfUnused() {
        guard !hasClients else { return }
        permissionTimer?.invalidate()
        permissionTimer = nil
        host.terminateIfIdle()
    }


    func stopObserving() {
        let center = DistributedNotificationCenter.default()
        permissionTimer?.invalidate()
        if let controlObserver { center.removeObserver(controlObserver) }
        if let showObserver { center.removeObserver(showObserver) }
        if let backupObserver { center.removeObserver(backupObserver) }
    }

    func observeAppRequests() {
        controlObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(context.source + ".guardControl"), object: nil, queue: .main
        ) { [weak self] note in self?.receive(note) }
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
            let controller = GuardSettingsController(model: settingsModel())
            controller.onClose = { [weak self] in DispatchQueue.main.async { self?.host.terminateIfIdle() } }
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
        settingsModel().reload(); settings?.refresh(); settings?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        return settings?.window?.isVisible == true
    }
}
