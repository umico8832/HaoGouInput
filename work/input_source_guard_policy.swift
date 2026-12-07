import Foundation
import CoreFoundation

struct InputSourceGuardConfiguration: Codable, Equatable {
    let schema: Int
    let enabled: Bool
    let excluded: [String]
    let source: String?

    init(schema: Int, enabled: Bool, excluded: [String], source: String? = nil) {
        self.schema = schema; self.enabled = enabled; self.excluded = excluded; self.source = source
    }

    static let disabled = Self(schema: 2, enabled: false, excluded: [])

    func validated() throws -> Self {
        guard schema == 2, excluded.count <= 64,
              Set(excluded).count == excluded.count,
              excluded.allSatisfy({ value in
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
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw GuardError.invalidConfiguration }
        if let schema = object["schema"] as? NSNumber, CFGetTypeID(schema) != CFBooleanGetTypeID(), schema == 1 {
            return .disabled
        }
        guard Set(object.keys).isSubset(of: ["schema", "enabled", "excluded", "source"]),
              Set(object.keys).isSuperset(of: ["schema", "enabled", "excluded"])
        else { throw GuardError.invalidConfiguration }
        return try JSONDecoder().decode(Self.self, from: data).validated()
    }
}

enum GuardError: Error { case invalidConfiguration, invalidSession, invalidProfile }

struct GuardFocus: Hashable {
    enum Kind: Hashable { case editable, restricted, unknown }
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
    enum Decline { case recentlyAttempted, rateLimited, targetUnavailable }
    // 同一输入框尝试后在此时间内再被切成 ABC 才让步，防止和系统来回抢；过后照常恢复。
    static let yieldWindow: TimeInterval = 15
    enum State: String {
        case disabled, outsideApplications, unavailable, ready, pending, restored, yielded, paused
    }

    private(set) var configuration = InputSourceGuardConfiguration.disabled
    private(set) var revision: UInt64 = 0
    private(set) var focus: GuardFocus?
    private(set) var state = State.disabled
    private var attempted = false
    private var attemptedFoci: [GuardFocus: TimeInterval] = [:]
    private(set) var decline: Decline?
    private var attemptTimes: [TimeInterval] = []
    private var paused = false
    private var suspended = false
    var shouldObserveSource: Bool { eligible }

    mutating func configure(_ value: InputSourceGuardConfiguration) throws {
        configuration = try value.validated()
        invalidate()
        attemptedFoci.removeAll()
        attemptTimes.removeAll()
        paused = false
        classify()
    }

    mutating func setPaused(_ value: Bool) {
        paused = value
        invalidate()
        attemptedFoci.removeAll()
        classify()
    }

    mutating func setSuspended(_ value: Bool) {
        suspended = value
        invalidate()
        attemptedFoci.removeAll()
        focus = nil
        classify()
    }

    mutating func updateFocus(_ value: GuardFocus?) {
        guard value != focus else { return }
        invalidate()
        focus = value
        classify()
    }

    mutating func observe(_ source: Source, abcOrigin: GuardFocus?, targetAvailable: Bool,
                          now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> GuardRestoreRequest? {
        decline = nil
        guard eligible, let focus else { classify(); return nil }
        guard targetAvailable else { state = .unavailable; decline = .targetUnavailable; return nil }
        if source == .target {
            state = attempted ? .restored : .ready
            return nil
        }
        guard source == .abc else { state = .ready; return nil }
        guard state != .pending else { return nil }
        attemptedFoci = attemptedFoci.filter { now - $0.value < Self.yieldWindow }
        if focus == abcOrigin, attemptedFoci[focus] != nil {
            state = .yielded; decline = .recentlyAttempted
            return nil
        }
        // 同一轮持续停在该框时，重复通知不重发已执行或复核失败的请求。
        if attempted, attemptedFoci[focus] != nil { return nil }
        attemptTimes.removeAll { now - $0 >= 2 }
        guard attemptTimes.count < 3 else { state = .yielded; decline = .rateLimited; return nil }
        attempted = true
        attemptedFoci[focus] = now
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
            !configuration.excluded.contains(focus.applicationID)
    }

    private mutating func invalidate() {
        revision &+= 1
        attempted = false
    }

    private mutating func classify() {
        if !configuration.enabled { state = .disabled }
        else if paused || suspended { state = .paused }
        else if let focus, configuration.excluded.contains(focus.applicationID) {
            state = .outsideApplications
        } else if eligible { state = .ready }
        else { state = .unavailable }
    }
}
