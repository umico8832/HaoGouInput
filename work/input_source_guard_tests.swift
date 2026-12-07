import Foundation

@main
enum GuardPolicyTests {
    static func main() throws {
        let app = "dev.haogou.fixture"
        let focus = GuardFocus(processID: 123, applicationID: app, token: 1, kind: .editable)
        let next = GuardFocus(processID: 123, applicationID: app, token: 2, kind: .editable)
        let configuration = InputSourceGuardConfiguration(schema: 2, enabled: true, excluded: ["dev.other.app"])
        var checks: [String: Bool] = [:]
        func check(_ name: String, _ passed: Bool) {
            precondition(passed, name)
            checks[name] = passed
        }
        var policy = InputSourceGuardPolicy()
        policy.updateFocus(focus)
        check("disabled_never_selects", policy.observe(.abc, abcOrigin: focus, targetAvailable: true) == nil)
        try policy.configure(configuration)
        policy.updateFocus(focus)
        check("target_unchanged", policy.observe(.target, abcOrigin: focus, targetAvailable: true) == nil)
        check("other_input_methods_unchanged", policy.observe(.other, abcOrigin: focus, targetAvailable: true) == nil)
        let request = policy.observe(.abc, abcOrigin: focus, targetAvailable: true)!
        check("ordinary_application_abc_can_restore", policy.permits(request, freshFocus: focus, source: .abc))
        check("duplicate_events_do_not_retry", policy.observe(.abc, abcOrigin: focus, targetAvailable: true) == nil)
        check("duplicate_events_keep_pending_request", policy.permits(request, freshFocus: focus, source: .abc))
        policy.completed(request, selected: true)
        check("switch_back_yields", policy.observe(.abc, abcOrigin: focus, targetAvailable: true) == nil && policy.state == .yielded)
        policy.updateFocus(next)
        let second = policy.observe(.abc, abcOrigin: focus, targetAvailable: true)!
        check("new_focus_allows_one_attempt", policy.permits(second, freshFocus: next, source: .abc))
        check("old_focus_result_rejected", !policy.permits(request, freshFocus: focus, source: .abc))
        check("focus_changed_before_select_rejected", !policy.permits(second, freshFocus: focus, source: .abc))
        check("manual_source_change_cancels_effect", !policy.permits(second, freshFocus: next, source: .other))
        policy.completed(second, selected: false)
        check("failed_selection_does_not_retry", policy.observe(.abc, abcOrigin: focus, targetAvailable: true) == nil)
        policy.updateFocus(nil)
        policy.updateFocus(next)
        check("transient_unknown_does_not_reset_same_origin_yield", policy.observe(.abc, abcOrigin: next, targetAvailable: true) == nil)
        policy.updateFocus(focus)
        check("return_to_earlier_field_yields", policy.observe(.abc, abcOrigin: focus, targetAvailable: true) == nil)
        policy.updateFocus(GuardFocus(processID: 123, applicationID: app, token: 3, kind: .editable))
        let third = policy.observe(.abc, abcOrigin: focus, targetAvailable: true)!
        try policy.configure(.disabled)
        check("disable_cancels_pending", !policy.permits(third, freshFocus: focus, source: .abc))
        try policy.configure(configuration)
        policy.updateFocus(focus)
        let beforePause = policy.observe(.abc, abcOrigin: focus, targetAvailable: true)!
        policy.setPaused(true)
        check("pause_cancels_pending", !policy.permits(beforePause, freshFocus: focus, source: .abc))
        policy.setPaused(false)
        let beforeSleep = policy.observe(.abc, abcOrigin: focus, targetAvailable: true)!
        policy.setSuspended(true)
        check("sleep_cancels_pending", !policy.permits(beforeSleep, freshFocus: focus, source: .abc))
        policy.setSuspended(false)
        check("wake_requires_fresh_focus", policy.observe(.abc, abcOrigin: focus, targetAvailable: true) == nil)
        for kind in [GuardFocus.Kind.restricted, .unknown] {
            policy.updateFocus(GuardFocus(processID: 123, applicationID: app, token: 1, kind: kind))
            check("focus_\(kind)_does_not_select", policy.observe(.abc, abcOrigin: focus, targetAvailable: true) == nil)
        }
        policy.updateFocus(GuardFocus(processID: 123, applicationID: "dev.other.app", token: 1, kind: .editable))
        check("excluded_application_does_not_select", policy.observe(.abc, abcOrigin: focus, targetAvailable: true) == nil)
        policy.updateFocus(focus)
        check("missing_target_does_not_select", policy.observe(.abc, abcOrigin: focus, targetAvailable: false) == nil)
        policy.updateFocus(GuardFocus(processID: -1, applicationID: app, token: 1, kind: .editable))
        check("invalid_process_does_not_select", policy.observe(.abc, abcOrigin: focus, targetAvailable: true) == nil)
        let encoded = try JSONEncoder().encode(configuration)
        check("configuration_round_trip", try InputSourceGuardConfiguration.decode(encoded) == configuration)
        check("empty_exclusions_can_enable", try InputSourceGuardConfiguration(schema: 2, enabled: true, excluded: []).validated().enabled)
        let legacy = Data(#"{"schema":1,"enabled":true,"applications":["dev.old.app"],"source":"dev.old.source"}"#.utf8)
        check("schema_1_reads_disabled_empty_exclusions", try InputSourceGuardConfiguration.decode(legacy) == .disabled)
        let malformed = [
            #"{}"#, #"{"schema":2,"enabled":1,"excluded":[]}"#,
            #"{"schema":3,"enabled":true,"excluded":[]}"#,
            #"{"schema":2,"enabled":true,"excluded":["../escape"]}"#,
            #"{"schema":2,"enabled":true,"excluded":["dev.a","dev.a"]}"#,
            #"{"schema":2,"enabled":true,"excluded":[],"target":"other"}"#,
            #"{"schema":true,"enabled":true,"excluded":[]}"#
        ]
        for (index, json) in malformed.enumerated() {
            do {
                _ = try InputSourceGuardConfiguration.decode(Data(json.utf8))
                check("invalid_config_\(index)_rejected", false)
            } catch { check("invalid_config_\(index)_rejected", true) }
        }
        var window = InputSourceGuardPolicy()
        try window.configure(configuration)
        window.updateFocus(focus)
        let first = window.observe(.abc, abcOrigin: focus, targetAvailable: true, now: 100)!
        window.completed(first, selected: true)
        check("same_field_yields_inside_window", window.observe(.abc, abcOrigin: focus, targetAvailable: true, now: 114) == nil &&
              window.state == .yielded && window.decline == .recentlyAttempted)
        let again = window.observe(.abc, abcOrigin: focus, targetAvailable: true, now: 100 + InputSourceGuardPolicy.yieldWindow)
        check("same_field_restores_again_after_window", again.map { window.permits($0, freshFocus: focus, source: .abc) } == true)
        window.completed(again!, selected: false)
        check("failed_selection_yields_inside_window", window.observe(.abc, abcOrigin: focus, targetAvailable: true, now: 120) == nil)
        check("failed_selection_retries_after_window", window.observe(.abc, abcOrigin: focus, targetAvailable: true, now: 131) != nil)
        window.updateFocus(next)
        check("missing_target_records_decline", window.observe(.abc, abcOrigin: focus, targetAvailable: false, now: 140) == nil &&
              window.decline == .targetUnavailable)
        let password = GuardFocus(processID: 123, applicationID: app, token: 3, kind: .restricted)
        let otherApp = GuardFocus(processID: 456, applicationID: "dev.other.app", token: 1, kind: .editable)
        for (name, origin) in [("other_field", next), ("password", password), ("other_app", otherApp), ("unknown", nil)] {
            var returning = InputSourceGuardPolicy()
            try returning.configure(configuration)
            returning.updateFocus(focus)
            let initial = returning.observe(.abc, abcOrigin: focus, targetAvailable: true, now: 100)!
            returning.completed(initial, selected: true)
            returning.updateFocus(nil)
            returning.updateFocus(origin)
            returning.updateFocus(focus)
            check(name + "_origin_allows_recent_field", returning.observe(.abc, abcOrigin: origin, targetAvailable: true, now: 101) != nil)
        }
        var budget = InputSourceGuardPolicy()
        try budget.configure(configuration)
        var issued = 0
        for index in 0..<100 {
            let field = GuardFocus(processID: 123, applicationID: app, token: UInt64(index), kind: .editable)
            budget.updateFocus(field)
            if let request = budget.observe(.abc, abcOrigin: nil, targetAvailable: true, now: 10) {
                issued += 1
                budget.completed(request, selected: false)
            }
        }
        check("unstable_focus_is_rate_limited", issued == 3 && budget.decline == .rateLimited)
        budget.updateFocus(GuardFocus(processID: 123, applicationID: app, token: 101, kind: .editable))
        check("budget_recovers_on_later_new_focus", budget.observe(.abc, abcOrigin: nil, targetAvailable: true, now: 13) != nil)
        for index in 0..<10_000 {
            policy.updateFocus(index % 2 == 0 ? focus : next)
            if let r = policy.observe(.abc, abcOrigin: focus, targetAvailable: true) {
                policy.updateFocus(nil)
                check("rapid_focus_stale_request_rejected", !policy.permits(r, freshFocus: r.focus, source: .abc))
            }
        }
        let output: [String: Any] = ["passed": true, "checks": checks, "rapid_focus_changes": 10_000,
                                    "scope": "policy tests with synthetic events; no system input source selection"]
        print(String(data: try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys]), encoding: .utf8)!)
    }
}
