import json
import os
import plistlib
import subprocess
import time
import threading

import project
from test_session import TestSession, sign, stop_process


def run():
    session = TestSession().prepare()
    session.check_isolation()
    binary = session.root / "backup-tests"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-target", "arm64-apple-macos13.0",
                    "-import-objc-header", str(project.ROOT / "backup_platform.h"),
                    str(project.ROOT / "backup_storage.swift"), str(project.ROOT / "backup_tests.swift"),
                    str(session.root / "backup-platform.o"), "-o", str(binary)], check=True, capture_output=True, text=True)
    sign(binary)
    subprocess.run([str(binary), str(session.root), "tests"], check=True, capture_output=True, text=True)
    ui = session.compile_probe("backup-ui.dylib", ["backup_ui_probe.mm"], preferences=True)
    ui_result, launch = session.launch([session.root / "backup-ui.json", session.root / "backup-launch.json"], probe=ui, preferences=True,
        environment={"SGOFF_SETTINGS_TAB": "1", "HAOGOU_BACKUP_TEST_ROOT": str(session.root)})
    if not ui_result.get("passed") or not launch.get("passed"):
        raise RuntimeError("Backup UI or actual NSWorkspace launch failed")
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
    subprocess.run([str(binary), str(session.root), "export"], check=True, capture_output=True, text=True)
    # Only the managed HT profile is changed; restoration must replace these conflicting bytes.
    (session.profile / "sgim_phrases.bin").write_bytes(b"synthetic damaged phrase fixture")
    (session.profile / "backup-extra.bin").write_bytes(b"synthetic extra file")
    subprocess.run([str(binary), str(session.root), "restore"], check=True, capture_output=True, text=True)
    (session.profile / "backup-extra.bin").write_bytes(b"synthetic interrupted restore fixture")
    crashed = subprocess.run([str(binary), str(session.root), "crash-restore"], capture_output=True, text=True)
    if crashed.returncode != 73:
        raise RuntimeError("Atomic swap interruption checkpoint was not reached: " + crashed.stderr)
    subprocess.run([str(binary), str(session.root), "check"], check=True, capture_output=True, text=True)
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
    settings_probe = session.compile_probe("backup-settings-ready.dylib", ["preferences_ui_probe.mm"], preferences=True)
    env = dict(os.environ, DYLD_INSERT_LIBRARIES=str(core), HAOGOU_CORE_REPORT=str(ready), HAOGOU_CORE_RESTART="1")
    with (session.root / "backup-lifecycle.log").open("wb") as log:
        process = subprocess.Popen([str(project.executable(session.app))], env=env, stdout=log, stderr=log, start_new_session=True)
        settings_process = subprocess.Popen([str(project.executable(session.settings)), "-SGPreferences", "-1"],
            env=dict(os.environ, DYLD_INSERT_LIBRARIES=str(settings_probe), SGOFF_UI_TEST_REPORT=str(settings_ready)), stdout=log, stderr=log, start_new_session=True)
        try:
            deadline = time.monotonic() + 15
            while not ready.exists() or not settings_ready.exists():
                if process.poll() is not None or settings_process.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError("Native runtime did not become ready for backup lifecycle")
                time.sleep(.1)
            reaper = threading.Thread(target=process.wait, daemon=True)
            reaper.start()
            settings_reaper = threading.Thread(target=settings_process.wait, daemon=True)
            settings_reaper.start()
            subprocess.run([str(helper / "Contents/MacOS/HaoGouBackup")], stdout=log, stderr=log, check=True, timeout=25)
            lifecycle = json.loads((session.root / "backup-lifecycle.json").read_text())
            if not lifecycle.get("passed"):
                raise RuntimeError("Backup did not safely stop the native runtime")
            process.wait(5)
            settings_process.wait(5)
            reaper.join(5)
            settings_reaper.join(5)
            lifecycle["settings_normal_exit"] = settings_process.returncode == 0
            if not lifecycle["settings_normal_exit"]:
                raise RuntimeError("Settings process did not terminate normally")
        finally:
            stop_process(process)
            stop_process(settings_process)
    result = {"passed": True, "session": str(session.root), "storage": json.loads((session.root / "backup-storage-tests.json").read_text()),
              "ui": ui_result, "launch": launch, "native_learning": restart, "native_phrases": phrase_restart,
              "lifecycle": lifecycle, "interrupted_swap_kept_complete_profile": True,
              "personal_data_used": False, "system_keyboard_events": False, "installed": False}
    (session.root / "backup-summary.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    output = project.ROOT.parent / "outputs/backup-0.5.26"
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
