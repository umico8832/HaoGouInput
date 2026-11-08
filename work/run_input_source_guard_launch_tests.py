import json
import plistlib
import subprocess
import threading
import time
from pathlib import Path

import project
import build_input_source_guard
from test_session import TestSession,sign


def run(picker_mode=None):
    session=TestSession(foreground=True).prepare()
    session.lease()
    helper=session.app/"Contents/Helpers/HaoGouInputGuard.app"
    child_report=session.root/"input-source-guard-ui.json"
    if picker_mode == "select":
        fixture=session.root/"picker-applications/GuardFixture.app/Contents"
        fixture.mkdir(parents=True)
        (fixture/"Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier":"dev."+session.namespace.lower()+"t.guardfixture", "CFBundleName":"GuardFixture", "CFBundlePackageType":"APPL", "CFBundleVersion":"1"}))
    child_probe=session.root/"guard-window-probe.dylib"
    subprocess.run(["xcrun","clang++","-std=c++17","-fobjc-arc","-dynamiclib","-framework","AppKit","-framework","Carbon",
                    str(project.ROOT/"input_source_guard_ui_probe.mm"),"-o",str(child_probe)],check=True,capture_output=True)
    sign(child_probe)
    subprocess.run(["xcrun","swiftc","-swift-version","5","-target","arm64-apple-macos13.0","-import-objc-header",str(project.ROOT/"input_source_guard_platform.h"),
        *[str(project.ROOT/name) for name in build_input_source_guard.COMMON+["input_source_guard_production_main.swift"]],
        str(project.ROOT/"build/input-source-guard/guard-platform.o"),"-Xlinker","-needed_library","-Xlinker",str(child_probe),
        "-o",str(helper/"Contents/MacOS/HaoGouInputGuard")],check=True,capture_output=True,text=True)
    info=helper/"Contents/Info.plist";metadata=plistlib.loads(info.read_bytes())
    metadata["HaoGouDevelopmentUIReport"]=str(child_report);info.write_bytes(plistlib.dumps(metadata))
    if picker_mode:metadata["HaoGouDevelopmentPickerMode"]=picker_mode
    info.write_bytes(plistlib.dumps(metadata))
    sign(helper)
    sign(session.app)
    probe=session.compile_probe("guard-launch-chain.dylib",["input_source_guard_launch_probe.mm"],preferences=True)
    selector=None
    if picker_mode == "select":
        selector=project.ROOT/"build/input-source-guard/picker-accessibility"
        subprocess.run(["xcrun","swiftc",str(project.ROOT/"input_source_guard_picker_accessibility.swift"),"-o",str(selector)],check=True,capture_output=True)
        def confirm():
            progress=Path(str(child_report)+".progress")
            deadline=time.monotonic()+20
            while time.monotonic()<deadline:
                if progress.exists():
                    time.sleep(0.3)
                    result=subprocess.run([str(selector),progress.read_text(),str(helper/"Contents/MacOS/HaoGouInputGuard")],capture_output=True,text=True)
                    (session.root/"picker-accessibility.json").write_text(json.dumps({"returncode":result.returncode,"result":result.stdout}))
                    return
                time.sleep(0.1)
        selector_thread=threading.Thread(target=confirm)
        selector_thread.start()
    parent_report=session.root/"guard-launch-chain.json"
    try:
        parent,child=session.launch([parent_report,child_report],probe=probe,preferences=True,environment={"SGOFF_SETTINGS_TAB":"1","HAOGOU_TEST_QUIET_STARTUP":"1"})
        if not parent.get("passed") or not child.get("passed"):raise RuntimeError("Actual sandboxed launch chain failed: "+json.dumps(parent))
    finally:
        if selector:selector_thread.join(1)
        executable=str(helper/"Contents/MacOS/HaoGouInputGuard")
        for row in subprocess.check_output(["ps","-axo","pid=,comm="],text=True).splitlines():
            values=row.strip().split(None,1)
            if len(values)==2 and values[1]==executable:
                import os,signal
                os.kill(int(values[0]),signal.SIGTERM)
    result={"passed":True,"parent":parent,"child":child,"session":str(session.root),"scope":"actual NSWorkspace launch from sandboxed native settings; isolated metadata and window only"}
    (project.ROOT/"build/input-source-guard/launch-chain-verification.json").write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n')
    return result


if __name__=="__main__":
    import argparse
    parser=argparse.ArgumentParser()
    parser.add_argument("--picker-mode",choices=["observe","select"])
    args=parser.parse_args()
    print(json.dumps(run(args.picker_mode),ensure_ascii=False,indent=2))
