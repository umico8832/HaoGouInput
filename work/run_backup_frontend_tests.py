import json
import os
import plistlib
import re
import subprocess
import threading
import time

import project
import test_input_source
from test_session import TestSession, sign, stop_process


def wait_for_idle(deadline):
    started = time.monotonic()
    while True:
        output = subprocess.check_output(["/usr/sbin/ioreg", "-r", "-c", "IOHIDSystem", "-d", "1"], text=True)
        match = re.search(r'"HIDIdleTime"\s*=\s*(\d+)', output)
        if not match:
            return {"ready": False, "reason": "HIDIdleTime unavailable", "waited_seconds": time.monotonic() - started}
        idle = int(match[1]) / 1_000_000_000
        elapsed = time.monotonic() - started
        if time.monotonic() >= deadline:
            return {"ready": False, "reason": "30 minute idle deadline exceeded", "waited_seconds": elapsed}
        if idle >= 90:
            return {"ready": True, "idle_seconds": idle, "waited_seconds": elapsed}
        time.sleep(min(5, max(0, deadline - time.monotonic())))


def run():
    session = TestSession(foreground=True).prepare()
    isolation = session.check_isolation()
    helper = session.app / "Contents/Helpers/HaoGouBackup.app"
    info = helper / "Contents/Info.plist"
    metadata = plistlib.loads(info.read_bytes())
    metadata.update(HaoGouBackupLifecycleTest=True, HaoGouBackupActiveSourceTest=True)
    info.write_bytes(plistlib.dumps(metadata))
    sign(helper)
    sign(session.app)
    executable = session.root / "backup-frontend-probe"
    subprocess.run(["xcrun", "clang", "-arch", "arm64", "-fobjc-arc", "-framework", "AppKit", "-framework", "Carbon",
                    str(project.ROOT / "backup_frontend_probe.m"), "-o", str(executable)], check=True, capture_output=True)
    sign(executable)
    bridge = session.app / "Contents/Frameworks/HaoGouCoreBridge.dylib"
    core = session.compile_probe("backup-active-learning.dylib", ["core_adapter_probe.mm"], libraries=[bridge])
    result = {"status": "pending_idle", "passed": None, "level": "L1", "session": str(session.root),
              "test_source": session.source_id, "isolation": isolation, "personal_data_used": False,
              "window_opened": False, "key_events_posted": False}
    registered = False
    process = None
    try:
        print("Waiting for HIDIdleTime >= 90 seconds (maximum 30 minutes)", flush=True)
        idle_deadline = time.monotonic() + 1800
        result["idle_gate"] = wait_for_idle(idle_deadline)
        if not result["idle_gate"]["ready"]:
            return result
        registered = True
        result["registration"] = test_input_source.register(session)
        result["enablement"] = test_input_source.enable(session) if result["registration"]["available"] else {"ready": False}
        if not result["enablement"]["ready"]:
            result["status"] = "pending_system_enablement"
            return result
        registered_app = test_input_source.registration_path(session)
        ready = session.root / "backup-active-ready.json"
        session.lease()
        with (session.root / "backup-active.log").open("wb") as log:
            process = subprocess.Popen([str(project.executable(registered_app))], stdout=log, stderr=log, start_new_session=True,
                                       env=dict(os.environ, DYLD_INSERT_LIBRARIES=str(core), HAOGOU_CORE_REPORT=str(ready),
                                                HAOGOU_TEST_QUIET_STARTUP="1"))
            deadline = time.monotonic() + 15
            while not ready.exists():
                if process.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError("Isolated native input process did not become ready")
                time.sleep(.1)
            if not json.loads(ready.read_text()).get("passed"):
                raise RuntimeError("Synthetic learning setup failed")
            reaper = threading.Thread(target=process.wait, daemon=True)
            reaper.start()
            # 登记和原生启动后再核对空闲，避免准备期间用户已恢复操作。
            result["idle_before_window"] = wait_for_idle(idle_deadline)
            if not result["idle_before_window"]["ready"]:
                result["status"] = "pending_idle"
                return result
            report = session.root / "backup-active-client.json"
            subprocess.run([str(executable), str(registered_app), str(report), session.source_id], check=True, stdout=log, stderr=log, timeout=35)
            client = json.loads(report.read_text())
            result.update(client=client, window_opened=client["window_opened"], status=client["status"], passed=client["passed"])
            if client["passed"] is None:
                return result
            lifecycle = json.loads((session.data_root / "backup-lifecycle.json").read_text()) if client["passed"] else {}
            if client["passed"]:
                reaper.join(5)
            normal_exit = process.poll() == 0
            result.update(level="L2", lifecycle=lifecycle, input_normal_exit=normal_exit,
                          passed=bool(client["passed"] and lifecycle.get("active_source_path_passed") and normal_exit))
            result["status"] = "completed" if result["passed"] else "failed_active_source_backup"
        return result
    except Exception as error:
        result.update(status="failed", passed=False, error=str(error))
        raise
    finally:
        if process is not None:
            stop_process(process)
        if registered:
            result["registration_cleanup"] = test_input_source.stop(session)
        output = project.ROOT / "build/backup-frontend-verification.json"
        output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
        (session.root / "backup-active-summary.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
        print(json.dumps({"status": result["status"], "passed": result["passed"], "level": result["level"], "report": str(output)}, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    result = run()
    if result["passed"] is False:
        raise SystemExit(1)
