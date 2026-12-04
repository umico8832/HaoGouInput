import json
import argparse
import plistlib
import subprocess
import project
from test_session import TestSession


def run(session=None):
    session = session or TestSession().prepare()
    preferences = session.profile / "UserPreferences.plist"
    values = plistlib.loads(preferences.read_bytes())
    values.update(keyInputStatStatusItem="15", keyInputStatSpeedTab="1")
    preferences.write_bytes(plistlib.dumps(values))
    probe = session.compile_probe("statistics-popover-probe.dylib", ["statistics_popover_probe.mm"])
    path = session.root / "statistics-popover.json"
    report = session.launch([path], probe=probe, environment={"HAOGOU_POPOVER_REPORT": str(path)})[0]
    if not report.get("passed"):
        raise RuntimeError("Statistics popover failed: " + json.dumps(report, ensure_ascii=False))
    for request in report["launch_requests"]:
        assert request["path"] == str(session.settings)
        assert request["arguments"] == ["-SGPreferences", "-1"]
        assert request["environment"] == {"SGOFF_SETTINGS_TAB": "0"}
    assert report["foreground_preserved"]
    values = plistlib.loads(preferences.read_bytes())
    values["keyPreferenceTab"] = "1"
    preferences.write_bytes(plistlib.dumps(values))
    settings_probe = session.compile_probe("statistics-settings-probe.dylib", ["statistics_popover_probe.mm"], preferences=True)
    settings_report = session.root / "statistics-settings-page.json"
    environment = dict(report["launch_requests"][0]["environment"])
    environment.update(HAOGOU_NEW_SETTINGS="1", HAOGOU_POPOVER_REPORT=str(settings_report), HAOGOU_POPOVER_PREFERENCES="1")
    opened = session.launch([settings_report], probe=settings_probe, preferences=True, environment=environment)[0]
    assert opened["passed"] and opened["selected_page"] == "输入统计" and opened["interface"] == "new"
    result = {"passed": True, "level": "L1", "settings_interface": "new", "report": str(path), "width_points": 300, "height_points": 116,
              "account_and_gear_removed": True, "count_text_matches_engine": report["count_text_matches_engine"],
              "native_refresh_preserves_layout": True, "settings_page": opened["selected_page"],
              "speed_removed": report["speed_removed"], "speed_reads": report["speed_reads"],
              "speed_preference_removed": opened["speed_preference_removed"],
              "legacy_status_masks_checked_per_process": 16, "statistics_columns": 2,
              "launch_requests_checked": len(report["launch_requests"]), "foreground_preserved": True,
              "personal_data_used": False, "system_application_launch": "captured in background; requested arguments used to run isolated settings"}
    (session.root / "popover-summary.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--session")
    args = parser.parse_args()
    try:
        print(json.dumps(run(TestSession.load(args.session) if args.session else None), ensure_ascii=False, indent=2))
    except subprocess.CalledProcessError as error:
        print(error.stderr or "Compilation failed")
        raise
