import fcntl
import hashlib
import json
import os
import plistlib
import re
import shutil
import signal
import stat
import subprocess
import tempfile
import time
from contextlib import contextmanager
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


def wait_for(predicate, description, seconds=30):
    deadline = time.monotonic() + seconds
    while not predicate():
        if time.monotonic() > deadline:
            raise RuntimeError("Timed out waiting for " + description)
        time.sleep(.05)


def window_command(session, settings, command):
    path = session.root / "backup-window-command"
    reply = session.root / "backup-window-reply.json"
    reply.unlink(missing_ok=True)
    temp = path.with_suffix(".tmp")
    temp.write_text(command)
    temp.replace(path)

    def answered():
        if settings.poll() is not None:
            raise RuntimeError(f"Settings exited during {command} ({settings.returncode})")
        return reply.exists()

    wait_for(answered, "settings " + command, 12)
    result = json.loads(reply.read_text())
    if result.get("error") or result["pid"] != settings.pid:
        raise RuntimeError(f"Settings command {command} failed: {result}")
    return result


def completed_operation(session, action, input_process=None, failure=None):
    report = session.data_root / "backup-launch.json"

    def completed():
        if input_process:
            input_process.poll()
        return report.exists()

    wait_for(completed, "backup helper " + action)
    result = json.loads(report.read_text())
    report.unlink()
    wait_for_backup_exit(session)
    steps = {"export": ["导出好狗备份", "正在导出备份", "备份已导出"],
             "import": ["导入好狗备份", "正在检查备份", "准备操作", "正在恢复备份", "备份已恢复"]}
    if action == "cancel":
        if not result["passed"] or result["steps"] != ["导入好狗备份", "正在检查备份", "准备操作"]:
            raise RuntimeError(f"Restore cancellation failed: {result}")
    elif failure:
        if result["passed"] or failure not in result["failure_detail"]:
            raise RuntimeError(f"Missing expected backup failure: {result}")
    elif not result["passed"] or result["steps"] != steps[action]:
        raise RuntimeError(f"Unexpected {action} result: {result}")
    if not result["source_before"] or result["source_before"] != result["source_after"]:
        raise RuntimeError("Backup changed the system input source")
    return result


