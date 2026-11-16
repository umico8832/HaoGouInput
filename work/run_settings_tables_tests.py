"""在后台 HT 会话对照应用规则表的原生保存、落盘与输入进程通知。"""
import json
import os
import plistlib
import time
import subprocess

from test_session import TestSession, stop_process
from run_settings_window_tests import settings_library
from run_custom_phrases_tests import run as run_phrase_engine
from contextlib import nullcontext


def run(session):
    if session.foreground:
        raise ValueError("Tables require a background HT session")
    session.check_isolation()
    probe = session.compile_probe("settings-tables-probe.dylib", ["settings_tables_probe.mm"], preferences=True)
    receiver = session.compile_probe("settings-tables-receiver.dylib", ["settings_ui_write_receiver.mm"])
    baseline = {path.name: path.read_bytes() for path in session.profile.glob("*.plist")}
    preferences = plistlib.loads(baseline["UserPreferences.plist"])
    # 原生启动会延迟保存默认页；合成夹具先固定它，避免写入时机混进规则对照。
    preferences.setdefault("keyPreferenceTab", "1")
    baseline["UserPreferences.plist"] = plistlib.dumps(preferences)
    reports = {}
    for mode in ("native", "bridge"):
        for name, data in baseline.items():
            (session.profile / name).write_bytes(data)
        # 仅清理由本测试首次产生的合成名单文件，随后按相同初始状态回放。
        if mode == "bridge":
            for path in session.profile.glob("*.plist"):
                if path.name not in baseline:
                    path.unlink()
        ack = session.root / ("tables-" + mode + "-ack.json")
        ready = session.root / ("tables-" + mode + ".ready")
        path = session.root / ("tables-" + mode + ".json")
        for generated in (ack, ready, path):
            generated.unlink(missing_ok=True)
        notifications = ["k" + session.namespace + suffix for suffix in (
            "NotifySetPreferences", "NotifyToSogouInputChangeHideInlineAppsSet",
            "NotifyToSogouInputChangeAutoEngSet", "NotifyToSogouInputChangeCnUseEnSym")]
        env = {
            "HAOGOU_WRITE_BARRIER": session.source_id + ".settingsTableBarrier",
            "HAOGOU_WRITE_ACK": str(ack), "HAOGOU_WRITE_READY": str(ready),
            "HAOGOU_WRITE_NOTIFICATIONS": json.dumps(notifications),
        }
        session.lease()
        with (session.root / ("tables-" + mode + "-input.log")).open("wb") as log:
            process = subprocess.Popen([str(session.app / "Contents/MacOS/HaoGouInput")],
                env=dict(os.environ, **env, DYLD_INSERT_LIBRARIES=str(receiver)),
                stdout=log, stderr=log, start_new_session=True)
            try:
                deadline = time.monotonic() + 20
                while not ready.exists():
                    if process.poll() is not None or time.monotonic() > deadline:
                        raise RuntimeError("Table notification receiver did not start")
                    time.sleep(.05)
                semantic = session.root / "settings-tables-semantic.json"
                semantic.unlink(missing_ok=True)
                with settings_library(session, semantic=True) if mode == "bridge" else nullcontext():
                    outputs = session.launch([path, semantic] if mode == "bridge" else [path], probe=probe, preferences=True, timeout=100, environment={
                        **env, "HAOGOU_TABLE_MODE": mode, "HAOGOU_TABLE_REPORT": str(path),
                        **({"HAOGOU_SEMANTIC_PROBE": "1", "HAOGOU_SEMANTIC_REPORT": str(semantic)} if mode == "bridge" else {}),
                        "HAOGOU_NEW_SETTINGS": "1", "SGOFF_SETTINGS_TAB": "1",
                    })
                    reports[mode] = outputs[0]
                    if mode == "bridge":
                        reports[mode]["semantic"] = outputs[1]
            finally:
                stop_process(process)
        if not reports[mode].get("passed"):
            raise RuntimeError("Table checks failed: " + str(path) + ": " + reports[mode].get("error", "unknown"))
    differences = []
    if not reports["bridge"]["semantic"].get("passed"):
        differences.append({"semantic": reports["bridge"]["semantic"]})
    for index, (native, bridge) in enumerate(zip(reports["native"]["steps"], reports["bridge"]["steps"])):
        if native != bridge:
            differences.append({"index": index, "step": native["step"],
                                "fields": [field for field in native if native[field] != bridge.get(field)]})
    if len(reports["native"]["steps"]) != len(reports["bridge"]["steps"]):
        differences.append({"error": "step counts differ"})
    summary = {"passed": not differences, "level": "L1", "differences": differences,
               "steps": len(reports["native"]["steps"]), "results": reports}
    path = session.root / "settings-tables-summary.json"
    path.write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    if differences:
        raise RuntimeError("Native table comparison differs: " + str(path) + ": " + json.dumps(differences, ensure_ascii=False))
    phrase_engine = run_phrase_engine(session, use_table=True)
    summary["phrase_engine"] = phrase_engine
    path.write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    return {"passed": True, "level": "L1", "steps": summary["steps"], "report": str(path),
            "phrase_engine": {"passed": phrase_engine["passed"], "editor": phrase_engine["editor"]}}


if __name__ == "__main__":
    import argparse
    parser = argparse.ArgumentParser()
    parser.add_argument("--session")
    args = parser.parse_args()
    print(json.dumps(run(TestSession.load(args.session) if args.session else TestSession().prepare()), ensure_ascii=False, indent=2))
