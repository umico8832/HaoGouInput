import hashlib
import json
import os
import pathlib
import shutil
import signal
import subprocess
import time

ROOT = pathlib.Path(__file__).resolve().parent
SOURCE = ROOT / "private/core-migration-staging/SGOffPY"
PROFILE = pathlib.Path("/Users/umico/Library/Application Support/SGOff/InputMethod/SGOffPY")
CORE = "/Library/Input Methods/SGOffInput.app/Contents/MacOS/SGOffInput"
current = subprocess.check_output(["xcrun", "swift", "-e", 'import Carbon; if let s=TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(), let p=TISGetInputSourceProperty(s,kTISPropertyInputSourceID) { print(Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue()) }'], text=True).strip()
if current.startswith("dev.sgoff."): raise SystemExit("Offline source is active; profile not changed.")
for row in subprocess.check_output(["ps", "-axo", "pid=,comm="], text=True).splitlines():
    columns = row.strip().split(None, 1)
    if len(columns) == 2 and columns[1] == CORE: os.kill(int(columns[0]), signal.SIGTERM)
time.sleep(0.4)
if CORE in subprocess.check_output(["ps", "-axo", "comm="], text=True): raise SystemExit("Offline process is still running; profile not changed.")
backup = ROOT / "private/pre-migration-test-profile"
if backup.exists(): raise SystemExit("Existing migration backup requires review before reinstalling.")
os.umask(0o077)
os.rename(PROFILE, backup)
try:
    shutil.copytree(SOURCE, PROFILE)
    for source in SOURCE.rglob("*"):
        if not source.is_file(): continue
        target = PROFILE / source.relative_to(SOURCE)
        if hashlib.sha256(source.read_bytes()).digest() != hashlib.sha256(target.read_bytes()).digest(): raise RuntimeError("Core profile copy failed verification.")
except BaseException:
    if PROFILE.exists(): shutil.rmtree(PROFILE)
    os.rename(backup, PROFILE)
    raise
report = {"core_profile_installed": True, "copy_verified": True, "old_test_learning_data_removed_from_active_profile": True, "original_profile_modified": False, "private_data_exported": False}
(ROOT / "private/profile-install-report.json").write_text(json.dumps(report, indent=2))
print(json.dumps(report))
