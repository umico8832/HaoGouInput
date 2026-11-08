import Foundation

enum GuardReadPurpose { case context, verification }

protocol GuardEnvironment: AnyObject {
    func readFocus(applications: Set<String>, purpose: GuardReadPurpose, completion: @escaping (GuardFocus?) -> Void)
    func currentSource() -> InputSourceGuardPolicy.Source
    func targetAvailable() -> Bool
    func selectTarget() -> Bool
}

final class GuardCoordinator {
    private let environment: GuardEnvironment
    private let delay: TimeInterval
    private var pending: DispatchWorkItem?
    private var refreshRevision: UInt64 = 0
    private(set) var policy = InputSourceGuardPolicy()

    init(environment: GuardEnvironment, delay: TimeInterval = 0.08) {
        self.environment = environment
        self.delay = delay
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

    func refresh() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard policy.configuration.enabled, policy.state != .paused else { return }
        refreshRevision &+= 1
        let revision = refreshRevision
        environment.readFocus(applications: Set(policy.configuration.applications), purpose: .context) { [weak self] focus in
            guard let self, self.refreshRevision == revision else { return }
            let oldRevision = self.policy.revision
            self.policy.updateFocus(focus)
            if oldRevision != self.policy.revision {
                self.pending?.cancel()
                self.pending = nil
            }
            self.evaluate()
        }
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        cancel()
        try? policy.configure(.disabled)
    }

    private func cancel() {
        refreshRevision &+= 1
        pending?.cancel()
        pending = nil
    }

    private func evaluate() {
        guard policy.shouldObserveSource else { return }
        guard let request = policy.observe(environment.currentSource(), targetAvailable: environment.targetAvailable())
        else { return }
        let item = DispatchWorkItem { [weak self] in self?.verifyAndSelect(request) }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func verifyAndSelect(_ request: GuardRestoreRequest) {
        guard policy.configuration.enabled, policy.state == .pending else { return }
        guard policy.permits(request, freshFocus: policy.focus, source: environment.currentSource()) else { return }
        environment.readFocus(applications: Set(policy.configuration.applications), purpose: .verification) { [weak self] focus in
            guard let self else { return }
            guard self.policy.configuration.enabled, self.policy.state == .pending else { return }
            guard self.environment.targetAvailable(),
                  self.policy.permits(request, freshFocus: focus, source: self.environment.currentSource())
            else {
                self.policy.completed(request, selected: false)
                return
            }
            let selected = self.environment.selectTarget()
            self.policy.completed(request, selected: selected)
            self.pending = nil
        }
    }
}
