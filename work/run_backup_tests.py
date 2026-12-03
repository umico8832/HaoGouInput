import json
import os
import plistlib
import re
import shutil
import signal
import subprocess
import time
import threading

import project
from development_hygiene import processes
from test_session import TestSession, sign, stop_process


def backup_processes(session):
    executable=session.app/"Contents/Helpers/HaoGouBackup.app/Contents/MacOS/HaoGouBackup"
    return [row for row in processes() if row["program"]==str(executable)]


def wait_for_backup_exit(session):
    deadline=time.monotonic()+10
    while backup_processes(session):
        if time.monotonic()>deadline:
            raise RuntimeError("Isolated backup helper did not exit after its launch report")
        time.sleep(.1)


def run(session=None):
    session = session or TestSession().prepare()
    if session.foreground:
        raise ValueError("Backup regression requires a background test session")
    session.check_isolation()
    binary = session.root / "backup-tests"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-target", "arm64-apple-macos13.0",
                    "-import-objc-header", str(project.ROOT / "backup_platform.h"),
                    str(project.ROOT / "backup_storage.swift"), str(project.ROOT / "backup_tests.swift"),
                    str(session.root / "backup-platform.o"), "-o", str(binary)], check=True, capture_output=True, text=True)
    sign(binary)
    subprocess.run([str(binary), str(session.root), "tests"], check=True, capture_output=True, text=True)
    ui = session.compile_probe("backup-ui.dylib", ["backup_ui_probe.mm"], preferences=True)
    interfaces={}
    # 辅助程序由系统单独启动，报告写在会话数据根目录，不写文稿里的会话目录。
    helper_reports = session.data_root
    shutil.copyfile(session.root / "backup-fixture/test.haogoubackup", helper_reports / "backup-import-fixture.haogoubackup")
    routes = [("legacy", "0", "choose", ["备份与恢复"]),
              ("new", "1", "choose", ["备份与恢复"]),
              ("export", "1", "export", ["导出好狗备份", "准备操作"]),
              ("import", "1", "import", ["导入好狗备份", "正在检查备份", "准备操作"])]
    for route,flag,action,steps in routes:
        for path in [session.root/"backup-ui.json",helper_reports/"backup-launch.json"]:
            path.unlink(missing_ok=True)
        try:
            ui_result, launch = session.launch([session.root / "backup-ui.json", helper_reports / "backup-launch.json"], probe=ui, preferences=True,
                environment={"HAOGOU_NEW_SETTINGS":flag,"SGOFF_SETTINGS_TAB": "1", "HAOGOU_BACKUP_TEST_ROOT": str(session.root),
                             "HAOGOU_BACKUP_TEST_ACTION": action})
        except RuntimeError as error:
            reports={path.name:path.read_text() if path.exists() else None
                     for path in [session.root/"backup-ui.json",helper_reports/"backup-launch.json",helper_reports/"backup-helper-error.txt"]}
            for row in backup_processes(session):
                try:os.kill(row["pid"],signal.SIGTERM)
                except ProcessLookupError:pass
            wait_for_backup_exit(session)
            raise RuntimeError("Backup launch failed in "+route+": "+json.dumps(reports,ensure_ascii=False)) from error
        wait_for_backup_exit(session)
        if (not ui_result.get("passed") or ui_result.get("interface") != ("new" if flag == "1" else "legacy")
                or ui_result.get("action") != action or not launch.get("passed") or launch.get("source") != session.source_id
                or launch.get("steps") != steps or launch.get("arguments") != 0):
            raise RuntimeError("Backup UI or actual NSWorkspace launch failed: " + route + ": "
                               + json.dumps({"ui": ui_result, "launch": launch}, ensure_ascii=False))
        interfaces[route]={"ui":ui_result,"launch":launch}

    def last_backup_date():
        report = session.root / "backup-ui.json"
        report.unlink(missing_ok=True)
        result = session.launch([report], probe=ui, preferences=True, environment={"HAOGOU_NEW_SETTINGS": "1",
            "SGOFF_SETTINGS_TAB": "1", "HAOGOU_BACKUP_TEST_ROOT": str(session.root), "HAOGOU_BACKUP_TEST_ACTION": "date"})[0]
        if not result.get("passed"):
            raise RuntimeError("Could not read last backup date from settings")
        return result["last_backup_date"]

    if last_backup_date() is not None:
        raise RuntimeError("Cancelled backup or restore set a last backup date")
    bridge = session.app / "Contents/Frameworks/HaoGouCoreBridge.dylib"
    core = session.compile_probe("backup-learning.dylib", ["core_adapter_probe.mm"], libraries=[bridge])
    report = session.root / "backup-learning.json"
    training = session.launch([report], probe=core, environment={"HAOGOU_CORE_REPORT": str(report)})[0]
    if not training.get("passed"):
        raise RuntimeError("Synthetic native learning failed")
    preferences = session.profile / "UserPreferences.plist"
    values = plistlib.loads(preferences.read_bytes()); values.update(keyEnableUserPhrase="1", keyEnableSystemUserPhrase="0")
    preferences.write_bytes(plistlib.dumps(values))
    phrases = session.compile_probe("backup-phrases.dylib", ["custom_phrases_probe.mm"], preferences=True)
    report = session.root / "backup-phrases-write.json"
    phrase_write = session.launch([report], probe=phrases, preferences=True, environment={"HAOGOU_PHRASE_PHASE": "write",
        "HAOGOU_PHRASE_REPORT": str(report), "HAOGOU_PHRASE_NOTIFICATION": session.source_id + ".customPhrasesChanged", "SGOFF_SETTINGS_TAB": "1"})[0]
    if not phrase_write.get("passed"):
        raise RuntimeError("Synthetic phrase save failed")
    report = session.root / "backup-phrases-edit.json"
    edited = session.launch([report], probe=phrases, preferences=True, environment={"HAOGOU_PHRASE_PHASE": "edit",
        "HAOGOU_PHRASE_REPORT": str(report), "HAOGOU_PHRASE_NOTIFICATION": session.source_id + ".customPhrasesChanged", "SGOFF_SETTINGS_TAB": "1"})[0]
    if not edited.get("passed"):
        raise RuntimeError("Synthetic phrase edit failed")
    export_started = time.time()
    subprocess.run([str(binary), str(session.root), "export"], check=True, capture_output=True, text=True)
    export_finished = time.time()
    saved_date = last_backup_date()
    if saved_date is None or not export_started <= saved_date <= export_finished:
        raise RuntimeError("Successful export date did not persist in settings")
    subprocess.run([str(binary), str(session.root), "failed-export"], check=True, capture_output=True, text=True)
    if last_backup_date() != saved_date:
        raise RuntimeError("Failed export changed the last backup date")
    # Only the managed HT profile is changed; restoration must replace these conflicting bytes.
    (session.profile / "sgim_phrases.bin").write_bytes(b"synthetic damaged phrase fixture")
    (session.profile / "backup-extra.bin").write_bytes(b"synthetic extra file")
    subprocess.run([str(binary), str(session.root), "restore"], check=True, capture_output=True, text=True)
    (session.profile / "backup-extra.bin").write_bytes(b"synthetic interrupted restore fixture")
    crashed = subprocess.run([str(binary), str(session.root), "crash-restore"], capture_output=True, text=True)
    if crashed.returncode != 73:
        raise RuntimeError("Atomic swap interruption checkpoint was not reached: " + crashed.stderr)
    subprocess.run([str(binary), str(session.root), "check"], check=True, capture_output=True, text=True)
    if last_backup_date() != saved_date:
        raise RuntimeError("Restore changed the last user backup date")
    report = session.root / "backup-learning-restart.json"
    restart = session.launch([report], probe=core, environment={"HAOGOU_CORE_REPORT": str(report), "HAOGOU_CORE_RESTART": "1"})[0]
    phrase_main = session.compile_probe("backup-phrases-main.dylib", ["custom_phrases_probe.mm"])
    report = session.root / "backup-phrases-restart.json"
    phrase_restart = session.launch([report], probe=phrase_main, environment={"HAOGOU_PHRASE_PHASE": "read-enabled",
        "HAOGOU_PHRASE_REPORT": str(report), "HAOGOU_PHRASE_NOTIFICATION": session.source_id + ".customPhrasesChanged"})[0]
    if not restart.get("passed") or not phrase_restart.get("passed"):
        raise RuntimeError("Restored native dictionary or phrases did not survive restart")
    helper = session.app / "Contents/Helpers/HaoGouBackup.app"
    metadata = plistlib.loads((helper / "Contents/Info.plist").read_bytes())
    metadata["HaoGouBackupLifecycleTest"] = True
    (helper / "Contents/Info.plist").write_bytes(plistlib.dumps(metadata))
    sign(helper); sign(session.app)
    session.lease()
    ready = session.root / "backup-lifecycle-ready.json"
    settings_ready = session.root / "backup-settings-ready.json"
    settings_probe = session.compile_probe("backup-settings-ready.dylib", ["settings_ui_bridge_probe.mm"], preferences=True)
    entries=[dict(key=key,owner=owner,ivar=ivar) for key,owner,ivar in re.findall(
        r'\{"([^"]+)",(Common|KeyPress|Advance),"([^"]+)"\}',(project.ROOT/"settings_ui_bridge.mm").read_text())]
    env = dict(os.environ, DYLD_INSERT_LIBRARIES=str(core), HAOGOU_CORE_REPORT=str(ready), HAOGOU_CORE_RESTART="1")
    with (session.root / "backup-lifecycle.log").open("wb") as log:
        process = subprocess.Popen([str(project.executable(session.app))], env=env, stdout=log, stderr=log, start_new_session=True)
        settings_process = subprocess.Popen([str(project.executable(session.settings)), "-SGPreferences", "-1"],
            env=dict(os.environ, DYLD_INSERT_LIBRARIES=str(settings_probe), HAOGOU_NEW_SETTINGS="1", HAOGOU_EXPECT_NEW_SETTINGS="1",
                     HAOGOU_BRIDGE_REPORT=str(settings_ready), HAOGOU_BRIDGE_ENTRIES=json.dumps(entries)), stdout=log, stderr=log, start_new_session=True)
        try:
            deadline = time.monotonic() + 15
            while not ready.exists() or not settings_ready.exists():
                if process.poll() is not None or settings_process.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError("Native runtime did not become ready for backup lifecycle")
                time.sleep(.1)
            if not json.loads(settings_ready.read_text()).get("passed"):
                raise RuntimeError("New settings runtime failed before backup lifecycle")
            reaper = threading.Thread(target=process.wait, daemon=True)
            reaper.start()
            settings_reaper = threading.Thread(target=settings_process.wait, daemon=True)
            settings_reaper.start()
            subprocess.run([str(helper / "Contents/MacOS/HaoGouBackup")], stdout=log, stderr=log, check=True, timeout=25)
            lifecycle = json.loads((helper_reports / "backup-lifecycle.json").read_text())
            if not lifecycle.get("passed"):
                raise RuntimeError("Backup lifecycle checks failed: " + json.dumps(lifecycle, ensure_ascii=False))
            process.wait(5)
            settings_process.wait(5)
            reaper.join(5)
            settings_reaper.join(5)
            lifecycle["input_normal_exit"] = process.returncode == 0
            lifecycle["settings_normal_exit"] = settings_process.returncode == 0
            if not lifecycle["input_normal_exit"] or not lifecycle["settings_normal_exit"]:
                raise RuntimeError(f"Backup exit codes: input={process.returncode}, settings={settings_process.returncode}")
        finally:
            stop_process(process)
            stop_process(settings_process)
    result = {"passed": True, "level":"L1", "session": str(session.root), "storage": json.loads((session.root / "backup-storage-tests.json").read_text()),
              "ui": interfaces["new"]["ui"], "launch": interfaces["new"]["launch"], "native_learning": restart, "native_phrases": phrase_restart,
              "interfaces":interfaces,"lifecycle_settings_interface":"new",
              "last_backup_date": {"empty_after_cancellation": True, "saved_after_export": saved_date, "unchanged_by_failure_and_restore": True},
              "lifecycle": lifecycle, "interrupted_swap_kept_complete_profile": True,
              "personal_data_used": False, "system_keyboard_events": False, "installed": False,
              "limitations":["Production backend and helper routing use simulated file selection and confirmation; physical UI interactions are not exercised"]}
    (session.root / "backup-summary.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    output = project.ROOT.parent / "outputs/backup"
    output.mkdir(parents=True, exist_ok=True)
    (output / "verification.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps({"passed": True, "session": str(session.root), "checks": len(result["storage"]["checks"]), "report": str(output / "verification.json")}, ensure_ascii=False))
    return result


if __name__ == "__main__":
    try:
        run()
    except subprocess.CalledProcessError as error:
        print(error.stderr or "Backup verification command failed")
        raise
