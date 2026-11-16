import Foundation

private final class FixtureEnvironment: GuardEnvironment {
    var focus: GuardFocus?
    var source = InputSourceGuardPolicy.Source.abc
    var available = true
    var succeeds = true
    var latency: TimeInterval = 0
    var selections = 0
    var reads = 0
    var subscriptions = 0
    var observing = false

    func stopObservingFocus() { observing = false }

    func readFocus(excluded: Set<String>, purpose: GuardReadPurpose, completion: @escaping (GuardFocus?) -> Void) {
        reads += 1
        if !observing { subscriptions += 1; observing = true }
        let result = focus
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
            e.source = .target
            try c.configure(configuration)
            for _ in 0..<1000 { c.refresh() }
            c.pause(true); c.pause(false); c.suspend(true); c.suspend(false)
            pump(0.03)
            check("non_abc_idle_zero_focus_queries", e.reads == 0)
            check("non_abc_idle_zero_application_subscriptions", e.subscriptions == 0 && !e.observing)
            e.source = .abc; c.refresh(); pump(0.08)
            check("abc_restores_then_releases_observer", e.selections == 1 && !e.observing)
            let reads = e.reads, subscriptions = e.subscriptions
            for _ in 0..<1000 { c.refresh() }
            check("restored_idle_zero_additional_activity", e.reads == reads && e.subscriptions == subscriptions)
            e.source = .abc; c.refresh(); pump(0.04)
            e.focus = nil; c.refresh(); pump(0.02)
            e.focus = focus; c.refresh(); pump(0.04)
            check("return_same_field_yields", e.selections == 1)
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
            for _ in 0..<100 { c.refresh() }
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
        print(String(data: try JSONSerialization.data(withJSONObject: ["passed": true, "checks": checks,
            "scope": "asynchronous coordinator tests; synthetic environment, no system selection"], options: [.sortedKeys]), encoding: .utf8)!)
    }
}
