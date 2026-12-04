import json
import os
import plistlib
import re
import shutil
import signal
import subprocess
import tempfile
import time
from pathlib import Path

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


def stop_backup_helpers(session):
    for row in backup_processes(session):
        try:
            os.kill(row["pid"], signal.SIGTERM)
        except ProcessLookupError:
            pass
    wait_for_backup_exit(session)

def configure_helper(session, **values):
    helper = session.app / "Contents/Helpers/HaoGouBackup.app"
    info = helper / "Contents/Info.plist"
    metadata = plistlib.loads(info.read_bytes())
    metadata.update(values)
    info.write_bytes(plistlib.dumps(metadata))
    sign(helper)
    sign(session.app)


EXPORT_PANEL = {"files": False, "directories": True, "multiple": False, "prompt": "备份到这里"}


def confirmed_export(session, core, ui, destination):
    configure_helper(session, HaoGouBackupTestExportDirectory=str(destination))
    session.lease()
    ready = session.root / "backup-lifecycle-ready.json"
    ui_report = session.root / "backup-ui.json"
    launch_report = session.data_root / "backup-launch.json"
    ui_report.unlink(missing_ok=True)
    launch_report.unlink(missing_ok=True)
    input_env = dict(os.environ, DYLD_INSERT_LIBRARIES=str(core), HAOGOU_CORE_REPORT=str(ready), HAOGOU_CORE_RESTART="1")
    settings_env = dict(os.environ, DYLD_INSERT_LIBRARIES=str(ui), HAOGOU_NEW_SETTINGS="1", SGOFF_SETTINGS_TAB="1",
                        HAOGOU_BACKUP_TEST_ROOT=str(session.root), HAOGOU_BACKUP_TEST_ACTION="export")
    with (session.root / "backup-lifecycle.log").open("wb") as log:
        input_process = subprocess.Popen([str(project.executable(session.app))], env=input_env,
                                        stdout=log, stderr=log, start_new_session=True)
        settings = None
        try:
            deadline = time.monotonic() + 15
            while not ready.exists():
                if input_process.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError("Input process was not ready for the confirmed export")
                time.sleep(.1)
            if not json.loads(ready.read_text()).get("passed"):
                raise RuntimeError("Synthetic input data was not ready for the confirmed export")
            settings = subprocess.Popen([str(project.executable(session.settings)), "-SGPreferences", "-1"],
                                        env=settings_env, stdout=log, stderr=log, start_new_session=True)
            deadline = time.monotonic() + 30
            while not launch_report.exists():
                # 及时回收子进程，让辅助程序的进程存活检查能观察到正常退出。
                input_process.poll()
                settings.poll()
                if time.monotonic() > deadline:
                    raise RuntimeError("Confirmed export timed out before the helper reported completion")
                time.sleep(.1)
            launch = json.loads(launch_report.read_text())
            steps = ["导出好狗备份", "正在导出备份", "备份已导出"]
            if (not launch["passed"] or launch["steps"] != steps or launch["input_pids"] != [input_process.pid]
                    or launch["export_panel"] != EXPORT_PANEL or launch["completion_buttons"] != ["好", "在访达中显示"]
                    or not launch["source_before"] or launch["source_before"] != launch["source_after"]):
                raise RuntimeError("Confirmed export failed: " + json.dumps(launch, ensure_ascii=False))
            interface = json.loads(ui_report.read_text())
            if not interface["passed"] or interface["interface"] != "new" or interface["action"] != "export":
                raise RuntimeError("Confirmed export did not start from the settings export action")
            if input_process.wait(5) != 0 or settings.wait(5) != 0:
                raise RuntimeError("Input process or settings did not exit normally for the confirmed export")
            archives = list(destination.glob("*.haogoubackup"))
            if (len(archives) != 1 or not re.fullmatch(r"好狗备份-\d{4}-\d{2}-\d{2}-\d{6}\.haogoubackup", archives[0].name)
                    or archives[0].stat().st_size == 0):
                raise RuntimeError("Confirmed export did not produce a timestamped archive")
            wait_for_backup_exit(session)
            return {"passed": True, "launch": launch, "native_save_acknowledged": True, "input_normal_exit": True,
                    "settings_normal_exit": True, "system_source_unchanged": True}
        except BaseException:
            stop_backup_helpers(session)
            raise
        finally:
            if settings is not None:
                stop_process(settings)
            stop_process(input_process)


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
    configure_helper(session, HaoGouBackupTestChooseExport=True)
    routes = [("legacy", "0", "choose", ["备份与恢复", "导出好狗备份"]),
              ("new", "1", "choose", ["备份与恢复", "导出好狗备份"]),
              ("export", "1", "export", ["导出好狗备份"]),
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
            stop_backup_helpers(session)
            raise RuntimeError("Backup launch failed in "+route+": "+json.dumps(reports,ensure_ascii=False)) from error
        wait_for_backup_exit(session)
        if (not ui_result.get("passed") or ui_result.get("interface") != ("new" if flag == "1" else "legacy")
                or ui_result.get("action") != action or not launch.get("passed") or launch.get("source") != session.source_id
                or launch.get("steps") != steps or launch.get("arguments") != 0
                or launch.get("export_panel") != ({} if action == "import" else EXPORT_PANEL)):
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
    export_started = time.time()
    with tempfile.TemporaryDirectory(prefix=session.prefix + "-backup-", dir=Path.home() / "Library/Caches") as directory:
        lifecycle = confirmed_export(session, core, ui, Path(directory))
    export_finished = time.time()
    confirmed_date = last_backup_date()
    if confirmed_date is None or not export_started <= confirmed_date <= export_finished:
        raise RuntimeError("Settings did not record the confirmed export date")
    lifecycle["last_backup_date"] = confirmed_date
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
