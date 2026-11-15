import json
import argparse
import os
import subprocess
import time
import plistlib
import project
from test_session import TestSession,stop_process


def run(session=None):
    session=session or TestSession().prepare()
    if session.foreground:raise ValueError("Settings regression requires a background test session")
    preferences=session.profile/"UserPreferences.plist"
    values=plistlib.loads(preferences.read_bytes())
    values.update(keyAppearanceMode="1",keySkinPath="/nonexistent/test-skin",keySkinEncryptMD5="synthetic-disabled-paid-skin")
    preferences.write_bytes(plistlib.dumps(values))
    session.check_isolation()
    main=session.compile_probe("local-settings-probe.dylib",["local_settings_probe.mm"])
    prefs=session.compile_probe("local-settings-ui-probe.dylib",["local_settings_probe.mm"],preferences=True)
    legacy=session.compile_probe("local-settings-legacy-probe.dylib",["local_settings_probe.mm","preferences_ui_probe.mm"],preferences=True)
    results={}
    for name,phase in [("main","main"),("restart","restart"),("preferences_legacy","preferences"),("preferences","preferences")]:
        path=session.root/(name+"-settings.json")
        path.unlink(missing_ok=True)
        env={"HAOGOU_SETTINGS_PHASE":phase,"HAOGOU_SETTINGS_REPORT":str(path)}
        if phase=="preferences":
            env.update(HAOGOU_NEW_SETTINGS="0" if name=="preferences_legacy" else "1",SGOFF_UI_TEST_REPORT=str(session.root/"settings-pages.json"),SGOFF_SETTINGS_TAB="1")
        probe=legacy if name=="preferences_legacy" else prefs if phase=="preferences" else main
        value=session.launch([path],probe=probe,preferences=phase=="preferences",environment=env)[0]
        if not value.get("passed"):raise RuntimeError("Local settings failed: "+json.dumps(value,ensure_ascii=False))
        results[name]=value
    pair=session.root/"paired-main.json"
    ready=pair.with_name(pair.name+".ready")
    pair.unlink(missing_ok=True);ready.unlink(missing_ok=True)
    env=os.environ.copy();env.update(DYLD_INSERT_LIBRARIES=str(main),HAOGOU_SETTINGS_PHASE="watch",HAOGOU_SETTINGS_REPORT=str(pair))
    with (session.root/"paired-main.log").open("wb") as log:
        process=subprocess.Popen([str(session.app/"Contents/MacOS/HaoGouInput")],env=env,stdout=log,stderr=log,start_new_session=True)
        try:
            deadline=time.monotonic()+20
            while not ready.exists():
                if process.poll() is not None or time.monotonic()>deadline:raise RuntimeError("Paired settings main process did not initialize")
                time.sleep(.1)
            ui=session.root/"paired-preferences.json";ui.unlink(missing_ok=True)
            result=session.launch([ui],probe=prefs,preferences=True,environment={"HAOGOU_NEW_SETTINGS":"1","HAOGOU_SETTINGS_PHASE":"preferences","HAOGOU_SETTINGS_REPORT":str(ui),"SGOFF_SETTINGS_TAB":"1"})[0]
            if not result["passed"]:raise RuntimeError("Paired preference action failed")
            while not pair.exists():
                if process.poll() is not None or time.monotonic()>deadline:raise RuntimeError("Paired preference update did not arrive")
                time.sleep(.1)
            results["paired"]=json.loads(pair.read_text())
            if not results["paired"]["passed"]:raise RuntimeError("Preference notification did not update the input process language setting")
        finally:stop_process(process)
    result={"passed":True,"level":"L1","results":results,"session":str(session.root),"personal_data_used":False,
            "limitations":["Language notification uses the production local settings save chain; physical SwiftUI control interaction is not exercised"]}
    (project.ROOT/"build/settings-verification.json").write_text(json.dumps(result,ensure_ascii=False,indent=2)+"\n")
    return result


if __name__=="__main__":
    parser=argparse.ArgumentParser();parser.add_argument("--session")
    args=parser.parse_args()
    print(json.dumps(run(TestSession.load(args.session) if args.session else None),ensure_ascii=False,indent=2))
