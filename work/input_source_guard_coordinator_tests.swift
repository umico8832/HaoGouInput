import Foundation

private final class FixtureEnvironment: GuardEnvironment {
    var focus: GuardFocus?
    var failure = GuardFocusReadReason.unknownFocus
    var contextReads = 0
    var onContextRead: ((Int) -> Void)?
    var source = InputSourceGuardPolicy.Source.abc
    var available = true
    var succeeds = true
    var latency: TimeInterval = 0
    var selections = 0
    var reads = 0
    var subscriptions = 0
    var observing = false

    func stopObservingFocus() { observing = false }

    func readFocus(excluded: Set<String>, purpose: GuardReadPurpose, completion: @escaping (GuardFocusRead) -> Void) {
        reads += 1
        if !observing { subscriptions += 1; observing = true }
        if purpose == .context { contextReads += 1; onContextRead?(contextReads) }
        let result = GuardFocusRead(focus: focus, reason: focus == nil ? failure : .focused)
        DispatchQueue.main.asyncAfter(deadline: .now() + latency) { completion(result) }
    }
    func currentSource() -> InputSourceGuardPolicy.Source { source }
    func targetAvailable() -> Bool { available }
    func selectTarget() -> Bool {
        selections += 1
        if succeeds { source = .target }
        return succeeds
    }
}

