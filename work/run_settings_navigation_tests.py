import argparse
import json
import time

from test_session import TestSession
from run_settings_window_tests import launch_check, settings_library


def run(session=None, interface="both"):
    session = session or TestSession().prepare()
    if session.foreground:
        raise ValueError("Settings navigation regression requires a background test session")
    session.check_isolation()
    probe = session.compile_probe("settings-navigation-probe.dylib", ["settings_navigation_probe.mm"], preferences=True)
    results = {}
    if interface in {"legacy", "both"}:
        for phase, initial in [("statistics_start", "0"), ("common_start", "1")]:
            results["legacy_" + phase] = launch_check(session, probe, "navigation", "legacy_" + phase, {
                "HAOGOU_NEW_SETTINGS": "0", "SGOFF_SETTINGS_TAB": initial,
            })
    if interface in {"new", "both"}:
        request_probe = session.compile_probe("settings-statistics-request-probe.dylib", ["settings_statistics_request_probe.mm"])
        request_path = session.root / ("settings-statistics-request-" + str(time.time_ns()) + ".json")
        request = session.launch([request_path], probe=request_probe, environment={
            "HAOGOU_NEW_SETTINGS": "1", "HAOGOU_STATISTICS_REQUEST_REPORT": str(request_path),
        })[0]
        if not request.get("passed"):
            raise RuntimeError("Statistics popover request failed: " + json.dumps(request, ensure_ascii=False))
        launch = request["launch"]
        if (launch["path"] != str(session.settings) or launch["arguments"] != ["-SGPreferences", "-1"]
                or launch["environment"] != {"SGOFF_SETTINGS_TAB": "0"}
                or request["notification"]["name"] != session.prefix + ".openLocalPreferences"
                or request["notification"]["userInfo"].get("tab") != 0
                or request["notification"]["userInfo"].get("target") != session.settings_id):
            raise RuntimeError("Statistics popover request differs from the isolated navigation contract")
        results["statistics_popover_request"] = request
        with settings_library(session, semantic=True):
            for phase, initial in [("statistics_start", launch["environment"]["SGOFF_SETTINGS_TAB"]), ("saved_page_start", "1")]:
                results["new_" + phase] = launch_check(session, probe, "navigation", "new_" + phase, {
                    "HAOGOU_NEW_SETTINGS": "1", "HAOGOU_SEMANTIC_PROBE": "1",
                    "HAOGOU_SEED_PAGE": "about", "SGOFF_SETTINGS_TAB": initial,
                }, require_pass=False)
        with settings_library(session):
            for phase, initial in [("statistics_start", "0"), ("common_start", "1")]:
                results["fallback_" + phase] = launch_check(session, probe, "navigation", "fallback_" + phase, {
                    "HAOGOU_NEW_SETTINGS": "1", "SGOFF_SETTINGS_TAB": initial,
                })
    summary = {"passed": all(report.get("passed") for report in results.values()), "level": "L1", "results": results, "session": str(session.root), "personal_data_used": False,
               "interaction": "background sidebar outline selection, search target/action, production search-result callback and captured popover launch/notification contract; legacy toolbar actions",
               "limitations": ["Physical mouse/keyboard and SwiftUI search-button accessibility are pending L2"]}
    (session.root / "settings-navigation-summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    if not summary["passed"]:
        failures = {phase: report.get("failures", report.get("failure")) for phase, report in results.items() if not report.get("passed")}
        raise RuntimeError("Settings navigation failed: " + json.dumps(failures, ensure_ascii=False) + "; report: " + str(session.root / "settings-navigation-summary.json"))
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--session")
    parser.add_argument("--interface", choices=["legacy", "new", "both"], default="both")
    args = parser.parse_args()
    print(json.dumps(run(TestSession.load(args.session) if args.session else None, args.interface), ensure_ascii=False, indent=2))
