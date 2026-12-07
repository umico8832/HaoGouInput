import Foundation

enum GuardReadPurpose: String { case context, verification }

enum GuardFocusReadReason: String {
    case focused, stopped, notABC, untrusted, excluded, nonFrontendApplication, frontmostUnavailable, ownProcess
    case stale, secureInput, focusedApplicationFailed, pidMismatch, axFailure, timeout, unknownFocus

    var retryable: Bool { self == .focusedApplicationFailed || self == .axFailure || self == .timeout }
}

struct GuardFocusRead {
    let focus: GuardFocus?
    let reason: GuardFocusReadReason
    var applicationID: String? = nil
    var stage: String? = nil
    var axStatus: Int32? = nil
    var axElapsed: TimeInterval? = nil
    var role: String? = nil
    var subrole: String? = nil
}

#if HAOGOU_GUARD_FRONTEND
final class GuardFrontendTrace {
    static let shared = GuardFrontendTrace()
    private let lock = NSLock()
    private var events: [[String: Any]] = []
    private var dropped = 0
    private var counts: [String: Int] = [:]
    private var reasons: [String: Int] = [:]
    private var statuses: [String: Int] = [:]

    func snapshot() -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        return ["events": events, "event_count": events.count + dropped, "stored_event_count": events.count,
                "dropped_events": dropped, "event_counts": counts, "focus_result_counts": reasons,
                "selection_status_counts": statuses]
    }

    func record(_ event: String, _ fields: [String: Any] = [:]) {
        lock.lock(); defer { lock.unlock() }
        counts[event, default: 0] += 1
        if event == "focus_read", let reason = fields["reason"] as? String { reasons[reason, default: 0] += 1 }
        if let status = fields["osstatus"] as? Int32 { statuses[String(status), default: 0] += 1 }
        guard events.count < 512 else { dropped += 1; return }
        var value = fields
        value["event"] = event
        value["uptime"] = ProcessInfo.processInfo.systemUptime
        events.append(value)
    }
}
#endif

// 最近一次停在 ABC 而没有换回的原因，只保存在内存里供设置窗口显示，不写盘。
struct GuardMiss: Equatable {
    enum Reason: Equatable {
        case excluded, secure, unrecognized(String?), recentlyRestored, rateLimited, targetUnavailable
        case verificationFailed, selectionFailed, untrusted, unreadable
    }
    let reason: Reason
    let applicationID: String?
    let date: Date
}

protocol GuardEnvironment: AnyObject {
    func readFocus(excluded: Set<String>, purpose: GuardReadPurpose, completion: @escaping (GuardFocusRead) -> Void)
    func stopObservingFocus()
    func currentSource() -> InputSourceGuardPolicy.Source
    func targetAvailable() -> Bool
    func selectTarget() -> Bool
}

final class GuardCoordinator {
    private let environment: GuardEnvironment
    private let delay: TimeInterval
    private let retryDelays: [TimeInterval]
    private var pending: DispatchWorkItem?
    private var retry: DispatchWorkItem?
    private var retryCount = 0
    private var retryStarted: TimeInterval?
    private var refreshRevision: UInt64 = 0
    private var lastSource: InputSourceGuardPolicy.Source?
    private var abcOrigin: GuardFocus?
    private var readingABCOrigin = false
    var missChanged: ((GuardMiss) -> Void)?
    private(set) var lastMiss: GuardMiss?
    private(set) var policy = InputSourceGuardPolicy() {
        didSet {
#if HAOGOU_GUARD_FRONTEND
            if oldValue.state != policy.state {
                GuardFrontendTrace.shared.record("policy_state", ["from": oldValue.state.rawValue,
                    "to": policy.state.rawValue, "revision": policy.revision])
            }
#endif
        }
    }

    init(environment: GuardEnvironment, delay: TimeInterval = 0.08,
         retryDelays: [TimeInterval] = [0.15, 0.4, 1.0]) {
        self.environment = environment
        self.delay = delay
        self.retryDelays = Array(retryDelays.prefix(3))
    }

    func configure(_ value: InputSourceGuardConfiguration) throws {
        dispatchPrecondition(condition: .onQueue(.main))
        cancel()
        try policy.configure(value)
        if value.enabled { refresh() }
    }

    func pause(_ value: Bool) {
        dispatchPrecondition(condition: .onQueue(.main))
        cancel()
        policy.setPaused(value)
        if !value { refresh() }
    }

    func suspend(_ value: Bool) {
        dispatchPrecondition(condition: .onQueue(.main))
        cancel()
        policy.setSuspended(value)
        if !value { refresh() }
    }

    func refresh(sourceNotification: Bool = false) {
        dispatchPrecondition(condition: .onQueue(.main))
        let source = environment.currentSource()
#if HAOGOU_GUARD_FRONTEND
        GuardFrontendTrace.shared.record("refresh", ["source": String(describing: source), "state": policy.state.rawValue])
#endif
        guard policy.configuration.enabled, policy.state != .paused, source == .abc else {
            cancel()
            if policy.configuration.enabled, policy.state != .paused { lastSource = source }
            policy.updateFocus(nil)
            return
        }
        if sourceNotification && readingABCOrigin { return }
        // 只有观察到切入 ABC 的通知时发起的首次查询能认定来源。被焦点事件替代或失败后，补读只认当前目标。
        let captureOrigin = sourceNotification && lastSource != nil && lastSource != .abc
        lastSource = .abc
        readingABCOrigin = captureOrigin
        refreshRevision &+= 1
        let revision = refreshRevision
        environment.readFocus(excluded: Set(policy.configuration.excluded), purpose: .context) { [weak self] result in
            guard let self, self.refreshRevision == revision else { return }
            guard self.environment.currentSource() == .abc else { self.refresh(); return }
            self.readingABCOrigin = false
            if captureOrigin { self.abcOrigin = result.focus }
            let oldRevision = self.policy.revision
            self.policy.updateFocus(result.focus)
            if oldRevision != self.policy.revision {
                self.pending?.cancel()
                self.pending = nil
            }
            let retrying = result.focus == nil && result.reason.retryable && self.scheduleRetry()
            if !retrying {
                self.cancelRetry()
                self.recordUnrestorable(result)
            }
            self.evaluate()
        }
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        cancel()
        try? policy.configure(.disabled)
    }

