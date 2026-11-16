import argparse
import json
import selectors
import subprocess
import time

import deploy
import project
import release
from test_session import TestSession
import test_input_source


def main():
    parser = argparse.ArgumentParser(description="通过真实输入法菜单验收设置与统计入口，会打开和关闭设置窗口。")
    parser.add_argument("--session", help="复用隔离前台测试会话")
    args = parser.parse_args()
    session=TestSession.load(args.session) if args.session else TestSession(foreground=True).prepare()
    if not session.foreground: raise SystemExit("Foreground menu acceptance requires a foreground test session")
    session.check_isolation()
    executable = project.ROOT / "build/menu-launch-smoke"
    subprocess.run(["xcrun", "swiftc", str(project.ROOT / "menu_launch_smoke.swift"), "-o", str(executable)], check=True)
    preflight = json.loads(subprocess.check_output([str(executable), "preflight", session.settings_id], text=True))
    if not all(preflight.values()):
        report = {"status": "pending_accessibility" if not preflight["accessibility"] else "pending_builtin_display",
                  "passed": None, "formal_profile_used": False, "session": str(session.root), "preflight": preflight}
        (session.root / "menu.json").write_text(json.dumps(report, indent=2) + "\n")
        print(json.dumps(report)); return
    availability=test_input_source.register(session)
    enablement=test_input_source.enable(session) if availability["available"] else {"ready":False}
    if not enablement["ready"]:
        report={"status":"pending_system_enablement" if availability["available"] else "pending_system_registration","passed":None,"formal_profile_used":False,"session":str(session.root),"enablement":enablement}
        report["registration_cleanup"]=test_input_source.stop(session)
        (session.root/"menu.json").write_text(json.dumps(report,indent=2)+"\n")
        print(json.dumps(report));return
    client_executable = project.ROOT / "build/menu-focus-client"
    subprocess.run(["xcrun", "swiftc", str(project.ROOT / "menu_focus_client.swift"), "-o", str(client_executable)], check=True)

    def call(action):
        return subprocess.check_output([str(executable), action, session.settings_id, session.source_id], text=True).strip()

    def state():
        return json.loads(call("page"))

    def await_state(windows, title=None):
        deadline = time.monotonic() + 7
        while time.monotonic() < deadline:
            observed = state()
            if observed["windows"] == windows and (title is None or observed["title"] == title):
                time.sleep(0.5)
                if state() == observed:
                    return observed
            time.sleep(0.2)
        raise RuntimeError("Settings window did not reach the requested state")

    results = []
    original_source=deploy.current_source()
    client = subprocess.Popen([str(client_executable), session.source_id,session.settings_id], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    try:
        with selectors.DefaultSelector() as selector:
            selector.register(client.stdout, selectors.EVENT_READ)
            for action, after_close in [("settings", False), ("statistics", False), ("settings", False), ("statistics", True), ("settings", True)]:
                if after_close:
                    call("close")
                    await_state(0)
                client.stdin.write("focus\n")
                client.stdin.flush()
                if not selector.select(5) or client.stdout.readline().strip() != "ready":
                    raise RuntimeError("Test input client did not acquire focus")
                call("menu")
                deadline = time.monotonic() + 3
                while True:
                    pressed = subprocess.run([str(executable), action, session.settings_id, session.source_id], stdout=subprocess.DEVNULL)
                    if pressed.returncode == 0:
                        break
                    if pressed.returncode != 4 or time.monotonic() >= deadline:
                        raise RuntimeError("Requested input menu item was unavailable")
                    time.sleep(0.1)
                observed = await_state(1, "输入统计" if action == "statistics" else None)
                result = {"action": action, "after_close": after_close, **observed, "passed": True}
                results.append(result)
                print(json.dumps(result), flush=True)
    finally:
        try:
            if client.poll() is None:
                try:
                    client.stdin.write("quit\n")
                    client.stdin.flush()
                except BrokenPipeError: pass
                try: client.wait(3)
                except subprocess.TimeoutExpired:
                    client.terminate()
                    try: client.wait(3)
                    except subprocess.TimeoutExpired: client.kill();client.wait()
        finally:
            test_input_source.restore_source(session,original_source)
            test_input_source.stop(session)
    report = {
        "input_source": session.source_id,
        "settings_identifier": session.settings_id,
        "formal_profile_used":False,
        "live_menu_actions": results,
        "build_hashes": release.build_hashes(),
        "passed": True,
    }
    (session.root / "menu.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
