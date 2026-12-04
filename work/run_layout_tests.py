import json
import os
import pathlib
import plistlib
import subprocess
import time

import project
import run_contacts_tests
from test_session import stop_process

ROOT = project.ROOT


def run(test, profile):
    test = test / "layout"
    test.mkdir(mode=0o700)
    app = test / "HaoGouSettings.app"
    source = run_contacts_tests.SESSION.settings
    subprocess.run(["ditto", str(source), str(app)], check=True)
    shim = app / "Contents/Frameworks/HaoGouPrefs.dylib"
    exe = app / "Contents/MacOS/HaoGouSettings"
    for path in [exe, shim]:
        run_contacts_tests.patch_test_namespace(path)
    info = app / "Contents/Info.plist"
    data = plistlib.loads(info.read_bytes())
    data["CFBundleIdentifier"] = run_contacts_tests.SESSION.settings_id
    info.write_bytes(plistlib.dumps(data, sort_keys=False))
    for path in [shim, app]:
        run_contacts_tests.sign(path)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    preferences = profile / "UserPreferences.plist"
    before = preferences.read_bytes()
    values = plistlib.loads(before)
    values["keyPreferenceTab"] = "4"
    preferences.write_bytes(plistlib.dumps(values))
    probe = test / "settings-layout-probe.dylib"
    subprocess.run(["xcrun", "clang++", "-arch", "arm64", "-std=c++17", "-fobjc-arc", "-dynamiclib", "-framework", "Foundation", "-framework", "AppKit", "-framework", "AddressBook", "-Wl,-needed_library,"+str(shim), "-Wl,-rpath,"+str(shim.parent), str(ROOT/"contacts_probe.mm"), str(ROOT/"preferences_ui_probe.mm"), "-o", str(probe)], check=True)
    run_contacts_tests.sign(probe)
    report = test / "layout-ui.json"
    contacts = test / "layout-contacts.json"
    env = os.environ.copy()
    env.update(DYLD_INSERT_LIBRARIES=str(probe), HAOGOU_NEW_SETTINGS="0", SGOFF_UI_TEST_REPORT=str(report), SGOFF_CONTACTS_REPORT=str(contacts), SGOFF_CONTACTS_PREFS="1", SGOFF_LAYOUT_TEST="1", SGOFF_SETTINGS_TAB="1")
    with (test/"settings-runtime.log").open("wb") as log:
        process = subprocess.Popen([str(exe), "-SGPreferences", "-1"], env=env, cwd=str(exe.parent), stdout=log, stderr=log, start_new_session=True)
        try:
            deadline = time.monotonic()+25
            while time.monotonic()<deadline:
                if process.poll() is not None:
                    raise RuntimeError("Layout test exited: "+str(process.returncode))
                if report.exists() and contacts.exists():
                    pages = json.loads(report.read_text())
                    if len(pages)==10:
                        break
                time.sleep(0.2)
            else:
                raise RuntimeError("Layout test did not finish")
            contact = json.loads(contacts.read_text())
            assert contact["passed"] and contact["address_book_calls_after_legacy_paths"]==0
            assert all(p["toolbar_labels"]==["字数统计", "常用", "按键", "高级"] for p in pages)
            assert all(p["window_width"]==540 and p["content_width"]==540 for p in pages)
            assert all(p["min_content_width"] == p["max_content_width"] == 540 for p in pages)
            assert all(p["min_content_height"] == p["max_content_height"] == p["content_height"] for p in pages)
            assert all(not p["resizable"] and p["minimizable"] and not p["zoom_enabled"] for p in pages)
            assert all(p["all_controls_within_document"] for p in pages)
            gaps = {p["toolbar_label"]: p["largest_internal_vertical_gap"] for p in pages}
            assert all(gap <= 40 for gap in gaps.values()), gaps
            assert all(abs(p["window_left"]-pages[0]["window_left"])<0.5 and abs(p["window_top"]-pages[0]["window_top"])<0.5 for p in pages)
            assert all(not p["unexpected_remote_labels"] for p in pages)
            assert all(p["speed_setting_removed"] for p in pages)
            assert all(p["interface_controls"]==(1 if p["index"]==1 else 0) and p["titlebar_accessories"]==0 for p in pages)
            assert all(p.get("statistics_controls_within_bounds", True) for p in pages)
            assert all(p["window_height"] == pages[0]["window_height"] for p in pages)
            summary = {
                "passed": True, "pages": ["字数统计", "常用", "按键", "高级"], "switches_checked": len(pages),
                "window_size_points": [pages[0]["window_width"], pages[0]["window_height"]], "resizable": False,
                "all_controls_within_document": True,
                "largest_internal_vertical_gap": max(p["largest_internal_vertical_gap"] for p in pages),
                "left_and_top_edges_stable": True, "appearance_tab_removed": True,
                "statistics_controls_within_bounds": True, "contacts_calls": 0,
            }
            (test/"summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2))
            print(json.dumps(summary, ensure_ascii=False), flush=True)
            return summary
        finally:
            stop_process(process)
            preferences.write_bytes(before)


if __name__ == "__main__":
    run_contacts_tests.prepare()
    run(run_contacts_tests.TEST, run_contacts_tests.PROFILE)
