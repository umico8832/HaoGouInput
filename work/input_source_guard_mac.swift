import AppKit
import ApplicationServices
import Carbon
import Foundation

private final class GuardAXSubscription {
    private var observer: AXObserver?
    private var application: AXUIElement?
    let changed: () -> Void

    init?(pid: pid_t, registering: () -> Void, changed: @escaping () -> Void) {
        self.changed = changed
        var observer: AXObserver?
        guard AXObserverCreate(pid, { _, _, _, context in
            guard let context else { return }
            Unmanaged<GuardAXSubscription>.fromOpaque(context).takeUnretainedValue().changed()
        }, &observer) == .success, let observer else { return nil }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.08)
        var added = false
        for name in [kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification] {
            registering()
            let status = AXObserverAddNotification(observer, application, name as CFString,
                                                  Unmanaged.passUnretained(self).toOpaque())
            added = added || status == .success
        }
        guard added else { return nil }
        self.observer = observer
        self.application = application
    }

    func start() {
        if let observer { CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
    }

    func stop() {
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
        observer = nil
        application = nil
    }
}

final class GuardMacEnvironment: GuardEnvironment {
    private struct Read {
        let pid: pid_t
        let applicationID: String
        let watchRevision: UInt64
        let completion: (GuardFocus?) -> Void
    }
    private let targetID: String
    private let worker = DispatchQueue(label: "dev.haogou.inputguard.focus", qos: .utility)
    private let mailbox = NSLock()
    private var nextRead: Read?
    private var verificationRead: Read?
    private var running = false
    private var stopped = false
    private var elements: [(pid: pid_t, element: AXUIElement, token: UInt64)] = []
    private var focusQueries: UInt64 = 0
    private var notificationSubscriptions: UInt64 = 0
    private var preparedWatchRevision: UInt64 = 0
    private var token: UInt64 = 0
    private var subscription: GuardAXSubscription?
    private var subscriptionPID: pid_t = 0
    private var watchRevision: UInt64 = 0
    private var deliveredFocus: GuardFocus?
    var changed: (() -> Void)?
#if HAOGOU_GUARD_FRONTEND
    var frontendApplications = Set<String>()
#endif

    init(targetID: String) { self.targetID = targetID }

    func readFocus(excluded: Set<String>, purpose: GuardReadPurpose, completion: @escaping (GuardFocus?) -> Void) {
        guard !stopped, currentSource() == .abc, AXIsProcessTrusted(),
              let app = NSWorkspace.shared.frontmostApplication,
              let id = app.bundleIdentifier, !excluded.contains(id), app.processIdentifier > 0, app.processIdentifier != getpid()
        else {
            changeSubscription(pid: 0)
            deliveredFocus = nil
            completion(nil)
            return
        }
#if HAOGOU_GUARD_FRONTEND
        // 取证期间用户切走时，只允许本会话合成客户端进入 AX 查询与恢复路径。
        guard frontendApplications.contains(id) else {
            stopObservingFocus()
            completion(nil)
            return
        }
#endif
        changeSubscription(pid: app.processIdentifier)
        mailbox.lock()
        let request = Read(pid: app.processIdentifier, applicationID: id, watchRevision: watchRevision, completion: completion)
        if purpose == .verification { verificationRead = request }
        else { nextRead = request }
        let start = !running
        running = true
        mailbox.unlock()
        if start { worker.async { [weak self] in self?.drain() } }
    }

    private func drain() {
        while true {
            mailbox.lock()
            let request = verificationRead ?? nextRead
            if verificationRead != nil { verificationRead = nil }
            else { nextRead = nil }
            if request == nil { running = false }
            mailbox.unlock()
            guard let request else { return }
            guard currentSource() == .abc, isCurrent(request) else { continue }
            let focus = query(request)
            guard currentSource() == .abc, isCurrent(request) else { continue }
            var watcher: GuardAXSubscription?
            let prepareWatch = preparedWatchRevision != request.watchRevision
            if prepareWatch {
                preparedWatchRevision = request.watchRevision
                watcher = GuardAXSubscription(pid: request.pid, registering: { [weak self] in
                    guard let self else { return }
                    self.mailbox.lock(); self.notificationSubscriptions &+= 1; self.mailbox.unlock()
                }) { [weak self] in self?.changed?() }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.stopped, self.watchRevision == request.watchRevision,
                      self.currentSource() == .abc else { return }
                if prepareWatch, self.watchRevision == request.watchRevision {
                    self.subscription = watcher
                    watcher?.start()
                }
                let current = NSWorkspace.shared.frontmostApplication
                let valid = current?.processIdentifier == request.pid &&
                    current?.bundleIdentifier == request.applicationID && AXIsProcessTrusted()
                self.deliveredFocus = valid ? focus : nil
                request.completion(valid ? focus : nil)
            }
        }
    }