    private func cancelRetry() {
#if HAOGOU_GUARD_FRONTEND
        if retry != nil { GuardFrontendTrace.shared.record("focus_retry_cancelled") }
#endif
        retry?.cancel()
        retry = nil
    }

    private func recordMiss(_ reason: GuardMiss.Reason, _ applicationID: String?) {
        let miss = GuardMiss(reason: reason, applicationID: applicationID, date: Date())
        lastMiss = miss
        missChanged?(miss)
    }

    private func recordUnrestorable(_ result: GuardFocusRead) {
        let app = result.focus?.applicationID ?? result.applicationID
        if let focus = result.focus {
            if focus.kind == .restricted { recordMiss(.secure, app) }
            else if focus.kind == .unknown { recordMiss(.unrecognized(result.role), app) }
            return
        }
        switch result.reason {
        case .excluded: recordMiss(.excluded, app)
        case .secureInput: recordMiss(.secure, app)
        case .untrusted: recordMiss(.untrusted, app)
        case .unknownFocus: recordMiss(.unrecognized(result.role), app)
        case .frontmostUnavailable, .focusedApplicationFailed, .pidMismatch, .axFailure, .timeout: recordMiss(.unreadable, app)
        case .focused, .stopped, .notABC, .nonFrontendApplication, .ownProcess, .stale: break
        }
    }

    private func scheduleRetry() -> Bool {
        // 同一段 ABC 状态共用预算，重复系统通知不能补充次数或推迟期限。
        if retry != nil { return true }
        guard retryCount < retryDelays.count else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        if retryStarted == nil { retryStarted = now }
        let wait = max(0, retryStarted! + retryDelays[retryCount] - now)
        retryCount += 1
#if HAOGOU_GUARD_FRONTEND
        GuardFrontendTrace.shared.record("focus_retry_scheduled", ["attempt": retryCount, "delay": wait])
#endif
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.retry = nil
            self.refresh()
        }
        retry = item
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
        return true
    }

    private func cancel() {
        lastSource = nil
        abcOrigin = nil
        readingABCOrigin = false
        refreshRevision &+= 1
        cancelRetry()
        retryCount = 0
        retryStarted = nil
        environment.stopObservingFocus()
        pending?.cancel()
        pending = nil
    }

    private func evaluate() {
        guard policy.shouldObserveSource else { return }
        guard let request = policy.observe(environment.currentSource(), abcOrigin: abcOrigin, targetAvailable: environment.targetAvailable())
        else {
            switch policy.decline {
            case .recentlyAttempted:
#if HAOGOU_GUARD_FRONTEND
                if let focus = policy.focus {
                    GuardFrontendTrace.shared.record("same_field_yield", ["focus_pid": focus.processID, "focus_token": focus.token])
                }
#endif
                recordMiss(.recentlyRestored, policy.focus?.applicationID)
            case .rateLimited: recordMiss(.rateLimited, policy.focus?.applicationID)
            case .targetUnavailable: recordMiss(.targetUnavailable, policy.focus?.applicationID)
            case nil: break
            }
            return
        }
#if HAOGOU_GUARD_FRONTEND
        GuardFrontendTrace.shared.record("restore_requested", ["revision": request.revision, "focus_token": request.focus.token])
#endif
        let item = DispatchWorkItem { [weak self] in self?.verifyAndSelect(request) }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func verifyAndSelect(_ request: GuardRestoreRequest) {
        let permitted = policy.configuration.enabled && policy.state == .pending &&
            policy.permits(request, freshFocus: policy.focus, source: environment.currentSource())
#if HAOGOU_GUARD_FRONTEND
        GuardFrontendTrace.shared.record("verification_precheck", ["permitted": permitted, "revision": request.revision])
#endif
        guard permitted else { return }
        environment.readFocus(excluded: Set(policy.configuration.excluded), purpose: .verification) { [weak self] result in
            guard let self else { return }
            let available = self.environment.targetAvailable()
            let source = self.environment.currentSource()
            let permitted = available && self.policy.permits(request, freshFocus: result.focus, source: source)
#if HAOGOU_GUARD_FRONTEND
            GuardFrontendTrace.shared.record("verification_result", ["permitted": permitted,
                "reason": result.reason.rawValue, "revision": request.revision, "policy_revision": self.policy.revision,
                "state": self.policy.state.rawValue, "source": String(describing: source),
                "target_available": available, "focus_matches": result.focus == request.focus])
#endif
            guard self.policy.configuration.enabled, self.policy.state == .pending else { return }
            guard permitted else {
                self.policy.completed(request, selected: false)
                if source == .abc { self.recordMiss(.verificationFailed, request.focus.applicationID) }
                return
            }
            let selected = self.environment.selectTarget()
            self.policy.completed(request, selected: selected)
            if !selected { self.recordMiss(.selectionFailed, request.focus.applicationID) }
            self.pending = nil
            if self.environment.currentSource() != .abc { self.refresh() }
        }
    }
}
