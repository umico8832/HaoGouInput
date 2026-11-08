import json
import os
from pathlib import Path
import subprocess

import project
from test_session import TestSession


def run():
    session=TestSession(foreground=True).prepare()
    session.lease()
    probe=session.root/"guard-ui-probe.dylib"
    subprocess.run(["xcrun","clang++","-std=c++17","-fobjc-arc","-dynamiclib","-framework","AppKit","-framework","Carbon",
                    str(project.ROOT/"input_source_guard_ui_probe.mm"),"-o",str(probe)],check=True,capture_output=True)
    subprocess.run(["codesign","--force","--sign","-","--timestamp=none",str(probe)],check=True,capture_output=True)
    helper=session.app/"Contents/Helpers/HaoGouInputGuard.app/Contents/MacOS/HaoGouInputGuard"
    report=session.root/"input-source-guard-ui.json"
    environment=os.environ.copy()
    environment.update(DYLD_INSERT_LIBRARIES=str(probe),HAOGOU_GUARD_UI_REPORT=str(report),HAOGOU_GUARD_APPEARANCE="light")
    with (session.root/"guard-ui-runtime.log").open("wb") as log:
        process=subprocess.Popen([str(helper),"--settings-test",str(session.root)],env=environment,stdout=log,stderr=log,start_new_session=True)
        try:
            process.wait(8)
            if process.returncode or not report.is_file():raise RuntimeError("Guard settings window did not complete its scoped check")
            value=json.loads(report.read_text())
            if not value.get("passed") or not value.get("activation_policy_accessory"):raise RuntimeError("Guard settings UI check failed: "+json.dumps(value))
        finally:
            if process.poll() is None:
                process.terminate()
                try:process.wait(3)
                except subprocess.TimeoutExpired:process.kill();process.wait()
    print(json.dumps({"passed":True,"report":str(report),"session":str(session.root),"scope":"settings window only; no input-source registration, selection or keyboard events"}))


if __name__=="__main__":run()
