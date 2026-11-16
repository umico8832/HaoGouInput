import argparse
import json
import os
import re
import subprocess

import project
from test_session import TestSession, sign
from run_settings_ui_write_tests import run as run_writes
from run_settings_tables_tests import run as run_tables
from run_settings_window_tests import settings_library


def run_lifecycle(session):
    if session.foreground:
        raise ValueError("Lifecycle regression requires a background HT session")
    session.check_isolation()
    probe = session.compile_probe("settings-lifecycle-probe.dylib", ["settings_ui_bridge_probe.mm"], preferences=True)
    reports = {}
    with settings_library(session, semantic=True):
        for count in (0, 1100):
            seed = session.root / ("settings-lifecycle-seed-" + str(count) + ".json")
            seed.unlink(missing_ok=True)
            seeded = session.launch([seed], probe=probe, preferences=True, timeout=90, environment={
                "HAOGOU_LIFECYCLE": "1", "HAOGOU_LIFECYCLE_REPORT": str(seed), "HAOGOU_LIFECYCLE_SEED": str(count),
                "HAOGOU_SEED_PAGE": "about", "SGOFF_SETTINGS_TAB": "1",
            })[0]
            if not seeded.get("passed") or seeded.get("count") != count:
                raise RuntimeError("Native phrase fixture failed: " + str(seed))
            size = (session.profile / "sgim_phrases.bin").stat().st_size
            for startup, arguments in (("arguments", None), ("local_request", [])):
                name = str(count) + "-" + startup
                path = session.root / ("settings-lifecycle-" + name + ".json")
                path.unlink(missing_ok=True)
                report = session.launch([path], probe=probe, preferences=True, arguments=arguments, timeout=240, environment={
                    "HAOGOU_LIFECYCLE": "1", "HAOGOU_SEMANTIC_PROBE": "1", "HAOGOU_SEMANTIC_REPORT": str(path),
                    "HAOGOU_SEED_PAGE": "phrases" if count else "about", "SGOFF_SETTINGS_TAB": "1",
                    "HAOGOU_LIFECYCLE_EXPECT_PHRASES": str(count),
                    "HAOGOU_LIFECYCLE_FULL": "1" if not count and startup == "arguments" else "0",
                })[0]
                reports[name] = {**report, "report": str(path), "fixture_bytes": size}
                if not report.get("passed"):
                    raise RuntimeError("Settings lifecycle failed: " + str(path) + ": " + str(report.get("failure")))
    summary = {"passed": True, "level": "L1", "personal_data_used": False, "session": str(session.root),
               "results": reports, "limitations": ["Hidden HT windows and production callbacks; physical menu clicks and formal identity remain L2/L3 gaps"]}
    path = session.root / "settings-lifecycle-summary.json"
    path.write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    return {"passed": True, "level": "L1", "report": str(path), "scenarios": len(reports),
            "checks": sum(len(report.get("checks", [])) for report in reports.values())}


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
    for phase, flag in [("new_unset", None), ("legacy_zero", "0"), ("new_other", "true"), ("new", "1"), ("new_statistics_start", None), ("keyboard_regression", "1")]:
        path = session.root / ("settings-ui-bridge-" + phase + ".json")
        path.unlink(missing_ok=True)
        environment = {
            "HAOGOU_BRIDGE_REPORT": str(path), "HAOGOU_BRIDGE_ENTRIES": json.dumps(entries),
            "HAOGOU_EXPECT_NEW_SETTINGS": "0" if flag == "0" else "1",
            "SGOFF_SETTINGS_TAB": "0" if phase == "new_statistics_start" else "1",
        }
        if phase == "keyboard_regression":
            environment["HAOGOU_KEYBOARD_REGRESSION"] = "1"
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
    results["lifecycle"] = run_lifecycle(session)
    summary = {
        "passed": all(report.get("passed") for report in results.values()), "level": "L1",
        "session": str(session.root), "personal_data_used": False, "results": results,
        "limitations": ["Windows remain hidden by HT isolation", "Write comparison intercepts legacy sheet requests; lifecycle checks mandatory sheet requests and disk reload; actual foreground attachment uses --presentation"],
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
        "write_comparison": results["write_comparison"], "tables": results["tables"], "lifecycle": results["lifecycle"],
    }


def run_presentation():
    session = TestSession(foreground=True).prepare()
    probe = session.compile_probe("settings-lifecycle-probe.dylib", ["settings_ui_bridge_probe.mm"], preferences=True)
    with settings_library(session, semantic=True):
        seed = session.root / "settings-presentation-seed.json"
        seeded = session.launch([seed], probe=probe, preferences=True, environment={
            "HAOGOU_LIFECYCLE": "1", "HAOGOU_TEST_QUIET_STARTUP": "1", "HAOGOU_LIFECYCLE_SEED": "2",
            "HAOGOU_LIFECYCLE_REPORT": str(seed), "SGOFF_SETTINGS_TAB": "1",
        })[0]
        if not seeded.get("passed"):
            raise RuntimeError("Presentation fixture failed: " + str(seed))
        path = session.root / "settings-sheet-presentation.json"
        report = session.launch([path], probe=probe, preferences=True, timeout=90, environment={
            "HAOGOU_LIFECYCLE": "1", "HAOGOU_LIFECYCLE_FOREGROUND": "1", "HAOGOU_LIFECYCLE_PRESENT": "all",
            "HAOGOU_SEMANTIC_PROBE": "1", "HAOGOU_SEMANTIC_REPORT": str(path), "HAOGOU_SEED_PAGE": "about",
            "SGOFF_SETTINGS_TAB": "1",
        })[0]
        if not report.get("passed"):
            raise RuntimeError("HT sheet presentation failed: " + str(path) + ": " + str(report.get("failure")))
    return {"passed": True, "session": str(session.root), "report": str(path), "scope": "foreground sheet attachment; callback-driven controls, no physical menu clicks", "presentations": report["presentations"]}


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--session")
    parser.add_argument("--lifecycle-only", action="store_true")
    parser.add_argument("--presentation", action="store_true")
    args = parser.parse_args()
    if args.presentation:
        result = run_presentation()
    else:
        session = TestSession.load(args.session) if args.session else None
        result = run_lifecycle(session or TestSession().prepare()) if args.lifecycle_only else run(session)
    print(json.dumps(result, ensure_ascii=False, indent=2))
