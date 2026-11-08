import Foundation

struct InputSourceGuardConfiguration: Codable, Equatable {
    let schema: Int
    let enabled: Bool
    let applications: [String]
    let source: String?

    init(schema: Int, enabled: Bool, applications: [String], source: String? = nil) {
        self.schema = schema; self.enabled = enabled; self.applications = applications; self.source = source
    }

    static let disabled = Self(schema: 1, enabled: false, applications: [])

    func validated() throws -> Self {
        guard schema == 1, applications.count <= 64, !enabled || !applications.isEmpty,
              Set(applications).count == applications.count,
              applications.allSatisfy({ value in
                  value.utf8.count <= 255 && value.range(
                      of: "^[A-Za-z0-9][A-Za-z0-9-]*(\\.[A-Za-z0-9-]+)+$",
                      options: .regularExpression
                  ) != nil
              }) else { throw GuardError.invalidConfiguration }
        if let source {
            guard source.utf8.count <= 255,
                  source.range(of: "^[A-Za-z0-9][A-Za-z0-9-]*(\\.[A-Za-z0-9-]+)+$", options: .regularExpression) != nil
            else { throw GuardError.invalidConfiguration }
        }
        return self
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 32_768,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys).isSubset(of: ["schema", "enabled", "applications", "source"]),
              Set(object.keys).isSuperset(of: ["schema", "enabled", "applications"])
        else { throw GuardError.invalidConfiguration }
        return try JSONDecoder().decode(Self.self, from: data).validated()
    }
}

enum GuardError: Error { case invalidConfiguration, invalidSession, invalidProfile }

struct GuardFocus: Equatable {
    enum Kind { case editable, restricted, unknown }
    let processID: Int32
    let applicationID: String
    let token: UInt64
    let kind: Kind
}

struct GuardRestoreRequest: Equatable {
    let revision: UInt64
    let focus: GuardFocus
}

struct InputSourceGuardPolicy {
    enum Source { case target, abc, other }
    enum State: String {
        case disabled, outsideApplications, unavailable, ready, pending, restored, yielded, paused
    }

    private(set) var configuration = InputSourceGuardConfiguration.disabled
    private(set) var revision: UInt64 = 0
    private(set) var focus: GuardFocus?
    private(set) var state = State.disabled
    private var attempted = false
    private var attemptedFocus: GuardFocus?
    private var attemptTimes: [TimeInterval] = []
    private var paused = false
    private var suspended = false
    var shouldObserveSource: Bool { eligible }

    mutating func configure(_ value: InputSourceGuardConfiguration) throws {
        configuration = try value.validated()
        invalidate()
        attemptedFocus = nil
        attemptTimes.removeAll()
        paused = false
        classify()
    }

    mutating func setPaused(_ value: Bool) {
        paused = value
        invalidate()
        attemptedFocus = nil
        classify()
    }

    mutating func setSuspended(_ value: Bool) {
        suspended = value
        invalidate()
        attemptedFocus = nil
        focus = nil
        classify()
    }

    mutating func updateFocus(_ value: GuardFocus?) {
        guard value != focus else { return }
        invalidate()
        focus = value
        if let value, let old = attemptedFocus {
            attempted = value.processID == old.processID && value.applicationID == old.applicationID && value.token == old.token
        }
        classify()
    }

    mutating func observe(_ source: Source, targetAvailable: Bool,
                          now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> GuardRestoreRequest? {
        guard eligible, let focus else { classify(); return nil }
        guard targetAvailable else { state = .unavailable; return nil }
        if source == .target {
            state = attempted ? .restored : .ready
            return nil
        }
        guard source == .abc else { state = .ready; return nil }
        guard !attempted else {
            if state != .pending { state = .yielded }
            return nil
        }
        attempted = true
        attemptedFocus = focus
        attemptTimes.removeAll { now - $0 >= 2 }
        guard attemptTimes.count < 3 else { state = .yielded; return nil }
        attemptTimes.append(now)
        state = .pending
        return GuardRestoreRequest(revision: revision, focus: focus)
    }

    func permits(_ request: GuardRestoreRequest, freshFocus: GuardFocus?, source: Source) -> Bool {
        eligible && state == .pending && revision == request.revision &&
            focus == request.focus && freshFocus == request.focus && source == .abc
    }

    mutating func completed(_ request: GuardRestoreRequest, selected: Bool) {
        guard revision == request.revision, focus == request.focus else { return }
        state = selected ? .restored : .yielded
    }

    private var eligible: Bool {
        guard configuration.enabled, !paused, !suspended, let focus else { return false }
        return focus.processID > 0 && focus.kind == .editable &&
            configuration.applications.contains(focus.applicationID)
    }

    private mutating func invalidate() {
        revision &+= 1
        attempted = false
    }

    private mutating func classify() {
        if !configuration.enabled { state = .disabled }
        else if paused || suspended { state = .paused }
        else if let focus, !configuration.applications.contains(focus.applicationID) {
            state = .outsideApplications
        } else if eligible { state = .ready }
        else { state = .unavailable }
    }
}
