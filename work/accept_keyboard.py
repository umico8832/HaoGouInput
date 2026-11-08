import argparse
import json
import plistlib
import subprocess
import time

import project
import deploy
from test_session import TestSession
import test_input_source


def main():
    parser = argparse.ArgumentParser(description="仅对隔离测试输入源执行真实键盘验收，不使用正式词库。")
    parser.add_argument("--session", help="复用已准备的前台测试会话")
    args = parser.parse_args()
    session = TestSession.load(args.session) if args.session else TestSession(foreground=True).prepare()
    if not session.foreground: raise SystemExit("Foreground acceptance requires a foreground test session")
    isolation = session.check_isolation()
    snapshot=session.profile/"LocalInputStatistics.plist"
    before=plistlib.loads(snapshot.read_bytes()) if snapshot.exists() else {"total":0,"today":0}
    registration = test_input_source.register(session)
    enablement = test_input_source.enable(session) if registration["available"] else {"ready": False}
    if not enablement["ready"]:
        result = {"status": "pending_system_enablement" if registration["available"] else "pending_system_registration", "passed": None, "isolation": isolation,
                  "registration": registration, "formal_profile_used": False, "test_source": session.source_id,
                  "enablement": enablement, "window_opened": False, "key_events_posted": False}
        (session.root / "keyboard.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
        result["registration_cleanup"] = test_input_source.stop(session)
        (session.root / "keyboard.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
        print(json.dumps({"status": result["status"], "keyboard_passed": None, "formal_profile_used": False,
                          "window_opened": False, "key_events_posted": False, "session": str(session.root)}, ensure_ascii=False))
        return
    executable = project.ROOT / "build/ime_frontend_probe"
    subprocess.run(["xcrun", "clang", "-arch", "arm64", "-fobjc-arc", "-framework", "AppKit", "-framework", "Carbon", str(project.ROOT / "ime_frontend_probe.m"), "-o", str(executable)], check=True)
    report = session.root / "keyboard.json"
    original_source=deploy.current_source()
    try:
        subprocess.run([str(executable), str(session.app), str(report), session.bundle_id, session.source_id], check=True, timeout=30)
        result = json.loads(report.read_text())
        if result.get("passed") is not None: result["passed"] = bool(result["passed"])
        if result.get("passed"):
            time.sleep(2)
            path = session.profile / "LocalInputStatistics.plist"
            data = plistlib.loads(path.read_bytes()) if path.exists() else {}
            prior_today=before.get("today",0) if before.get("day",data.get("day"))==data.get("day") else 0
            result["statistics_passed"] = data.get("total",0)-before.get("total",0) == 2 and data.get("today",0)-prior_today == 2
            result["passed"] = result["statistics_passed"]
    finally:
        test_input_source.restore_source(session,original_source)
        test_input_source.stop(session)
    if result.get("status") == "isolated input source unavailable":
        result.update(status="pending_system_registration", passed=None, isolation=isolation)
    result["formal_profile_used"] = False
    result["test_source"] = session.source_id
    report.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps({"status": result["status"], "keyboard_passed": result.get("passed"), "formal_profile_used": False, "session": str(session.root)}, ensure_ascii=False))
    if result.get("passed") is False: raise SystemExit(1)


if __name__ == "__main__":
    main()
