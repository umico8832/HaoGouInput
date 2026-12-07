import AppKit
import ApplicationServices
import Carbon
import Foundation
import IOKit

enum GuardSecureInput: Equatable {
    case inactive, unknownOwner, owned(pid_t)

    static func current() -> Self {
        guard IsSecureEventInputEnabled() else { return .inactive }
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != 0 else { return .unknownOwner }
        defer { IOObjectRelease(root) }
        let users = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString,
                                                     kCFAllocatorDefault, 0)?.takeRetainedValue()
        guard let sessions = users as? [[String: Any]] else { return .unknownOwner }
        return owner(in: sessions)
    }

    static func owner(in sessions: [[String: Any]]) -> Self {
        let active = sessions.filter { $0[kCGSessionOnConsoleKey as String] as? Bool == true }
        guard active.count == 1, let session = active.first,
              session[kCGSessionUserIDKey as String] as? uid_t == geteuid(),
              let pid = session["kCGSSessionSecureInputPID"] as? pid_t, pid > 1 else { return .unknownOwner }
        return .owned(pid)
    }

    func blocks(_ foregroundPID: pid_t) -> Bool {
        switch self {
        case .inactive: return false
        case .unknownOwner: return true
        case .owned(let pid): return pid == foregroundPID
        }
    }
}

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
        let purpose: GuardReadPurpose
        let completion: (GuardFocusRead) -> Void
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

    func readFocus(excluded: Set<String>, purpose: GuardReadPurpose, completion: @escaping (GuardFocusRead) -> Void) {
        func reject(_ reason: GuardFocusReadReason, _ applicationID: String? = nil) {
            stopObservingFocus()
            let result = GuardFocusRead(focus: nil, reason: reason, applicationID: applicationID)
            trace(result, purpose: purpose)
            completion(result)
        }
        guard !stopped else { reject(.stopped); return }
        guard currentSource() == .abc else { reject(.notABC); return }
        guard AXIsProcessTrusted() else { reject(.untrusted); return }
        guard let app = NSWorkspace.shared.frontmostApplication,
              let id = app.bundleIdentifier, app.processIdentifier > 0 else { reject(.frontmostUnavailable); return }
        guard !excluded.contains(id) else { reject(.excluded, id); return }
        guard app.processIdentifier != getpid() else { reject(.ownProcess); return }
#if HAOGOU_GUARD_FRONTEND
        // 取证期间用户切走时，只允许本会话合成客户端进入 AX 查询与恢复路径。
        guard frontendApplications.contains(id) else { reject(.nonFrontendApplication); return }
#endif
        changeSubscription(pid: app.processIdentifier)
        mailbox.lock()
        let request = Read(pid: app.processIdentifier, applicationID: id, watchRevision: watchRevision,
                           purpose: purpose, completion: completion)
        if purpose == .verification { verificationRead = request }
        else { nextRead = request }
        let start = !running
        running = true
        mailbox.unlock()
        if start { worker.async { [weak self] in self?.drain() } }
    }

    private func trace(_ result: GuardFocusRead, purpose: GuardReadPurpose) {
#if HAOGOU_GUARD_FRONTEND
        var fields: [String: Any] = ["purpose": purpose.rawValue, "reason": result.reason.rawValue,
            "retryable": result.reason.retryable, "kind": result.focus.map { String(describing: $0.kind) } ?? "none"]
        if let focus = result.focus { fields["focus_token"] = focus.token; fields["pid"] = focus.processID }
        if let stage = result.stage { fields["stage"] = stage }
        if let status = result.axStatus { fields["ax_status"] = status }
        if let elapsed = result.axElapsed { fields["ax_elapsed_seconds"] = elapsed }
        if let role = result.role { fields["role"] = role }
        if let subrole = result.subrole { fields["subrole"] = subrole }
        GuardFrontendTrace.shared.record("focus_read", fields)
#endif
    }

    // worker 上不调用 TIS：时钟这类只允许英文的输入框会让系统走要求主线程的内部路径并直接终止进程。
    // 过期请求只靠 watchRevision 判断；输入源由 readFocus 入口和主线程交付处复核。
    private func drain() {
        while true {
            mailbox.lock()
            let request = verificationRead ?? nextRead
            if verificationRead != nil { verificationRead = nil }
            else { nextRead = nil }
            if request == nil { running = false }
            mailbox.unlock()
            guard let request else { return }
            guard isCurrent(request) else {
                trace(GuardFocusRead(focus: nil, reason: .stale), purpose: request.purpose)
                continue
            }
            let result = query(request)
            trace(result, purpose: request.purpose)
            guard isCurrent(request) else { continue }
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
                var delivered = valid ? result : GuardFocusRead(focus: nil,
                    reason: AXIsProcessTrusted() ? .pidMismatch : .untrusted, stage: "delivery")
                delivered.applicationID = request.applicationID
                if !valid { self.trace(delivered, purpose: request.purpose) }
                self.deliveredFocus = delivered.focus
                request.completion(delivered)
            }
        }
    }

    private func attribute(_ object: AXUIElement, _ name: String) -> (value: CFTypeRef?, status: AXError, elapsed: TimeInterval) {
        AXUIElementSetMessagingTimeout(object, 0.08)
        var value: CFTypeRef?
        let started = ProcessInfo.processInfo.systemUptime
        let status = AXUIElementCopyAttributeValue(object, name as CFString, &value)
        return (value, status, ProcessInfo.processInfo.systemUptime - started)
    }

    private func query(_ request: Read) -> GuardFocusRead {
        func blocked(_ reason: GuardFocusReadReason, _ stage: String? = nil) -> GuardFocusRead {
            GuardFocusRead(focus: nil, reason: reason, stage: stage)
        }
        func failed(_ read: (value: CFTypeRef?, status: AXError, elapsed: TimeInterval), _ stage: String) -> GuardFocusRead {
            let reason: GuardFocusReadReason
            if read.status == .apiDisabled { reason = .untrusted }
            else if read.status == .success || read.status == .noValue || read.status == .attributeUnsupported { reason = .unknownFocus }
            else if read.status == .cannotComplete && read.elapsed >= 0.075 { reason = .timeout }
            else { reason = stage == "focused_application" ? .focusedApplicationFailed : .axFailure }
            return GuardFocusRead(focus: nil, reason: reason, stage: stage, axStatus: read.status.rawValue, axElapsed: read.elapsed)
        }
        guard isCurrent(request) else { return blocked(.stale) }
        guard AXIsProcessTrusted() else { return blocked(.untrusted) }
        guard !GuardSecureInput.current().blocks(request.pid) else { return blocked(.secureInput) }
        mailbox.lock(); focusQueries &+= 1; mailbox.unlock()
        let deadline = ProcessInfo.processInfo.systemUptime + 0.32
        let appRead = attribute(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute)
        guard appRead.status == .success, let appValue = appRead.value,
              CFGetTypeID(appValue) == AXUIElementGetTypeID() else { return failed(appRead, "focused_application") }
        let app = unsafeBitCast(appValue, to: AXUIElement.self)
        var focusedPID: pid_t = 0
        let pidStatus = AXUIElementGetPid(app, &focusedPID)
        guard pidStatus == .success else {
            return GuardFocusRead(focus: nil, reason: .axFailure, stage: "pid", axStatus: pidStatus.rawValue)
        }
        guard focusedPID == request.pid else { return blocked(.pidMismatch, "pid") }
        guard ProcessInfo.processInfo.systemUptime < deadline else { return blocked(.timeout, "focused_application") }
        let elementRead = attribute(app, kAXFocusedUIElementAttribute)
        guard elementRead.status == .success, let elementValue = elementRead.value,
              CFGetTypeID(elementValue) == AXUIElementGetTypeID() else { return failed(elementRead, "focused_element") }
        let element = unsafeBitCast(elementValue, to: AXUIElement.self)
        guard ProcessInfo.processInfo.systemUptime < deadline else { return blocked(.timeout, "focused_element") }
        let roleRead = attribute(element, kAXRoleAttribute)
        guard roleRead.status == .success, let role = roleRead.value as? String else { return failed(roleRead, "role") }
        guard ProcessInfo.processInfo.systemUptime < deadline else { return blocked(.timeout, "role") }
        let subroleRead = attribute(element, kAXSubroleAttribute)
        if ![.success, .noValue, .attributeUnsupported].contains(subroleRead.status) {
            var result = failed(subroleRead, "subrole")
            result.role = role
            return result
        }
        let subrole = subroleRead.value as? String
        guard ProcessInfo.processInfo.systemUptime < deadline else { return blocked(.timeout, "subrole") }
        let kind: GuardFocus.Kind
        if subrole == kAXSecureTextFieldSubrole { kind = .restricted }
        else if [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) { kind = .editable }
        else { kind = .unknown }
        let identity: UInt64
        if let existing = elements.first(where: { $0.pid == request.pid && CFEqual($0.element, element) }) {
            identity = existing.token
        } else {
            token &+= 1
            elements.append((request.pid, element, token))
            identity = token
        }
        let focus = GuardFocus(processID: request.pid, applicationID: request.applicationID, token: identity, kind: kind)
        return GuardFocusRead(focus: focus, reason: .focused, role: role, subrole: subrole)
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
        dispatchPrecondition(condition: .onQueue(.main))
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let id = property(source, kTISPropertyInputSourceID) as? String else { return .other }
        if id == targetID { return .target }
        return id == "com.apple.keylayout.ABC" ? .abc : .other
    }

    private func target() -> TISInputSource? {
        dispatchPrecondition(condition: .onQueue(.main))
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
        guard !stopped, AXIsProcessTrusted(),
              let focus = deliveredFocus, focus.kind == .editable,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == focus.processID,
              currentSource() == .abc,
              let source = target() else {
#if HAOGOU_GUARD_FRONTEND
            GuardFrontendTrace.shared.record("selection_blocked")
#endif
            return false
        }
        let secureInput = GuardSecureInput.current()
        guard !secureInput.blocks(focus.processID) else {
#if HAOGOU_GUARD_FRONTEND
            GuardFrontendTrace.shared.record("selection_blocked", ["reason": "secureInput"])
#endif
            return false
        }
#if HAOGOU_GUARD_FRONTEND
        let requestedAt = ProcessInfo.processInfo.systemUptime
#endif
        let status = TISSelectInputSource(source)
#if HAOGOU_GUARD_FRONTEND
        var fields: [String: Any] = ["osstatus": status, "current_source": String(describing: currentSource()),
                                     "focus_pid": focus.processID, "focus_token": focus.token, "requested_at": requestedAt]
        if case .owned(let pid) = secureInput, let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
           frontendApplications.contains(id) { fields["secure_test_owner_pid"] = pid }
        GuardFrontendTrace.shared.record("tis_select", fields)
#endif
        return status == noErr
    }

#if HAOGOU_GUARD_FRONTEND
    func flushTrace(completion: @escaping () -> Void) {
        worker.async { DispatchQueue.main.async(execute: completion) }
    }
#endif

    func stop() {
        stopObservingFocus()
        mailbox.lock(); stopped = true; mailbox.unlock()
    }
}
