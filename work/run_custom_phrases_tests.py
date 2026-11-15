import json
import argparse
import os
import plistlib
import subprocess
import time

import project
from test_session import TestSession, stop_process


def run(session=None, use_table=False):
    session = session or TestSession().prepare()
    if session.foreground:
        raise ValueError("Custom phrase regression requires a background test session")
    preferences = session.profile / "UserPreferences.plist"
    values = plistlib.loads(preferences.read_bytes())
    values.update(keyEnableUserPhrase="1", keyEnableSystemUserPhrase="0")
    preferences.write_bytes(plistlib.dumps(values))
    session.check_isolation()
    main = session.compile_probe("custom-phrases-main.dylib", ["custom_phrases_probe.mm"])
    prefs = session.compile_probe("custom-phrases-settings.dylib", ["custom_phrases_probe.mm"], preferences=True)
    notification = session.source_id + ".customPhrasesChanged"
    results = {}
    status_probe = session.compile_probe("phrase-status-probe.dylib", ["phrase_status_probe.mm"], preferences=True)
    status_path = session.root / "phrase-status.json"
    results["status"] = session.launch([status_path], probe=status_probe, preferences=True,
        environment={"HAOGOU_PHRASE_STATUS_REPORT": str(status_path), "HAOGOU_STATUS_SOURCE": session.source_id,
                     "SGOFF_SETTINGS_TAB": "1"})[0]
    if not results["status"].get("passed"):
        raise RuntimeError("Phrase status interface failed")

    def phase(name, settings=False):
        path = session.root / (name + "-phrases.json")
        value = session.launch([path], probe=prefs if settings else main, preferences=settings,
            environment={"HAOGOU_PHRASE_PHASE": name, "HAOGOU_PHRASE_REPORT": str(path),
                         "HAOGOU_PHRASE_NOTIFICATION": notification, "SGOFF_SETTINGS_TAB": "1",
                         "HAOGOU_PHRASE_TABLE": "1" if use_table else "0"})[0]
        if not value.get("passed"):
            raise RuntimeError("Custom phrases failed: " + json.dumps(value, ensure_ascii=False))
        results[name] = value

    watch = session.root / "watch-phrases.json"
    ready = watch.with_name(watch.name + ".ready")
    environment = dict(os.environ, DYLD_INSERT_LIBRARIES=str(main), HAOGOU_PHRASE_PHASE="watch",
                       HAOGOU_PHRASE_REPORT=str(watch), HAOGOU_PHRASE_NOTIFICATION=notification)
    with (session.root / "phrase-watch.log").open("wb") as log:
        process = subprocess.Popen([str(session.app / "Contents/MacOS/HaoGouInput")], env=environment,
                                   stdout=log, stderr=log, start_new_session=True)
        try:
            deadline = time.monotonic() + 22
            while not ready.exists():
                if process.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError("Phrase watcher failed to start")
                time.sleep(.1)
            phase("write", True)
            if use_table:
                phase("read-table-seed")
            while not watch.exists():
                if process.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError("Phrase update did not reach the isolated input process")
                time.sleep(.1)
            results["watch"] = json.loads(watch.read_text())
            if not results["watch"]["passed"]:
                raise RuntimeError("Saved phrase did not become a candidate in the running process")
        finally:
            stop_process(process)
    startup = session.compile_probe("phrase-startup-probe.dylib", ["phrase_startup_probe.mm"], preferences=True)
    for name, tab, arguments, scenario in [
        ("cold-common-noargs", "1", [], "cold-open"),
        ("cold-statistics-noargs", "0", [], "cold-open"),
        ("cold-common-arguments", "1", None, "cold-open"),
        ("initialization-retry", "1", [], "init-retry"),
        ("cold-numeric-noargs", "1", [], "expect-numeric"),
    ]:
        path = session.root / (name + "-phrases.json")
        value = session.launch([path], probe=startup, preferences=True, arguments=arguments, environment={
            "HAOGOU_PHRASE_REPORT": str(path), "HAOGOU_STATUS_SOURCE": session.source_id,
            "HAOGOU_PHRASE_INITIAL_TAB": tab, "HAOGOU_PHRASE_STARTUP_PHASE": scenario,
        })[0]
        if not value.get("passed"):
            raise RuntimeError("Phrase startup failed: " + json.dumps(value, ensure_ascii=False))
        results[name] = value
    phase("read-startup-numeric")
    for name, settings in [("edit", True), ("read-enabled", False), ("failure", True), ("read-retried", False),
                           ("disable", True), ("read-disabled", False), ("enable", True),
                           ("read-reenabled", False), ("delete", True), ("read-deleted", False)]:
        phase(name, settings)
    result = {"passed": True, "editor": "table" if use_table else "native", "results": results, "session": str(session.root),
              "personal_data_used": False, "system_keyboard_events": False}
    (session.root / "custom-phrases-summary.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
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
