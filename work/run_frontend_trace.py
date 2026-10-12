import os
import pathlib
import signal
import subprocess
import time

ROOT = pathlib.Path(__file__).resolve().parent
APP = pathlib.Path("/Library/Input Methods/SGOffInput.app")
core = APP / "Contents/MacOS/SGOffInput"
current = subprocess.check_output(["xcrun", "swift", "-e", 'import Carbon; if let s=TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(), let p=TISGetInputSourceProperty(s,kTISPropertyInputSourceID) { print(Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue()) }'], text=True).strip()
if current.startswith("dev.sgoff."):
    raise SystemExit("Offline input source is active; switch to the original before restarting the test copy.")
for row in subprocess.check_output(["ps", "-axo", "pid=,comm="], text=True).splitlines():
    columns = row.strip().split(None, 1)
    if len(columns) == 2 and columns[1] == str(core):
        os.kill(int(columns[0]), signal.SIGTERM)
time.sleep(0.5)
environment = os.environ.copy()
environment["DYLD_INSERT_LIBRARIES"] = str(ROOT / "frontend_trace.dylib")
environment["SGOFF_FRONTEND_REPORT"] = str(ROOT / "private/frontend-trace.json")
report = pathlib.Path(environment["SGOFF_FRONTEND_REPORT"])
if report.exists(): report.unlink()
with (ROOT / "private/frontend-trace-runtime.log").open("wb") as stream:
    process = subprocess.Popen([str(core)], env=environment, stdout=stream, stderr=stream, start_new_session=True)
(ROOT / "private/frontend-trace.pid").write_text(str(process.pid))
print("Diagnostic copy PID:", process.pid)
