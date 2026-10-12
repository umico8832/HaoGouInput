import json
import os
import pathlib
import plistlib
import subprocess
import time

import run_contacts_tests

ROOT=pathlib.Path(__file__).resolve().parent
TEST=ROOT/"private/layout-tests-v0.4"
APP=TEST/"SGOffPreference.app"
TEST.mkdir(mode=0o700)
source=ROOT/"build/SGOffInput.app/Contents/SGOffPreference.app"
subprocess.run(["ditto",str(source),str(APP)],check=True)
shim=APP/"Contents/Frameworks/SGOffPrefs.dylib"
exe=APP/"Contents/MacOS/SGOffPreference"
for path in [exe,shim]: run_contacts_tests.patch_test_namespace(path)
info=APP/"Contents/Info.plist"
d=plistlib.loads(info.read_bytes()); d["CFBundleIdentifier"]="dev.sgtct.SGOffPreference"
info.write_bytes(plistlib.dumps(d,sort_keys=False))
for path in [shim,APP]: run_contacts_tests.sign(path)
subprocess.run(["codesign","--verify","--deep","--strict",str(APP)],check=True)
profile=pathlib.Path.home()/"Library/Application Support/SGTct/InputMethod/SGTctPY"
assert profile.exists()
preferences=profile/"UserPreferences.plist"
(TEST/"synthetic-preferences-before.plist").write_bytes(preferences.read_bytes())
values=plistlib.loads(preferences.read_bytes()); values["keyPreferenceTab"]="4"
preferences.write_bytes(plistlib.dumps(values))
probe=TEST/"settings-layout-probe.dylib"
subprocess.run(["xcrun","clang++","-arch","arm64","-std=c++17","-fobjc-arc","-dynamiclib","-framework","Foundation","-framework","AppKit","-framework","AddressBook",
                "-Wl,-needed_library,"+str(shim),"-Wl,-rpath,"+str(shim.parent),str(ROOT/"contacts_probe.mm"),str(ROOT/"preferences_ui_probe.mm"),"-o",str(probe)],check=True)
run_contacts_tests.sign(probe)
report=TEST/"layout-ui.json"; contacts=TEST/"layout-contacts.json"
env=os.environ.copy()
env.update(DYLD_INSERT_LIBRARIES=str(probe),SGOFF_UI_TEST_REPORT=str(report),SGOFF_CONTACTS_REPORT=str(contacts),SGOFF_CONTACTS_PREFS="1",SGOFF_LAYOUT_TEST="1",SGOFF_SETTINGS_TAB="1")
with (TEST/"settings-runtime.log").open("wb") as log:
    process=subprocess.Popen([str(exe),"-SGPreferences","-1"],env=env,cwd=str(exe.parent),stdout=log,stderr=log,start_new_session=True)
    try:
        deadline=time.monotonic()+25
        while time.monotonic()<deadline:
            if process.poll() is not None: raise RuntimeError("Layout test exited: "+str(process.returncode))
            if report.exists() and contacts.exists():
                pages=json.loads(report.read_text())
                if len(pages)==10: break
            time.sleep(0.2)
        else: raise RuntimeError("Layout test did not finish")
        contact=json.loads(contacts.read_text())
        assert contact["passed"] and contact["address_book_calls_after_legacy_paths"]==0
        assert all(p["toolbar_labels"]==["字数统计","常用","按键","高级"] for p in pages)
        assert all(p["window_width"]==540 and p["content_width"]==540 for p in pages)
        assert all(p["min_content_width"]==540 and p["max_content_width"]==540 for p in pages)
        assert all(abs(p["window_left"]-pages[0]["window_left"])<0.5 and abs(p["window_top"]-pages[0]["window_top"])<0.5 for p in pages)
        assert all(not p["unexpected_remote_labels"] for p in pages)
        assert all(p.get("statistics_controls_within_bounds",True) for p in pages)
        assert len({p["window_height"] for p in pages})>1
        summary={"passed":True,"pages":["字数统计","常用","按键","高级"],"switches_checked":10,"window_width_points":540,
                 "page_heights_points":{p["toolbar_label"]:p["window_height"] for p in pages},"left_and_top_edges_stable":True,
                 "appearance_tab_removed":True,"statistics_controls_within_bounds":True,"contacts_calls":0,"contacts_guard_passed":True}
        (TEST/"summary.json").write_text(json.dumps(summary,ensure_ascii=False,indent=2))
        print(json.dumps(summary,ensure_ascii=False),flush=True)
    finally:
        if process.poll() is None: process.terminate()
        try: process.wait(timeout=5)
        except subprocess.TimeoutExpired: process.kill(); process.wait()
        preferences.write_bytes((TEST/"synthetic-preferences-before.plist").read_bytes())