@main
enum GuardCoordinatorTests {
    static func main() throws {
        let app = "dev.haogou.fixture"
        let focus = GuardFocus(processID: 123, applicationID: app, token: 1, kind: .editable)
        let configuration = InputSourceGuardConfiguration(schema: 2, enabled: true, excluded: ["dev.outside.app"])
        var checks: [String: Bool] = [:]
        func pump(_ duration: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(duration)) }
        func check(_ name: String, _ result: Bool) { precondition(result, name); checks[name] = result }
        func fixture() -> (FixtureEnvironment, GuardCoordinator) {
            let e = FixtureEnvironment(); e.focus = focus
            return (e, GuardCoordinator(environment: e, delay: 0.02))
        }
        do {
            let (e, c) = fixture()
            var pushedMiss: GuardMiss?
            c.missChanged = { pushedMiss = $0 }
            e.source = .target
            try c.configure(configuration)
            for _ in 0..<1000 { c.refresh() }
            c.pause(true); c.pause(false); c.suspend(true); c.suspend(false)
            pump(0.03)
            check("non_abc_idle_zero_focus_queries", e.reads == 0)
            check("non_abc_idle_zero_application_subscriptions", e.subscriptions == 0 && !e.observing)
            e.source = .abc; c.refresh(sourceNotification: true); pump(0.08)
            check("abc_restores_then_releases_observer", e.selections == 1 && !e.observing)
            let reads = e.reads, subscriptions = e.subscriptions
            for _ in 0..<1000 { c.refresh() }
            check("restored_idle_zero_additional_activity", e.reads == reads && e.subscriptions == subscriptions)
            e.source = .abc; c.refresh(sourceNotification: true); pump(0.04)
            e.focus = nil; c.refresh(); pump(0.02)
            e.focus = focus; c.refresh(); pump(0.04)
            check("return_same_field_yields", e.selections == 1)
            check("miss_change_reaches_subscriber", pushedMiss != nil && pushedMiss == c.lastMiss)
            check("yield_is_remembered_as_last_miss", c.lastMiss?.reason == .recentlyRestored && c.lastMiss?.applicationID == app)
            e.source = .other; c.refresh()
            check("other_source_cancels_application_subscription", !e.observing)
            c.stop()
        }
        do {
            let (e, c) = fixture()
            try c.configure(configuration)
            pump(0.005)
            for _ in 0..<200 { c.refresh() }
            pump(0.09)
            check("duplicate_notifications_select_once", e.selections == 1)
            e.source = .abc
            for _ in 0..<100 { c.refresh(sourceNotification: true) }
            pump(0.07)
            check("system_rejection_does_not_loop", e.selections == 1)
            e.focus = GuardFocus(processID: 123, applicationID: app, token: 2, kind: .editable)
            c.refresh(); pump(0.08)
            check("next_field_recovers", e.selections == 2)
            c.stop()
        }
        do {
            let (e, c) = fixture()
            try c.configure(configuration)
            pump(0.005)
            try c.configure(.disabled)
            pump(0.08)
            check("disable_before_delayed_work_selects_nothing", e.selections == 0)
        }
        do {
            let (e, c) = fixture()
            e.latency = 0.2
            try c.configure(configuration)
            var heartbeat = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { heartbeat = true }
            pump(0.04)
            check("slow_focus_read_does_not_block_main_queue", heartbeat)
            c.stop(); pump(0.22)
            check("late_read_after_stop_selects_nothing", e.selections == 0)
        }
        do {
            let (e, c) = fixture()
            try c.configure(configuration)
            pump(0.005)
            e.focus = GuardFocus(processID: 456, applicationID: "dev.outside.app", token: 1, kind: .editable)
            c.refresh(); pump(0.08)
            check("rapid_application_switch_drops_old_action", e.selections == 0)
            c.stop()
        }
        do {
            let (e, c) = fixture()
            try c.configure(configuration)
            pump(0.005)
            e.focus = GuardFocus(processID: 123, applicationID: app, token: 2, kind: .restricted)
            pump(0.08)
            check("fresh_password_focus_blocks_pending_action", e.selections == 0)
            c.stop()
        }
        for condition in ["permission_revoked", "target_removed", "user_selected_other_source", "sleep", "pause"] {
            let (e, c) = fixture()
            try c.configure(configuration)
            pump(0.005)
            switch condition {
            case "permission_revoked": e.focus = nil
            case "target_removed": e.available = false
            case "user_selected_other_source": e.source = .other
            case "sleep": c.suspend(true)
            default: c.pause(true)
            }
            pump(0.08)
            check(condition + "_cancels_selection", e.selections == 0)
            c.stop()
        }
        do {
            let (e, c) = fixture()
            e.succeeds = false
            try c.configure(configuration); pump(0.07)
            for _ in 0..<100 { c.refresh() }
            pump(0.07)
            check("failed_api_selects_once", e.selections == 1)
            c.stop()
        }
        do {
            let (e, c) = fixture()
            e.latency = 0.08
            try c.configure(configuration)
            e.focus = GuardFocus(processID: 456, applicationID: "dev.outside.app", token: 1, kind: .editable)
            e.latency = 0
            c.refresh(); pump(0.13)
            check("out_of_order_focus_reply_is_ignored", e.selections == 0)
            c.stop()
        }
        do {
            let (e, c) = fixture()
            try c.configure(configuration); pump(0.005)
            e.latency = 0.06
            pump(0.03)
            e.latency = 0
            c.refresh(); pump(0.12)
            check("duplicate_during_verification_preserves_valid_action", e.selections == 1)
            c.stop()
        }
        for scenario in ["secure", "unknown", "superseded", "retry", "missed_transition"] {
            let (e, c) = fixture()
            try c.configure(configuration); pump(0.08)
            e.source = .abc
            if scenario == "secure" {
                e.focus = GuardFocus(processID: 123, applicationID: app, token: 2, kind: .restricted)
            } else if scenario != "missed_transition" {
                e.focus = nil
            }
            if scenario == "superseded" { e.latency = 0.05 }
            if scenario == "retry" { e.failure = .timeout }
            c.refresh(sourceNotification: scenario != "missed_transition")
            if scenario != "superseded" { pump(0.01) }
            e.focus = focus; e.latency = 0
            if scenario != "retry" { c.refresh() }
            pump(scenario == "retry" ? 0.25 : 0.09)
            check(scenario + "_origin_does_not_block_return", e.selections == 2)
            c.stop()
        }
        for reason in [GuardFocusReadReason.axFailure, .timeout, .focusedApplicationFailed] {
            let e = FixtureEnvironment(); e.focus = nil; e.failure = reason
            let c = GuardCoordinator(environment: e, delay: 0.005, retryDelays: [0.01, 0.03, 0.06])
            e.onContextRead = { if $0 == 4 { e.focus = focus } }
            try c.configure(configuration); pump(0.12)
            check(reason.rawValue + "_retries_and_recovers", e.contextReads == 4 && e.selections == 1)
            check(reason.rawValue + "_recovered_retry_is_not_a_miss", c.lastMiss == nil)
            c.stop()
        }
        do {
            let e = FixtureEnvironment(); e.failure = .timeout
            let c = GuardCoordinator(environment: e, retryDelays: [0.01, 0.03, 0.06])
            try c.configure(configuration)
            for _ in 0..<5 { c.refresh() }
            pump(0.15)
            check("notification_burst_has_only_three_supplemental_reads", e.contextReads == 9 && e.selections == 0)
            check("exhausted_retries_are_a_miss", c.lastMiss?.reason == .unreadable)
            let exhausted = e.contextReads
            for _ in 0..<5 { c.refresh() }
            pump(0.12)
            check("notifications_do_not_replenish_retry_budget", e.contextReads == exhausted + 5)
            e.source = .other; c.refresh(); e.source = .abc; c.refresh(sourceNotification: true); pump(0.12)
            check("new_abc_episode_gets_fresh_budget", e.contextReads == exhausted + 9)
            c.stop()
        }
        for reason in [GuardFocusReadReason.unknownFocus, .excluded, .untrusted, .nonFrontendApplication,
                       .pidMismatch, .frontmostUnavailable, .secureInput, .stale, .notABC, .ownProcess, .stopped] {
            let e = FixtureEnvironment(); e.failure = reason
            let c = GuardCoordinator(environment: e, retryDelays: [0.01, 0.03, 0.06])
            try c.configure(configuration); pump(0.12)
            check(reason.rawValue + "_does_not_retry", e.reads == 1 && e.selections == 0)
            let expected: GuardMiss.Reason? = [.unknownFocus: .unrecognized(nil), .excluded: .excluded, .untrusted: .untrusted,
                .pidMismatch: .unreadable, .frontmostUnavailable: .unreadable, .secureInput: .secure][reason]
            check(reason.rawValue + "_miss_reason", c.lastMiss?.reason == expected)
            c.stop()
        }
        for kind in [GuardFocus.Kind.restricted, .unknown] {
            let e = FixtureEnvironment()
            e.focus = GuardFocus(processID: 123, applicationID: app, token: 1, kind: kind)
            let c = GuardCoordinator(environment: e, retryDelays: [0.01, 0.03, 0.06])
            try c.configure(configuration); pump(0.12)
            check(String(describing: kind) + "_focus_does_not_retry", e.reads == 1 && e.selections == 0)
            check(String(describing: kind) + "_focus_miss_reason",
                  c.lastMiss?.reason == (kind == .restricted ? .secure : .unrecognized(nil)) && c.lastMiss?.applicationID == app)
            c.stop()
        }
        for action in ["leave_abc", "pause", "suspend", "stop", "disable", "configuration"] {
            let e = FixtureEnvironment(); e.failure = .timeout
            let c = GuardCoordinator(environment: e, retryDelays: [0.04, 0.08, 0.12])
            try c.configure(configuration); pump(0.01)
            switch action {
            case "leave_abc": e.source = .other; c.refresh()
            case "pause": c.pause(true)
            case "suspend": c.suspend(true)
            case "stop": c.stop()
            case "disable": try c.configure(.disabled)
            default:
                e.failure = .excluded
                try c.configure(InputSourceGuardConfiguration(schema: 2, enabled: true, excluded: [app]))
            }
            let reads = e.reads
            pump(0.18)
            check(action + "_cancels_scheduled_retry", e.reads == reads && e.selections == 0)
            c.stop()
        }
        do {
            let e = FixtureEnvironment(); e.failure = .timeout; e.latency = 0.04
            let c = GuardCoordinator(environment: e, retryDelays: [0.01, 0.03, 0.06])
            try c.configure(configuration); c.pause(true); pump(0.15)
            check("cancelled_inflight_failure_cannot_enqueue_retry", e.reads == 1 && e.selections == 0)
            c.stop()
        }
        do {
            let e = FixtureEnvironment(); e.failure = .timeout
            let c = GuardCoordinator(environment: e, retryDelays: [0.04, 0.08, 0.12])
            try c.configure(configuration); pump(0.01)
            e.failure = .unknownFocus; c.refresh(); pump(0.18)
            check("known_nonretryable_result_cancels_existing_retry", e.reads == 2 && e.selections == 0)
            c.stop()
        }
        do {
            let e = FixtureEnvironment(); e.failure = .timeout
            var times: [TimeInterval] = []
            e.onContextRead = { _ in times.append(ProcessInfo.processInfo.systemUptime) }
            let c = GuardCoordinator(environment: e)
            try c.configure(configuration); pump(1.16)
            check("default_retry_deadlines", times.count == 4 && zip(times.dropFirst(), [0.15, 0.4, 1.0]).allSatisfy {
                $0.0 - times[0] >= $0.1 - 0.01 && $0.0 - times[0] < $0.1 + 0.12
            })
            c.stop()
        }
#if HAOGOU_GUARD_FRONTEND
        GuardFrontendTrace.shared.record("selection_result", ["osstatus": Int32(-50)])
        let trace = GuardFrontendTrace.shared.snapshot()
        let counts = trace["event_counts"] as! [String: Int]
        let statuses = trace["selection_status_counts"] as! [String: Int]
        check("frontend_traces_policy_retry_restore_and_verification", ["policy_state", "focus_retry_scheduled",
            "restore_requested", "verification_precheck", "verification_result"].allSatisfy { counts[$0, default: 0] > 0 })
        check("frontend_trace_preserves_selection_status", statuses["-50"] == 1)
        for _ in 0..<600 { GuardFrontendTrace.shared.record("bounded_fixture") }
        let bounded = GuardFrontendTrace.shared.snapshot()
        check("frontend_trace_is_bounded", bounded["stored_event_count"] as? Int == 512 && (bounded["dropped_events"] as? Int ?? 0) > 0)
        _ = try JSONSerialization.data(withJSONObject: bounded)
#endif
        print(String(data: try JSONSerialization.data(withJSONObject: ["passed": true, "checks": checks,
            "scope": "asynchronous coordinator tests; synthetic environment, no system selection"], options: [.sortedKeys]), encoding: .utf8)!)
    }
}
