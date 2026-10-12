import argparse
import json
import selectors
import subprocess
import time

import deploy
import project
import release


def main():
    parser = argparse.ArgumentParser(description="通过真实输入法菜单验收设置与统计入口，会打开和关闭设置窗口。")
    parser.add_argument("--source", default="dev.sgoff.inputmethod.sogou.pinyin")
    parser.add_argument("--settings", default="dev.sgoff.SGOffPreference")
    args = parser.parse_args()
    if deploy.current_source() != args.source:
        raise SystemExit("Selected input source differs from the test target")
    executable = project.ROOT / "build/menu-launch-smoke"
    subprocess.run(["xcrun", "swiftc", str(project.ROOT / "menu_launch_smoke.swift"), "-o", str(executable)], check=True)
    client_executable = project.ROOT / "build/menu-focus-client"
    subprocess.run(["xcrun", "swiftc", str(project.ROOT / "menu_focus_client.swift"), "-o", str(client_executable)], check=True)

    def call(action):
        return subprocess.check_output([str(executable), action, args.settings], text=True).strip()

    def state():
        return json.loads(call("page"))

    def await_state(expected):
        deadline = time.monotonic() + 7
        while time.monotonic() < deadline:
            if state() == expected:
                time.sleep(0.5)
                if state() == expected:
                    return expected
            time.sleep(0.2)
        raise RuntimeError("Settings window did not reach the requested state")

    results = []
    client = subprocess.Popen([str(client_executable), args.source], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    try:
        with selectors.DefaultSelector() as selector:
            selector.register(client.stdout, selectors.EVENT_READ)
            for action, after_close in [("settings", False), ("statistics", False), ("settings", False), ("statistics", True), ("settings", True)]:
                if after_close:
                    call("close")
                    await_state({"windows": 0, "page": "none"})
                client.stdin.write("focus\n")
                client.stdin.flush()
                if not selector.select(5) or client.stdout.readline().strip() != "ready":
                    raise RuntimeError("Test input client did not acquire focus")
                call("menu")
                deadline = time.monotonic() + 3
                while True:
                    pressed = subprocess.run([str(executable), action, args.settings], stdout=subprocess.DEVNULL)
                    if pressed.returncode == 0:
                        break
                    if pressed.returncode != 4 or time.monotonic() >= deadline:
                        raise RuntimeError("Requested input menu item was unavailable")
                    time.sleep(0.1)
                observed = await_state({"windows": 1, "page": action})
                result = {"action": action, "after_close": after_close, **observed, "passed": True}
                results.append(result)
                print(json.dumps(result), flush=True)
    finally:
        if client.poll() is None:
            client.stdin.write("quit\n")
            client.stdin.flush()
            try:
                client.wait(3)
            except subprocess.TimeoutExpired:
                client.terminate()
                client.wait(3)
    report = {
        "input_source": args.source,
        "settings_identifier": args.settings,
        "live_menu_actions": results,
        "build_hashes": release.build_hashes(),
        "passed": True,
    }
    (project.ROOT / "build/menu-launch-validation.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
