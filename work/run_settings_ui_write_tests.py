"""回放合成设置，通过隔离输入进程核对原控件与桥接的持久化和通知。"""
import json
import hashlib
import os
import subprocess
import time

from test_session import stop_process


def compact_report(report):
    for row in report["rows"]:
        for name, value in row["disk"].items():
            if name in {"UserPreferences.plist", "LocalInputStatistics.plist"}:
                continue
            if isinstance(value, dict) and set(value) == {"content_sha256"}:
                continue
            # Native bundled lookup tables are large and unchanged by these settings.
            data = json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()
            row["disk"][name] = {"content_sha256": hashlib.sha256(data).hexdigest()}
    return report


def run(session, entries):
    if session.foreground:
        raise ValueError("Settings write comparison requires a background HT session")
    session.validate()
    probe = session.compile_probe("settings-ui-write-probe.dylib", ["settings_ui_write_probe.mm"], preferences=True)
    receiver = session.compile_probe("settings-ui-write-receiver.dylib", ["settings_ui_write_receiver.mm"])
    baseline = {path.name: path.read_bytes() for path in session.profile.glob("*.plist")}
    reports = {}
    for mode in ("legacy", "bridge"):
        for path in session.profile.glob("*.plist"):
            if path.name not in baseline:
                path.unlink()
        for name, data in baseline.items():
            (session.profile / name).write_bytes(data)
        path = session.root / ("settings-write-" + mode + ".json")
        ack = session.root / "settings-write-ack.json"
        ready = session.root / "settings-write.ready"
        for generated in (path, ack, ready):
            generated.unlink(missing_ok=True)
        environment = {
            "HAOGOU_WRITE_BARRIER": session.source_id + ".settingsWriteBarrier",
            "HAOGOU_WRITE_ACK": str(ack), "HAOGOU_WRITE_READY": str(ready),
            "HAOGOU_WRITE_NOTIFICATIONS": json.dumps([
                "k" + session.namespace + "NotifySetPreferences",
                "k" + session.namespace + "NotifyPreferenceStatusBarChange",
                session.source_id + ".customPhrasesChanged",
            ]),
        }
        session.lease()
        env = dict(os.environ, **environment, DYLD_INSERT_LIBRARIES=str(receiver))
        with (session.root / ("settings-write-input-" + mode + ".log")).open("wb") as log:
            process = subprocess.Popen([str(session.app / "Contents/MacOS/HaoGouInput")], env=env,
                                       stdout=log, stderr=log, start_new_session=True)
            try:
                deadline = time.monotonic() + 15
                while not ready.exists():
                    if process.poll() is not None or time.monotonic() > deadline:
                        raise RuntimeError("Isolated settings notification receiver did not start")
                    time.sleep(.05)
                reports[mode] = compact_report(session.launch([path], probe=probe, preferences=True, timeout=120, environment={
                    **environment, "HAOGOU_WRITE_MODE": mode, "HAOGOU_WRITE_REPORT": str(path),
                    "HAOGOU_NEW_SETTINGS": "1" if mode == "bridge" else "0",
                    "HAOGOU_BRIDGE_ENTRIES": json.dumps(entries), "SGOFF_SETTINGS_TAB": "1",
                })[0])
                path.write_text(json.dumps(reports[mode], ensure_ascii=False, indent=2) + "\n")
            finally:
                stop_process(process)
        if not reports[mode].get("passed"):
            raise RuntimeError("Settings write replay failed: " + str(path) + ": " + reports[mode].get("error", "unknown"))
    return compare_reports(session, entries, reports)


def compare_reports(session, entries, reports):
    reports = {mode: compact_report(report) for mode, report in reports.items()}
    failures = []
    old, new = reports["legacy"], reports["bridge"]
    expected_keys = {entry["key"] for entry in entries}
    for mode, report in reports.items():
        covered = {row["key"] for row in report["rows"] if not row.get("blocked") and row["actions"]}
        if covered != expected_keys:
            failures.append({"stage": "coverage", "mode": mode, "missing": sorted(expected_keys - covered)})
    if old["initial"] != new["initial"]:
        failures.append({"stage": "initial", "keys": [key for key in old["initial"] if old["initial"][key] != new["initial"].get(key)]})
    if len(old["rows"]) != len(new["rows"]):
        failures.append({"stage": "step_count", "legacy": len(old["rows"]), "bridge": len(new["rows"])})
    for report in reports.values():
        for row in report["rows"]:
            statistics = row["disk"].get("LocalInputStatistics.plist", {})
            statistics.pop("updated", None)
    for index, (left, right) in enumerate(zip(old["rows"], new["rows"])):
        differences = [field for field in ("key", "value", "title", "enabled_before", "disk", "notifications", "received", "opened", "state_changes", "own_state")
                       if left.get(field) != right.get(field)]
        # The sender's native ancestors differ between the toolbar page and the SwiftUI host.
        def actions(row):
            return [{k: v for k, v in action.items() if k != "ancestors"} for action in row["actions"]]
        if actions(left) != actions(right):
            differences.append("actions")
        for mode, row in (("legacy", left), ("bridge", right)):
            expected = []
            persisted = {}
            for note in row["notifications"]:
                name = note["name"]
                if name == "kSogouNotifiyToSogouInputAbbrChange":
                    name = session.source_id + ".customPhrasesChanged"
                expected.append({"name": name, "object": note["object"], "userInfo": note["userInfo"]})
                if name == "k" + session.namespace + "NotifySetPreferences":
                    persisted.update(note["userInfo"])
            # This native message changes the controller mode without storing a preference.
            persisted.pop("enModeToSogouInputController", None)
            stored = row["disk"].get("UserPreferences.plist", {})
            if any(stored.get(key) != value for key, value in persisted.items()):
                differences.append(mode + "_payload_not_persisted")
            if row["received"] != expected:
                differences.append(mode + "_delivery")
            if not row.get("blocked") and not row["actions"]:
                differences.append(mode + "_missing_native_action")
            if row.get("blocked") and (row["actions"] or row["notifications"] or row["state_changes"]):
                differences.append(mode + "_disabled_control_changed")
        if differences:
            failures.append({"index": index, "key": left["key"], "value": left["value"], "differences": differences})
    summary = {"passed": not failures, "level": "L1", "settings": len(entries), "steps": len(old["rows"]),
               "personal_data_used": False, "failures": failures, "reports": {mode: str(session.root / ("settings-write-" + mode + ".json")) for mode in reports},
               "ignored_volatile_fields": ["LocalInputStatistics.plist.updated"],
               "runtime_only_messages": ["enModeToSogouInputController"],
               "limitations": ["Native sheet presentation requests are intercepted to keep windows hidden"]}
    path = session.root / "settings-write-comparison.json"
    path.write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    if failures:
        raise RuntimeError("Settings write comparison failed: " + str(path))
    return summary
