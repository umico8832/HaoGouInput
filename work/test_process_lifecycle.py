import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

import project
from test_session import TestSession
from development_hygiene import processes


def run():
    session=TestSession().prepare()
    probe=session.compile_probe("lifecycle-guard.dylib",["test_guard_probe.mm"])
    marker=session.root/"controller-child.json"
    report=session.root/"lifecycle-isolation.json"
    code='''import json,os,subprocess,sys
from pathlib import Path
from test_session import TestSession
s=TestSession.load(sys.argv[1]);s.lease()
env=os.environ.copy();env.update(DYLD_INSERT_LIBRARIES=sys.argv[2],HAOGOU_GUARD_REPORT=sys.argv[3])
with (s.root/"lifecycle-runtime.log").open("wb") as log:
 p=subprocess.Popen([str(s.app/"Contents/MacOS/HaoGouInput")],env=env,stdout=log,stderr=log,start_new_session=True)
 Path(sys.argv[4]).write_text(json.dumps({"pid":p.pid}))
 p.wait()
'''
    controller=subprocess.Popen([sys.executable,"-c",code,str(session.root),str(probe),str(report),str(marker)],cwd=project.ROOT)
    child=None
    try:
        deadline=time.monotonic()+20
        while not report.exists():
            if controller.poll() is not None or time.monotonic()>deadline:raise RuntimeError("Lifecycle test did not initialize")
            time.sleep(.1)
        child=json.loads(marker.read_text())["pid"]
        if not json.loads(report.read_text())["passed"]:raise RuntimeError("Lifecycle fixture isolation failed")
        controller.terminate();controller.wait(5)
        deadline=time.monotonic()+5
        while any(row["pid"]==child for row in processes()) and time.monotonic()<deadline:time.sleep(.1)
        survived=any(row["pid"]==child for row in processes())
        result={"passed":not survived,"owner_termination_exits_test_process":not survived,
                "orphan_or_zombie_remaining":survived,"production_processes_modified":False}
        if survived:raise RuntimeError("Test input process survived its controller")
        (project.ROOT/"build/lifecycle-verification.json").write_text(json.dumps(result,indent=2)+"\n")
        return result
    finally:
        if controller.poll() is None:controller.terminate();controller.wait(5)
        if child:
            for row in processes():
                if row["pid"]==child and row["program"]==str(session.app/"Contents/MacOS/HaoGouInput"):
                    try:os.kill(child,signal.SIGTERM)
                    except ProcessLookupError:pass


if __name__=="__main__":print(json.dumps(run(),ensure_ascii=False,indent=2))
