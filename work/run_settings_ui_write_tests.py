"""回放合成设置，通过隔离输入进程核对原控件与桥接的持久化和通知。"""
import json
import hashlib
import os
import plistlib
import subprocess
import time

from test_session import stop_process


# 这些存储键独立于 Entries，防止新旧对照同时沿用错误的接线。
EXPECTED_WRITES = {
    "default.language": "keyDefaultCnEn", "default.script": "keyDefaultJianFan", "default.width": "keyDefaultShape",
    "menubar.statusIcon": "keyStatusItem", "menubar.countIcon": "keyInputStatStatusItem",
    "menubar.total": "keyInputStatStatusItem", "menubar.today": "keyInputStatStatusItem",
    "notice.style": "keyGrowlSwitch", "desktop.bar": "keyStatusBarShow", "desktop.opacity": "keyStatusBarAlpha",
    "pinyin.mode": "pinYinMode", "pinyin.shuangpinWithQuanpin": "spUseQuanPin", "pinyin.superJianpin": "keySuperJP",
    "fuzzy.enabled": "keyEnableFuzzyCode", "smart.context": "keyEnableContextAware",
    "smart.frequency": "keyEnableLearnFrequency", "smart.composite": "keyEnableCompositeWord",
    "smart.split": "keyEnableSplitInput", "smart.vmode": "keyEnableVMode", "smart.tabFilter": "keyEnableTableFilter",
    "smart.newWord": "keyEnableLearnNewWord", "punct.smartNumber": "keySmartChangePunctuation",
    "symbol.enabled": "keyEnableSymbolSubsitute", "format.autoSpace": "keyAutoSpaces",
    "key.language": "keyEnCnSwitch", "key.script": "keyJianFanSwitch", "key.width": "keyQuanBanSwitch",
    "key.punctuation": "keyTempCnEnSymbolSwitch", "key.english": "keyEnglishInputSwitch",
    "key.quickCandidate": "keyQuickCandiSwitch", "keyboard.layout": "keyboardSelected",
    "apps.englishPunctuation": "keyCnUseCnSymbol", "apps.hideInline": "keyHideInline",
    "apps.autoEnglish": "keyAutoEngMode", "apps.browserEnglish": "keyAddressInBrower",
    "phrase.enabled": "keyEnableUserPhrase", "phrase.builtin": "keyEnableSystemUserPhrase",
    "english.space": "keyInsertWordSpaceEIM",
    **{key: "keyPressValue" for key in ("page.comma", "page.minus", "page.bracket", "page.tab", "page.arrows")},
}
EXPECTED_BITS = {"menubar.countIcon": 8, "menubar.total": 4, "menubar.today": 2,
                 "page.comma": 4, "page.minus": 2, "page.bracket": 1, "page.tab": 8, "page.arrows": 16}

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
    preferences = plistlib.loads(baseline["UserPreferences.plist"])
    # 原生运行态归零可能晚于配置快照；两条对照链从同一个明确的缺省值开始。
    preferences.setdefault("enModeToSogouInputController", "0")
    baseline["UserPreferences.plist"] = plistlib.dumps(preferences)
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
                reports[mode] = compact_report(session.launch([path], probe=probe, preferences=True, timeout=300, environment={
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
        differences = [field for field in ("key", "value", "title", "filtered_keyboard", "enabled_before", "disk", "notifications", "received", "opened", "state_changes", "own_state")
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
            if not row.get("blocked"):
                expected_storage = EXPECTED_WRITES.get(row["key"])
                if expected_storage and expected_storage not in persisted:
                    differences.append(mode + "_wrong_preference_key")
                bit = EXPECTED_BITS.get(row["key"])
                if bit and bool(int(stored.get(expected_storage, 0)) & bit) != bool(row["value"]):
                    differences.append(mode + "_wrong_preference_bit")
                action = any(opened.get("request") == "sheet" for opened in row["opened"])
                if row["key"] in {"pinyin.shuangpinScheme", "fuzzy.manage", "symbol.manage",
                                  "apps.englishPunctuationList", "apps.hideInlineList",
                                  "apps.autoEnglishList", "phrase.manage"}:
                    if not action:
                        differences.append(mode + "_missing_sheet")
                else:
                    field = "title" if "title" in row["own_state"] else "value"
                    expected = row[field]
                    if row["own_state"].get(field) != expected:
                        differences.append(mode + "_requested_value_not_applied")
                    if row.get("reloaded_states", {}).get(row["key"], {}).get(field) != expected:
                        differences.append(mode + "_value_bounced_after_reload")
        if differences:
            failures.append({"index": index, "key": left["key"], "value": left["value"], "differences": differences})
    summary = {"passed": not failures, "level": "L1", "settings": len(entries), "steps": len(old["rows"]),
               "filtered_keyboard_steps": sum(bool(row.get("filtered_keyboard")) for row in new["rows"]),
               "personal_data_used": False, "failures": failures, "reports": {mode: str(session.root / ("settings-write-" + mode + ".json")) for mode in reports},
               "ignored_volatile_fields": ["LocalInputStatistics.plist.updated"],
               "runtime_only_messages": ["enModeToSogouInputController"],
               "reload_required": True, "nonempty_sheet_requests_required": True,
               "limitations": ["Native sheet presentation requests are intercepted to keep windows hidden"]}
    path = session.root / "settings-write-comparison.json"
    path.write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    if failures:
        raise RuntimeError("Settings write comparison failed: " + str(path))
    return summary
