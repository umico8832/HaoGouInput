import json
import os
import pathlib
import signal
import subprocess
import time

root = pathlib.Path(__file__).resolve().parent
pid_file = root / "private/probe.pid"
if pid_file.exists():
    pid = int(pid_file.read_text())
    result = subprocess.run(["ps", "-p", str(pid), "-o", "comm="], capture_output=True, text=True)
    if result.returncode == 0:
        if str(root / "build/SGOffInput.app") not in result.stdout:
            raise SystemExit("Refusing to stop an unexpected process.")
        os.kill(pid, signal.SIGTERM)
        time.sleep(0.3)
report = root / "private/engine-probe.json"
if report.exists():
    index = len(list((root / "private").glob("engine-probe-*.json"))) + 1
    report.rename(root / f"private/engine-probe-{index}.json")
environment = os.environ.copy()
environment["DYLD_INSERT_LIBRARIES"] = str(root / "engine_probe.dylib")
environment["SGOFF_TEST_REPORT"] = str(report)
app = root / "build/SGOffInput.app"
with (root / "private/probe-runtime.log").open("wb") as log:
    process = subprocess.Popen([str(app / "Contents/MacOS/SGOffInput")], cwd=str(app / "Contents/MacOS"), env=environment, stdout=log, stderr=log, start_new_session=True)
pid_file.write_text(str(process.pid))
time.sleep(0.3)
print(json.dumps({"test_pid": process.pid, "exit_code": process.poll(), "report_pending": True}))
