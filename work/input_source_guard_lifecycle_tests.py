import json
import os
from pathlib import Path
import select
import subprocess
import sys
import time


def running(pid):
    result = subprocess.run(["ps", "-p", str(pid), "-o", "stat="], capture_output=True, text=True)
    return bool(result.stdout.strip())


def ready(process):
    if not select.select([process.stdout], [], [], 5)[0]: raise RuntimeError("Guard did not start promptly")
    value = json.loads(process.stdout.readline())
    if value != {"started": True, "lifecycle_only": True}: raise RuntimeError("Guard did not enter the disabled lifecycle fixture")


def run(session, executable):
    directory = session.root / "input-source-guard"
    if directory.is_symlink(): raise ValueError("Guard fixture directory must not redirect")
    directory.mkdir(mode=0o700, exist_ok=True)
    config = directory / "configuration.json"
    if config.exists() or config.is_symlink(): raise ValueError("Existing guard configuration must be preserved")
    contents = json.dumps({"schema": 1, "enabled": False, "applications": []}).encode()
    config.write_bytes(contents)
    checks = {}
    processes = []
    child = None
    session.lease()
    try:
        process = subprocess.Popen([str(executable), "--lifecycle-test", str(session.root)],
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        processes.append(process)
        ready(process)
        duplicate = subprocess.run([str(executable), "--lifecycle-test", str(session.root)],
                                   capture_output=True, timeout=5)
        checks["duplicate_instance_refused"] = duplicate.returncode == 78
        process.terminate(); process.wait(5)
        checks["normal_stop_reaped"] = not running(process.pid)
        process = subprocess.Popen([str(executable), "--lifecycle-test", str(session.root)],
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        processes.append(process)
        ready(process)
        replacement = directory / "next.json"
        replacement.write_bytes(contents)
        replacement.replace(config)
        process.wait(5)
        checks["configuration_disable_exits_and_reaps"] = not running(process.pid)
        marker = directory / "owner-fixture.json"
        marker.unlink(missing_ok=True)
        code = '''import json,subprocess,sys
from pathlib import Path
from test_session import TestSession
s=TestSession.load(sys.argv[1]);s.lease()
p=subprocess.Popen([sys.argv[2],"--lifecycle-test",str(s.root)],stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True)
if json.loads(p.stdout.readline()) != {"started":True,"lifecycle_only":True}:raise SystemExit(2)
Path(sys.argv[3]).write_text(json.dumps({"pid":p.pid}))
p.wait()
'''
        owner = subprocess.Popen([sys.executable, "-c", code, str(session.root), str(executable), str(marker)],
                                 cwd=Path(__file__).resolve().parent)
        processes.append(owner)
        deadline = time.monotonic() + 8
        while not marker.exists():
            if owner.poll() is not None or time.monotonic() > deadline: raise RuntimeError("Guard owner fixture did not initialize")
            time.sleep(.05)
        child = json.loads(marker.read_text())["pid"]
        owner.terminate(); owner.wait(5)
        deadline = time.monotonic() + 5
        while running(child) and time.monotonic() < deadline: time.sleep(.05)
        checks["owner_exit_leaves_no_orphan_or_zombie"] = not running(child)
        if not all(checks.values()): raise RuntimeError("Guard lifecycle checks failed: " + json.dumps(checks))
        return {"passed": True, "checks": checks, "input_source_selection_enabled": False}
    finally:
        for process in processes:
            if process.poll() is None:
                process.terminate()
                try: process.wait(5)
                except subprocess.TimeoutExpired: process.kill(); process.wait()
            for stream in [process.stdout, process.stderr]:
                if stream: stream.close()
        if child and running(child):
            command = subprocess.run(["ps", "-p", str(child), "-o", "comm="], capture_output=True, text=True).stdout.strip()
            if command == str(executable):
                os.kill(child, 15)
                deadline = time.monotonic() + 3
                while running(child) and time.monotonic() < deadline: time.sleep(.05)
        if config.is_file() and not config.is_symlink() and config.read_bytes() == contents: config.unlink()
        lock = directory / "lock"
        if lock.is_file() and not lock.is_symlink() and lock.stat().st_size == 0: lock.unlink()
        session.lease()
