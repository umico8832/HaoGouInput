import argparse
import json
import os
import re
import subprocess

import project
from test_session import TestSession, sign
from run_settings_ui_write_tests import run as run_writes
from run_settings_tables_tests import run as run_tables


def run(session=None):
    session = session or TestSession().prepare()
    if session.foreground:
        raise ValueError("Settings bridge checks require a background HT session")
    session.check_isolation()
    entries = [dict(key=key, owner=owner, ivar=ivar) for key, owner, ivar in re.findall(
        r'\{"([^"]+)",(Common|KeyPress|Advance),"([^"]+)"\}',
        (project.ROOT / "settings_ui_bridge.mm").read_text())]
    probe = session.compile_probe("settings-ui-bridge-probe.dylib", ["settings_ui_bridge_probe.mm"], preferences=True)
    results = {}
    for phase, flag in [("new_unset", None), ("legacy_zero", "0"), ("new_other", "true"), ("new", "1"), ("new_statistics_start", None)]:
        path = session.root / ("settings-ui-bridge-" + phase + ".json")
        path.unlink(missing_ok=True)
        environment = {
            "HAOGOU_BRIDGE_REPORT": str(path), "HAOGOU_BRIDGE_ENTRIES": json.dumps(entries),
            "HAOGOU_EXPECT_NEW_SETTINGS": "0" if flag == "0" else "1",
            "SGOFF_SETTINGS_TAB": "0" if phase == "new_statistics_start" else "1",
        }
        # An unset flag must stay unset even when the invoking shell enables it.
        previous = os.environ.pop("HAOGOU_NEW_SETTINGS", None)
        try:
            if flag is not None:
                environment["HAOGOU_NEW_SETTINGS"] = flag
            report = session.launch([path], probe=probe, preferences=True, environment=environment)[0]
        finally:
            if previous is not None:
                os.environ["HAOGOU_NEW_SETTINGS"] = previous
        results[phase] = report
        if not report.get("passed"):
            raise RuntimeError("Settings UI bridge check failed in " + phase + ": " + str(path))
    frameworks = session.settings / "Contents/Frameworks"
    library = frameworks / "HaoGouSettingsUI.dylib"
    parked = session.root / library.name
    library.rename(parked)
    try:
        sign(session.settings)
        sign(session.app)
        path = session.root / "settings-ui-bridge-fallback.json"
        path.unlink(missing_ok=True)
        results["missing_library_fallback"] = session.launch([path], probe=probe, preferences=True, environment={
            "HAOGOU_NEW_SETTINGS": "1", "HAOGOU_EXPECT_NEW_SETTINGS": "0",
            "HAOGOU_BRIDGE_REPORT": str(path), "HAOGOU_BRIDGE_ENTRIES": json.dumps(entries),
        })[0]
    finally:
        parked.rename(library)
        sign(session.settings)
        sign(session.app)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(session.app)], check=True)
    results["write_comparison"] = run_writes(session, entries)
    for phase, flag in (("legacy_saved", "0"), ("new_saved", "1")):
        path = session.root / ("settings-ui-bridge-" + phase + ".json")
        path.unlink(missing_ok=True)
        results[phase] = session.launch([path], probe=probe, preferences=True, environment={
            "HAOGOU_NEW_SETTINGS": flag, "HAOGOU_EXPECT_NEW_SETTINGS": flag,
            "HAOGOU_BRIDGE_REPORT": str(path), "HAOGOU_BRIDGE_ENTRIES": json.dumps(entries),
            "SGOFF_SETTINGS_TAB": "1",
        })[0]
        if not results[phase].get("passed"):
            raise RuntimeError("Saved settings readback failed: " + str(path))
    if results["legacy_saved"]["settings"] != results["new_saved"]["settings"]:
        raise RuntimeError("Saved native and bridge settings readbacks differ")
    results["tables"] = run_tables(session)
    summary = {
        "passed": all(report.get("passed") for report in results.values()), "level": "L1",
        "session": str(session.root), "personal_data_used": False, "results": results,
        "limitations": ["Windows remain hidden by HT isolation", "Native sheet presentation requests are intercepted; foreground presentation is pending"],
    }
    path = session.root / "settings-ui-bridge-summary.json"
    path.write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    if not summary["passed"]:
        raise RuntimeError("Settings UI bridge check failed: " + str(path))
    states = results["new"]["settings"]
    return {
        "passed": True, "level": "L1", "session": str(session.root), "report": str(path),
        "available": [state["key"] for state in states if state["available"]],
        "unavailable": [state["key"] for state in states if not state["available"]],
        "disabled": [state["key"] for state in states if state["available"] and not state["enabled"]],
        "write_comparison": results["write_comparison"], "tables": results["tables"],
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--session")
    args = parser.parse_args()
    print(json.dumps(run(TestSession.load(args.session) if args.session else None), ensure_ascii=False, indent=2))
