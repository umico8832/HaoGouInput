import argparse
from contextlib import ExitStack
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
    parser.add_argument("--event-method", choices=["appkit", "cg", "cg-context", "carbon"], default="carbon")
    parser.add_argument("--transition", choices=["direct", "client"], default="direct")
    parser.add_argument("--settle-seconds", type=float, default=2)
    parser.add_argument("--no-context-activation", action="store_true")
    parser.add_argument("--no-input-method-start", action="store_true")
    parser.add_argument("--trace-input-method", action="store_true")
    args = parser.parse_args()
    if not 0 <= args.settle_seconds <= 10:
        parser.error("--settle-seconds must be between 0 and 10")
    session = TestSession.load(args.session) if args.session else TestSession(foreground=True).prepare()
    if not session.foreground: raise SystemExit("Foreground acceptance requires a foreground test session")
    report = session.root / "keyboard.json"
    original_source = deploy.current_source()
    result = {"status": "failed", "passed": False, "level": "L1", "formal_profile_used": False,
              "test_source": session.source_id, "window_opened": False, "key_events_posted": False}
    registered = False
    try:
        result["isolation"] = session.check_isolation()
        snapshot = session.profile / "LocalInputStatistics.plist"
        before = plistlib.loads(snapshot.read_bytes()) if snapshot.exists() else {"total": 0, "today": 0}
        registered = True
        result["registration"] = test_input_source.register(session)
        result["enablement"] = test_input_source.enable(session) if result["registration"]["available"] else {"ready": False}
        if not result["enablement"]["ready"]:
            result.update(status="pending_system_enablement" if result["registration"]["available"] else "pending_system_registration", passed=None)
        else:
            executable = project.ROOT / "build/ime_frontend_probe"
            subprocess.run(["xcrun", "clang", "-arch", "arm64", "-fobjc-arc", "-framework", "AppKit", "-framework", "Carbon",
                            str(project.ROOT / "ime_frontend_probe.m"), "-o", str(executable)], check=True)
            startup = {}
            with ExitStack() as stack:
                if not args.no_input_method_start:
                    startup = stack.enter_context(test_input_source.running_input_method(session, trace=args.trace_input_method))
                result.update(input_method_startup=startup, probe_started=True, window_opened=None, key_events_posted=None)
                subprocess.run([str(executable), str(session.app), str(report), session.bundle_id, session.source_id,
                                args.event_method, args.transition, str(args.settle_seconds),
                                "observe" if args.no_context_activation else "activate"], check=True, timeout=30)
                result.update(json.loads(report.read_text()))
            result["input_method_startup"] = startup
            result["passed"] = bool(result["passed"])
            if result["status"] in {"isolated input source unavailable", "isolated input source not enabled"}:
                result["client_status"] = result["status"]
                result.update(status="pending_system_enablement", passed=None)
            result["key_events_posted"] = result.get("posted_key_pairs", 0) > 0
            if result.get("window_opened"):
                result["level"] = "L2"
            if result["passed"] and startup and not startup.get("alive_through_test"):
                result.update(status="input_method_exited", passed=False)
            if result["passed"]:
                time.sleep(2)
                data = plistlib.loads(snapshot.read_bytes()) if snapshot.exists() else {}
                prior_today = before.get("today", 0) if before.get("day", data.get("day")) == data.get("day") else 0
                result["statistics_delta"] = {"total": data.get("total", 0) - before.get("total", 0),
                                              "today": data.get("today", 0) - prior_today}
                result["statistics_passed"] = result["statistics_delta"] == {"total": 2, "today": 2}
                if not result["statistics_passed"]:
                    result.update(status="statistics_failed", passed=False)
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        result.update(status="failed", passed=False, error=str(error))
    finally:
        if registered:
            try:
                test_input_source.restore_source(session, original_source)
            finally:
                result["registration_cleanup"] = test_input_source.stop(session)
        report.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps({"status": result["status"], "keyboard_passed": result.get("passed"), "formal_profile_used": False,
                      "window_opened": result.get("window_opened", False), "key_events_posted": result["key_events_posted"],
                      "session": str(session.root)}, ensure_ascii=False))
    if result.get("passed") is False:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