    private func attribute(_ object: AXUIElement, _ name: String) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(object, 0.08)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(object, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func query(_ request: Read) -> GuardFocus? {
        guard isCurrent(request), currentSource() == .abc, AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { return nil }
        mailbox.lock(); focusQueries &+= 1; mailbox.unlock()
        let deadline = ProcessInfo.processInfo.systemUptime + 0.32
        let system = AXUIElementCreateSystemWide()
        guard let appValue = attribute(system, kAXFocusedApplicationAttribute),
              CFGetTypeID(appValue) == AXUIElementGetTypeID() else { return nil }
        let app = unsafeBitCast(appValue, to: AXUIElement.self)
        var focusedPID: pid_t = 0
        guard AXUIElementGetPid(app, &focusedPID) == .success, focusedPID == request.pid,
              ProcessInfo.processInfo.systemUptime < deadline,
              let elementValue = attribute(app, kAXFocusedUIElementAttribute),
              CFGetTypeID(elementValue) == AXUIElementGetTypeID() else { return nil }
        let element = unsafeBitCast(elementValue, to: AXUIElement.self)
        guard ProcessInfo.processInfo.systemUptime < deadline,
              let role = attribute(element, kAXRoleAttribute) as? String,
              ProcessInfo.processInfo.systemUptime < deadline else { return nil }
        let subrole = attribute(element, kAXSubroleAttribute) as? String
        guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
        let kind: GuardFocus.Kind
        if subrole == kAXSecureTextFieldSubrole { kind = .restricted }
        else if [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) &&
                    (subrole != nil || role == kAXTextAreaRole) { kind = .editable }
        else { kind = .unknown }
        let identity: UInt64
        if let existing = elements.first(where: { $0.pid == request.pid && CFEqual($0.element, element) }) {
            identity = existing.token
        } else {
            token &+= 1
            elements.append((request.pid, element, token))
            identity = token
        }
        return GuardFocus(processID: request.pid, applicationID: request.applicationID, token: identity, kind: kind)
    }

    private func isCurrent(_ request: Read) -> Bool {
        mailbox.lock(); defer { mailbox.unlock() }
        return !stopped && watchRevision == request.watchRevision
    }

    func activitySnapshot() -> (focusQueries: UInt64, applicationSubscriptions: UInt64) {
        mailbox.lock(); defer { mailbox.unlock() }
        return (focusQueries, notificationSubscriptions)
    }

    func stopObservingFocus() {
        changeSubscription(pid: 0)
        mailbox.lock(); nextRead = nil; verificationRead = nil; mailbox.unlock()
        deliveredFocus = nil
    }

    private func changeSubscription(pid: pid_t) {
        guard subscriptionPID != pid else { return }
        mailbox.lock(); watchRevision &+= 1; mailbox.unlock()
        subscription?.stop()
        subscription = nil
        subscriptionPID = pid
    }

    private func property(_ source: TISInputSource, _ key: CFString) -> AnyObject? {
        guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue()
    }

    func currentSource() -> InputSourceGuardPolicy.Source {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let id = property(source, kTISPropertyInputSourceID) as? String else { return .other }
        if id == targetID { return .target }
        return id == "com.apple.keylayout.ABC" ? .abc : .other
    }

    private func target() -> TISInputSource? {
        let filter = [kTISPropertyInputSourceID as String: targetID] as CFDictionary
        let sources = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] ?? []
        guard let source = sources.first(where: { property($0, kTISPropertyInputSourceIsEnabled) as? Bool == true &&
            property($0, kTISPropertyInputSourceIsSelectCapable) as? Bool == true }),
              let bundle = property(source, kTISPropertyBundleID) as? String else { return nil }
        let parents = TISCreateInputSourceList([kTISPropertyInputSourceID as String: bundle] as CFDictionary, true)?
            .takeRetainedValue() as? [TISInputSource] ?? []
        guard parents.contains(where: { property($0, kTISPropertyInputSourceIsEnabled) as? Bool == true }) else { return nil }
        return source
    }

    func targetAvailable() -> Bool { target() != nil }

    func selectTarget() -> Bool {
        guard !stopped, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              let focus = deliveredFocus, focus.kind == .editable,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == focus.processID,
              currentSource() == .abc,
              let source = target() else { return false }
        return TISSelectInputSource(source) == noErr
    }

    func stop() {
        stopObservingFocus()
        mailbox.lock(); stopped = true; mailbox.unlock()
    }
}
