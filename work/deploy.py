import atexit
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import time

import project
import release

ROOT = project.ROOT
INSTALL = Path.home()/"Library/Input Methods/HaoGouInput.app"
OLD_ROOT = Path.home()/"Library/Application Support/SGOff"
NEW_ROOT = Path.home()/"Library/Application Support/HaoGouInput"
BACKUP = ROOT/"private/pre-haogou-v0.4"


def files(directory):
    return {str(p.relative_to(directory)):release.digest(p) for p in directory.rglob("*")
            if p.is_file() and not p.is_symlink()}


def swift(code):
    return subprocess.check_output(["xcrun", "swift", "-e", code], text=True).strip()


def current_source():
    return swift('import Carbon; if let s=TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(), let p=TISGetInputSourceProperty(s,kTISPropertyInputSourceID) { print(Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue()) }')


def select_source(identifier):
    code='import Carbon; import Foundation; let id=CommandLine.arguments[1]; let f=[kTISPropertyInputSourceID as String:id] as CFDictionary; guard let a=TISCreateInputSourceList(f,false)?.takeRetainedValue() as? [TISInputSource], let s=a.first else { exit(3) }; exit(TISSelectInputSource(s)==0 ? 0 : 4)'
    subprocess.run(["xcrun", "swift", "-e", code, identifier], check=True)


def main():
    report=json.loads((ROOT/"build/verification.json").read_text())
    if report["build_hashes"]!=release.build_hashes(): raise SystemExit("Build changed since verification")
    if INSTALL.exists() or NEW_ROOT.exists() or OLD_ROOT.is_symlink():
        raise SystemExit("Migration target already exists; preserve it and review deployment state before retrying")
    if not OLD_ROOT.is_dir() or not (OLD_ROOT/"InputMethod/SGOffPY").is_dir():
        raise SystemExit("Expected existing offline profile not found")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(project.APP)], check=True)
    selected=current_source()
    neutral=None
    if selected.startswith("dev.sgoff."):
        swift('import Carbon; guard let s=TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() else { exit(3) }; exit(TISSelectInputSource(s)==0 ? 0 : 4)')
        neutral=current_source()
        time.sleep(1.5)
    def restore():
        if neutral and current_source()==neutral:
            select_source(selected)
    atexit.register(restore)
    old_app=Path('/Library/Input Methods/SGOffInput.app')
    executables={str(old_app/'Contents/MacOS/SGOffInput'),str(old_app/'Contents/SGOffPreference.app/Contents/MacOS/SGOffPreference')}
    for row in subprocess.check_output(['ps','-axo','pid=,comm='],text=True).splitlines():
        fields=row.strip().split(None,1)
        if len(fields)==2 and fields[1] in executables: os.kill(int(fields[0]),signal.SIGTERM)
    deadline=time.monotonic()+5
    while time.monotonic()<deadline:
        running=set(subprocess.check_output(['ps','-axo','comm='],text=True).splitlines())
        if not running & executables: break
        time.sleep(0.2)
    else: raise SystemExit('Offline processes did not stop; no data migration performed')

    original=files(OLD_ROOT)
    staged=BACKUP/'staged-HaoGouInput-data'
    staged_app=BACKUP/'staged-HaoGouInput.app'
    preserved=BACKUP/'live-SGOff-root'
    if any(p.exists() for p in [staged,staged_app,preserved]): raise SystemExit('Existing deployment staging must be preserved before retrying')
    subprocess.run(['ditto',str(OLD_ROOT),str(staged)],check=True)
    if files(staged)!=original: raise SystemExit('Profile clone verification failed')
    (staged/'InputMethod/SGOffPY').rename(staged/'InputMethod/HaoGouPY')
    (staged/'InputMethod/SGOffPY').symlink_to('HaoGouPY',target_is_directory=True)
    subprocess.run(['ditto',str(project.APP),str(staged_app)],check=True)
    subprocess.run(['codesign','--verify','--deep','--strict',str(staged_app)],check=True)
    INSTALL.parent.mkdir(parents=True,exist_ok=True)
    try:
        os.rename(staged,NEW_ROOT)
        os.rename(OLD_ROOT,preserved)
        OLD_ROOT.symlink_to(NEW_ROOT,target_is_directory=True)
        os.rename(staged_app,INSTALL)
        subprocess.run(['codesign','--verify','--deep','--strict',str(INSTALL)],check=True)
        mapped={key.replace('InputMethod/HaoGouPY/','InputMethod/SGOffPY/'):value for key,value in files(NEW_ROOT).items()}
        if mapped!=original: raise RuntimeError('Migrated data differs from the preserved profile')
    except BaseException:
        if INSTALL.exists(): shutil.rmtree(INSTALL)
        if OLD_ROOT.is_symlink(): OLD_ROOT.unlink()
        if preserved.exists() and not OLD_ROOT.exists(): preserved.rename(OLD_ROOT)
        if NEW_ROOT.exists(): NEW_ROOT.rename(BACKUP/'failed-HaoGouInput-data')
        raise
    result={'installed_app':str(INSTALL),'profile':str(project.PROFILE),'legacy_profile_alias':str(OLD_ROOT),
            'profile_files_verified':len(original),'profile_bytes_preserved':True,
            'old_offline_app_preserved':True,'original_sogou_app_modified':False,'previous_source':selected}
    (BACKUP/'deployment.json').write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n')
    registration=subprocess.check_output(['xcrun','swift',str(ROOT/'register_input.swift'),str(INSTALL),str(BACKUP/'InputSources-before.plist')],text=True)
    result['registration']=json.loads(registration)
    (ROOT/'build/deployment.json').write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n')
    print(json.dumps(result,ensure_ascii=False,indent=2))


if __name__=='__main__': main()
