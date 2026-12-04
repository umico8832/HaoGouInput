import argparse
from contextlib import contextmanager
import json
import plistlib
import subprocess
import time
from unittest.mock import patch

import build_settings_ui
import project
from test_session import TestSession, sign


@contextmanager
def settings_library(session, semantic=False):
    library = session.settings / "Contents/Frameworks/HaoGouSettingsUI.dylib"
    parked = session.root / ("settings-ui-original-" + str(time.time_ns()) + ".dylib")
    library.rename(parked)
    try:
        if semantic:
            statistics = project.ROOT / "settings_ui_statistics.swift"
            combined = session.root / "settings-statistics-semantic.swift"
            # 同文件编译让探针覆盖 SwiftUI 私有组件，发行源码保持原样。
            combined.write_text(statistics.read_text() + "\n" + (project.ROOT / "settings_semantic_probe.swift").read_text())
            sources = [source for source in build_settings_ui.sources() if source != statistics] + [combined]
            with patch.object(build_settings_ui, "sources", return_value=sources):
                build_settings_ui.build(library.parent)
        sign(session.settings)
        sign(session.app)
        yield
    finally:
        disposable = session.root / ("settings-ui-probe-" + str(time.time_ns()) + ".dylib")
        if library.exists():
            library.rename(disposable)
        parked.rename(library)
        try:
            sign(session.settings)
            sign(session.app)
            subprocess.run(["codesign", "--verify", "--deep", "--strict", str(session.app)], check=True, capture_output=True)
        finally:
            if disposable.exists():
                subprocess.run(["trash", str(disposable)], check=True)


def launch_check(session, probe, suite, phase, environment, require_pass=True):
    path = session.root / (suite + "-" + phase + "-" + str(time.time_ns()) + ".json")
    env = {"HAOGOU_" + suite.upper() + "_REPORT": str(path), **environment}
    if env.get("HAOGOU_SEMANTIC_PROBE"):
        env["HAOGOU_SEMANTIC_REPORT"] = str(path)
    report = session.launch([path], probe=probe, preferences=True, environment=env)[0]
    if require_pass and not report.get("passed"):
        raise RuntimeError("Settings " + suite + " failed in " + phase + ": " + json.dumps(report, ensure_ascii=False))
    return report


def run(session=None, interface="both"):
    session = session or TestSession().prepare()
    if session.foreground:
        raise ValueError("Settings window regression requires a background HT session")
    session.check_isolation()
    probe = session.compile_probe("settings-window-probe.dylib", ["settings_window_probe.mm"], preferences=True)
    results = {}
    if interface in {"legacy", "both"}:
        for phase in ["window", "restart"]:
            env = {"HAOGOU_NEW_SETTINGS": "0", "SGOFF_SETTINGS_TAB": "1"}
            if phase == "restart":
                env["HAOGOU_WINDOW_RESTART"] = "1"
            results["legacy_" + phase] = launch_check(session, probe, "window", "legacy_" + phase, env)
    if interface in {"new", "both"}:
        preferences = session.profile / "LocalWindowPreferences.plist"
        preferences.write_bytes(plistlib.dumps({"pinned": True}))
        pinned = preferences.read_bytes()
        with settings_library(session, semantic=True):
            env = {"HAOGOU_NEW_SETTINGS": "1", "SGOFF_SETTINGS_TAB": "1",
                   "HAOGOU_SEMANTIC_PROBE": "1", "HAOGOU_SEED_PAGE": "about"}
            results["new_window"] = launch_check(session, probe, "window", "new_window", env)
            env.pop("HAOGOU_SEED_PAGE")
            env["HAOGOU_EXPECT_FRAME"] = results["new_window"]["saved_frame"]
            results["new_restart"] = launch_check(session, probe, "window", "new_restart", env)
            env["HAOGOU_SEED_OLD_FRAME"] = results["new_window"]["legacy_autosave_frame"]
            results["new_migrated_position"] = launch_check(session, probe, "window", "new_migrated_position", env)
        if preferences.read_bytes() != pinned:
            raise RuntimeError("New settings modified legacy window preferences")
        with settings_library(session):
            for phase in ["window", "restart"]:
                env = {"HAOGOU_NEW_SETTINGS": "1", "SGOFF_SETTINGS_TAB": "1"}
                if phase == "restart":
                    env["HAOGOU_WINDOW_RESTART"] = "1"
                results["fallback_" + phase] = launch_check(session, probe, "window", "fallback_" + phase, env)
    summary = {"passed": True, "level": "L1", "results": results, "session": str(session.root), "personal_data_used": False,
               "limitations": ["Hidden HT windows and semantic actions only; physical interaction is pending L2"]}
    (session.root / "settings-window-summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--session")
    parser.add_argument("--interface", choices=["legacy", "new", "both"], default="both")
    args = parser.parse_args()
    try:
        print(json.dumps(run(TestSession.load(args.session) if args.session else None, args.interface), ensure_ascii=False, indent=2))
    except subprocess.CalledProcessError as error:
        print(error.stderr.decode() if isinstance(error.stderr, bytes) else error.stderr)
        raise
