import os
import argparse
import hashlib
import atexit
import pathlib
import signal
import shutil
import subprocess
import time

ROOT = pathlib.Path(__file__).resolve().parent
SOURCE = ROOT / "build/SGOffInput.app"
APP = pathlib.Path("/Library/Input Methods/SGOffInput.app")
core = APP / "Contents/MacOS/SGOffInput"
parser=argparse.ArgumentParser()
parser.add_argument("--backup-directory",type=pathlib.Path,default=ROOT/"private/pre-contacts-v0.2")
args=parser.parse_args()
profile_backup=args.backup_directory.resolve()/"SGOffPY"
if not profile_backup.is_relative_to((ROOT/"private").resolve()): raise SystemExit("The update backup must stay in the task's private directory.")
if profile_backup.exists(): raise SystemExit("The update profile backup already exists; preserve it before retrying.")
subprocess.run(["codesign", "--verify", "--deep", "--strict", str(SOURCE)], check=True)
def current_source():
    return subprocess.check_output(["xcrun", "swift", "-e", 'import Carbon; if let s=TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(), let p=TISGetInputSourceProperty(s,kTISPropertyInputSourceID) { print(Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue()) }'], text=True).strip()

def restore_source(identifier):
    env=os.environ.copy(); env["SGOFF_RESTORE_SOURCE"]=identifier
    code='import Carbon; import Foundation; let id=ProcessInfo.processInfo.environment["SGOFF_RESTORE_SOURCE"]!; let f=[kTISPropertyInputSourceID as String:id] as CFDictionary; guard let a=TISCreateInputSourceList(f,false)?.takeRetainedValue() as? [TISInputSource], let s=a.first else { exit(3) }; exit(TISSelectInputSource(s)==0 ? 0 : 4)'
    subprocess.run(["xcrun","swift","-e",code],env=env,check=True)

current = current_source()
neutral = None
if current.startswith("dev.sgoff."):
    switch='import Carbon; import Foundation; guard let s=TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() else { exit(3) }; exit(TISSelectInputSource(s)==0 ? 0 : 4)'
    subprocess.run(["xcrun","swift","-e",switch],check=True)
    neutral = current_source()
    def restore_after_update():
        if current_source()==neutral: restore_source(current)
    atexit.register(restore_after_update)
    time.sleep(1.2)
    print("Temporarily switched to a system keyboard layout for this update.")
settings_core=APP/"Contents/SGOffPreference.app/Contents/MacOS/SGOffPreference"
for row in subprocess.check_output(["ps", "-axo", "pid=,comm="], text=True).splitlines():
    columns = row.strip().split(None, 1)
    if len(columns) == 2 and columns[1] in {str(core),str(settings_core)}: os.kill(int(columns[0]), signal.SIGTERM)
time.sleep(0.4)
running=subprocess.check_output(["ps", "-axo", "comm="], text=True).splitlines()
if str(core) in running or str(settings_core) in running: raise SystemExit("Offline application is still running; not replacing it.")
profile=pathlib.Path.home()/"Library/Application Support/SGOff/InputMethod/SGOffPY"
subprocess.run(["ditto",str(profile),str(profile_backup)],check=True)
def profile_inventory(directory):
    return {str(p.relative_to(directory)):hashlib.sha256(p.read_bytes()).hexdigest() for p in directory.rglob("*") if p.is_file() and not p.is_symlink()}
if profile_inventory(profile)!=profile_inventory(profile_backup): raise SystemExit("Offline profile backup verification failed.")
print("Offline profile backup verified.")
backup = ROOT / "private/last-verified-install.app"
if backup.exists():
    shutil.rmtree(backup)
subprocess.run(["ditto", str(APP), str(backup)], check=True)
subprocess.run(["codesign", "--verify", "--deep", "--strict", str(backup)], check=True)
staged = ROOT / "private/staged-install.app"
if staged.exists(): shutil.rmtree(staged)
subprocess.run(["ditto", str(SOURCE), str(staged)], check=True)
subprocess.run(["codesign", "--verify", "--deep", "--strict", str(staged)], check=True)
parked = ROOT / "private/parked-test-contents"
if parked.exists(): raise SystemExit("An incomplete test-copy update needs recovery before another update.")
os.rename(APP / "Contents", parked)
try:
    os.rename(staged / "Contents", APP / "Contents")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(APP)], check=True)
except BaseException:
    if (APP / "Contents").exists(): shutil.rmtree(APP / "Contents")
    os.rename(parked, APP / "Contents")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(APP)], check=True)
    raise
shutil.rmtree(parked)
shutil.rmtree(staged)
if neutral is not None and current_source()==neutral:
    restore_source(current)
    print("Previous offline input source restored.")
print("Verified isolated test application installed; original application untouched.")