def check_transitions(session, settings, operations):
    expected = [value for _ in range(operations) for value in (True, False)]
    wait_for(lambda: len(window_command(session, settings, "inspect")["transitions"]) >= len(expected),
             "settings lock handoff")
    report = window_command(session, settings, "inspect")
    checks = report["transitions"]
    if (not report["stayed_open"] or [row["paused"] for row in checks] != expected or not all(
            row["same_window"] and row["presentation"] and row.get("mouse", not session.foreground) and
            row["blocked"] == row["paused"] and
            row["dimmed"] == row["paused"] and row["close_enabled"] != row["paused"] for row in checks)):
        raise RuntimeError(f"Settings window state during backup: {checks}")
    with (session.data_root / ".haogou-data.lock").open("rb") as shared:
        try:
            fcntl.flock(shared, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            pass
        else:
            raise RuntimeError("Settings became editable without reacquiring the data lock")
    return report["values"]


@contextmanager
def typing_input(session, probe):
    if probe is None:
        yield None, None
        return
    report = session.root / "backup-typing.json"
    report.unlink(missing_ok=True)
    env = dict(os.environ, DYLD_INSERT_LIBRARIES=str(probe), HAOGOU_BACKUP_STATS_REPORT=str(report),
               HAOGOU_BACKUP_STATS_PROFILE=str(session.profile))
    with (session.root / "backup-typing.log").open("ab") as log:
        process = subprocess.Popen([str(project.executable(session.app))], env=env, stdout=log,
                                   stderr=log, start_new_session=True)
        try:
            wait_for(lambda: report.exists() or process.poll() is not None, "native typing statistics")
            if process.poll() is not None:
                raise RuntimeError(f"HT input exited before typing report ({process.returncode})")
            counts = json.loads(report.read_text())
            if not counts["passed"]:
                raise RuntimeError(f"Native commit or statistics increment failed: {counts}")
            yield process, counts
        finally:
            stop_process(process)


def import_with_typing(session, probe, start_import):
    with typing_input(session, probe) as (process, counts):
        start_import()
        result = completed_operation(session, "import", process)
        if process and (result["input_pids"] != [process.pid] or process.wait(5) != 0):
            raise RuntimeError("Import did not save and stop the typing input process")
    return counts


def check_restored_counts(session, probe, before_export, before_import, archive):
    if not before_export["pending"]:
        raise RuntimeError("Native statistics auto-saved before export; pending counts were not exercised")
    payload = plistlib.loads(plistlib.loads(archive.read_bytes())["payload"])
    snapshot = next(plistlib.loads(item["bytes"]) for item in payload["files"]
                    if item["path"] == "LocalInputStatistics.plist")
    archived = {key: snapshot[key] for key in ("today", "total")}
    with typing_input(session, probe) as (_, restarted):
        observed = {"before_export": before_export["after"], "archived": archived,
                    "after_export_restart": before_import["before"], "before_import": before_import["after"],
                    "after_restore": restarted["before"], "after_typing": restarted["after"]}
        if not archived == before_export["after"] == before_import["before"] == restarted["before"]:
            raise RuntimeError(f"Statistics changed across backup and restore: {observed}")
    return observed


def confirmed_roundtrip(session, ui, destination, typing_probe=None):
    from unittest.mock import patch
    import build_settings_ui
    from run_settings_window_tests import settings_library

    configure_helper(session, HaoGouBackupTestExportDirectory=str(destination), HaoGouBackupTestConfirmRestore=True)
    session.lease()
    launch_report = session.data_root / "backup-launch.json"
    launch_report.unlink(missing_ok=True)
    settings_env = dict(os.environ, DYLD_INSERT_LIBRARIES=str(ui), HAOGOU_NEW_SETTINGS="1", SGOFF_SETTINGS_TAB="1",
                        HAOGOU_BACKUP_TEST_ROOT=str(session.root), HAOGOU_BACKUP_TEST_PROFILE=str(session.profile))
    if session.foreground:
        settings_env["HAOGOU_BACKUP_VISIBLE"] = "1"

    with settings_library(session), (session.root / "backup-lifecycle.log").open("wb") as log:
        sources = build_settings_ui.sources() + [project.ROOT / "backup_tests.swift"]
        with patch.object(build_settings_ui, "sources", return_value=sources):
            build_settings_ui.build(session.settings / "Contents/Frameworks")
        sign(session.settings)
        sign(session.app)
        settings = None
        statistics = {}

        try:
            settings = subprocess.Popen([str(project.executable(session.settings)), "-SGPreferences", "-1"], env=settings_env,
                                        stdout=log, stderr=log, start_new_session=True)
            window_command(session, settings, "seed")
            operations = 0
            with typing_input(session, typing_probe) as (input_process, before_export):
                window_command(session, settings, "export")
                launch = completed_operation(session, "export", input_process)
                expected_pids = [input_process.pid] if input_process else []
                if (launch["input_pids"] != expected_pids or launch["export_panel"] != EXPORT_PANEL
                        or launch["completion_buttons"] != ["好", "在访达中显示"]):
                    raise RuntimeError(f"Confirmed export did not use expected input or folder panel: {launch}")
                if input_process and input_process.wait(5) != 0:
                    raise RuntimeError("Input process did not exit normally")
            operations += 1
            check_transitions(session, settings, operations)
            saved = window_command(session, settings, "readExport")["values"]
            changed = window_command(session, settings, "edit")["values"]
            if (saved["app_checks"].get(session.settings_id) != [True] * 3
                    or changed["app_checks"].get("com.apple.Notes") != [True] * 3
                    or any(changed["app_checks"].get(session.settings_id, []))
                    or any(saved[key] == changed[key] for key in saved)):
                raise RuntimeError(f"Restore fixture lacks distinct values: {saved}, {changed}")
            expected = saved
            archives = list(destination.glob("*.haogoubackup"))
            if len(archives) != 1 or not re.fullmatch(r"好狗备份-\d{4}-\d{2}-\d{2}-\d{6}\.haogoubackup", archives[0].name):
                raise RuntimeError("Confirmed export did not produce a timestamped archive")
            shutil.copyfile(archives[0], session.data_root / "backup-import-fixture.haogoubackup")
            before_import = import_with_typing(session, typing_probe, lambda: window_command(session, settings, "import"))
            operations += 1
            restored = check_transitions(session, settings, operations)
            if restored != expected:
                raise RuntimeError(f"Settings displayed stale data after import: {restored}, expected {expected}")
            if typing_probe:
                statistics["settings_open"] = check_restored_counts(session, typing_probe, before_export, before_import, archives[0])
                if any(restored[key] != before_export["after"][key] for key in ("today", "total")):
                    raise RuntimeError("Restored settings counts diverged from the engine before export")
            if not session.foreground:
                scenario = session.data_root / "backup-test-scenario"
                try:
                    before_cancel = window_command(session, settings, "readExport")["values"]
                    scenario.write_text("cancel")
                    window_command(session, settings, "import")
                    completed_operation(session, "cancel")
                    operations += 1
                    if check_transitions(session, settings, operations) != before_cancel:
                        raise RuntimeError("Cancellation changed settings")
                    scenario.write_text("crashAfterSwap")
                    window_command(session, settings, "edit")
                    marker = session.profile / "backup-before-interrupted-restore"
                    marker.write_text("synthetic")
                    window_command(session, settings, "import")
                    wait_for(lambda: not marker.exists(), "interrupted directory swap")
                    wait_for_backup_exit(session)
                    operations += 1
                    if check_transitions(session, settings, operations) != expected or launch_report.exists():
                        raise RuntimeError("Settings failed to recover after the helper exited during restore")
                finally:
                    scenario.unlink(missing_ok=True)
            if typing_probe:
                with typing_input(session, typing_probe) as (input_process, _):
                    native_backup = session.profile / "Backup/UsrZone.dat.backup"
                    flags = native_backup.stat().st_flags
                    os.chflags(native_backup, flags | stat.UF_IMMUTABLE)
                    try:
                        window_command(session, settings, "export")
                        completed_operation(session, "export", input_process, failure="等待输入法保存数据")
                        if input_process.poll() is not None or set(destination.glob("*.haogoubackup")) != set(archives):
                            raise RuntimeError("Failed native statistics save stopped the writer or published a backup")
                        operations += 1
                        check_transitions(session, settings, operations)
                    finally:
                        os.chflags(native_backup, flags)
                    os.kill(input_process.pid, signal.SIGSTOP)
                    try:
                        started = time.monotonic()
                        window_command(session, settings, "export")
                        completed_operation(session, "export", failure="等待输入法保存数据")
                        if time.monotonic() - started < 8:
                            raise RuntimeError("Helper returned before the input save deadline")
                        operations += 1
                        check_transitions(session, settings, operations)
                    finally:
                        os.kill(input_process.pid, signal.SIGCONT)
            # schema 1 只有主目录；用同一份导出生成旧格式夹具，保持旧版负载和外层校验。
            current_rules = window_command(session, settings, "edit")["values"]["app_checks"]
            legacy = plistlib.loads(plistlib.loads(archives[0].read_bytes())["payload"])
            del legacy["applicationLists"]
            legacy["schema"] = 1
            payload = plistlib.dumps(legacy, fmt=plistlib.FMT_BINARY)
            (session.data_root / "backup-import-fixture.haogoubackup").write_bytes(plistlib.dumps(
                {"payload": payload, "sha256": hashlib.sha256(payload).hexdigest()}, fmt=plistlib.FMT_BINARY))
            window_command(session, settings, "import")
            completed_operation(session, "import")
            operations += 1
            legacy_result = check_transitions(session, settings, operations)
            # 恢复会清掉只停留在表内的临时行，只比较有勾选的持久名单。
            persisted_rules = {key: checks for key, checks in current_rules.items() if any(checks)}
            if legacy_result["app_checks"] != persisted_rules or legacy_result["setting"] != saved["setting"]:
                raise RuntimeError("Schema 1 failed to restore settings while retaining all three current lists")
            window_command(session, settings, "finish")
            settings.wait(5)
        finally:
            if settings is not None:
                if session.foreground and settings.poll() is None:
                    try:
                        window_command(session, settings, "finish")
                        settings.wait(4)
                    except (RuntimeError, subprocess.TimeoutExpired):
                        pass
                stop_process(settings)
            stop_backup_helpers(session)

    helper = session.app / "Contents/Helpers/HaoGouBackup.app"
    marker = session.profile / "backup-window-closed-marker"
    marker.write_bytes(b"archived fixture")
    rule_folder = session.profile.parent / "SogouPY"
    names = ("cnUseEnSymAppsSet.plist", "hideInlineUserSet.plist", "autoEngUserSet.plist")
    def closed_lists(label):
        return {name: plistlib.dumps([{"identifier": f"dev.ht.{label}.{index}", "isCheck": "1",
                                       "from": "user", "name": label, "iconPath": ""}])
                for index, name in enumerate(names)}

    saved_lists = closed_lists("exported")
    for name, data in saved_lists.items():
        (rule_folder / name).write_bytes(data)
    previous = set(destination.glob("*.haogoubackup"))
    with typing_input(session, typing_probe) as (input_process, before_export):
        subprocess.run(["open", "-g", "-a", str(helper), session.prefix + ".backup://export"], check=True)
        launch_closed = completed_operation(session, "export", input_process)
        if input_process and (launch_closed["input_pids"] != [input_process.pid] or input_process.wait(5) != 0):
            raise RuntimeError("Closed-window export did not save and stop the typing input process")
    created = set(destination.glob("*.haogoubackup")) - previous
    if len(created) != 1:
        raise RuntimeError("Closed-window export did not create one new archive")
    archive = created.pop()
    shutil.copyfile(archive, session.data_root / "backup-import-fixture.haogoubackup")
    for name, data in closed_lists("changed").items():
        (rule_folder / name).write_bytes(data)
    marker.write_bytes(b"modified fixture")
    before_import = import_with_typing(session, typing_probe, lambda: subprocess.run(
        ["open", "-g", "-a", str(helper), session.prefix + ".backup://import"], check=True))
    if typing_probe:
        statistics["settings_closed"] = check_restored_counts(session, typing_probe, before_export, before_import, archive)
    if marker.read_bytes() != b"archived fixture":
        raise RuntimeError("Closed-window restore did not recover its own export")
    if any((rule_folder / name).read_bytes() != data for name, data in saved_lists.items()):
        raise RuntimeError("Closed-window restore did not recover the three distinct native application lists")
    return {"passed": True, "level": "L2" if session.foreground else "L1", "session": session.namespace,
            "three_lists_restored_open_and_closed": True, "legacy_preserved_lists": True,
            "settings_stayed_open": True, "settings_closed_roundtrip": True, "reacquired_shared_lock": True,
            "selected_folder_read_denied": True, "mouse_input_checked": session.foreground,
            "cancel_and_crash_recovery_checked": not session.foreground, "save_timeout_checked": typing_probe is not None,
            "native_statistics_failure_checked": typing_probe is not None, "statistics": statistics,
            "restored_model": sorted(saved), "native_save_acknowledged": typing_probe is not None, "launch": launch}


def run(session=None):
    session = session or TestSession().prepare()
    if session.foreground:
        raise ValueError("Backup regression requires a background test session")
    session.check_isolation()
    bridge = session.app / "Contents/Frameworks/HaoGouCoreBridge.dylib"
    typing_probe = session.compile_probe("backup-statistics.dylib", ["backup_statistics_probe.mm"], libraries=[bridge])
    seed = session.root / "backup-statistics-seed.json"
    seed.unlink(missing_ok=True)
    seed_env = {"HAOGOU_BACKUP_STATS_REPORT": str(seed), "HAOGOU_BACKUP_STATS_PROFILE": str(session.profile),
                "HAOGOU_BACKUP_STATS_SEED": "1"}
    seeded = session.launch([seed], probe=typing_probe, environment=seed_env)[0]
    if not seeded["passed"]:
        raise RuntimeError(f"Could not establish native statistics history: {seeded}")
    # 等原生一分钟速度窗口滑过后再打短词，避免每次都刷新速度纪录而触发自动保存。
    speed_window_ends = time.monotonic() + 61
    binary = session.root / "backup-tests"
    subprocess.run(["xcrun", "swiftc", "-DHAOGOU_BACKUP_STORAGE_TESTS", "-swift-version", "5", "-target", "arm64-apple-macos13.0",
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
        time.sleep(max(0, speed_window_ends - time.monotonic()))
        lifecycle = confirmed_roundtrip(session, ui, Path(directory), typing_probe)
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
        import argparse
        parser = argparse.ArgumentParser()
        parser.add_argument("--window", action="store_true")
        if parser.parse_args().window:
            session = TestSession(foreground=True).prepare()
            ui = session.compile_probe("backup-ui.dylib", ["backup_ui_probe.mm"], preferences=True)
            with tempfile.TemporaryDirectory(prefix=session.prefix + "-backup-", dir=Path.home() / "Library/Caches") as folder:
                result = confirmed_roundtrip(session, ui, Path(folder))
            output = project.ROOT.parent / "outputs/backup/window-verification.json"
            output.parent.mkdir(parents=True, exist_ok=True)
            output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
            print(json.dumps(result, ensure_ascii=False))
        else:
            run()
    except subprocess.CalledProcessError as error:
        print(error.stderr or "Backup verification command failed")
        raise
