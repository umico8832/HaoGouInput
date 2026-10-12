import hashlib
import json
import os
import pathlib
import plistlib
import shutil
import subprocess
import time

import lief
import project

ROOT = pathlib.Path(__file__).resolve().parent
TEST = ROOT / ("private/verification-v"+project.CONFIG["version"]+"-"+str(time.time_ns()))
APP = TEST / "HaoGouInput.app"
SOURCE = project.APP
NAMESPACE = next("HT"+str(i).zfill(3) for i in range(1,1000) if not (pathlib.Path.home()/"Library/Application Support"/("HT"+str(i).zfill(3))).exists())
PROFILE = pathlib.Path.home() / "Library/Application Support" / NAMESPACE / "InputMethod" / (NAMESPACE+"PY")


def patch_test_namespace(path):
    fat = lief.MachO.parse(str(path))
    binary = next(b for b in fat if str(b.header.cpu_type).endswith("ARM64"))
    section = binary.get_section("__cstring")
    native = bytearray(path.read_bytes())
    cursor = 0
    count = 0
    for value in bytes(section.content).split(b"\0"):
        new = value.replace(b"dev.sgoff", b"dev.sgtct")
        new = new.replace(b"dev.haogou",b"dev.hatest")
        new = new.replace(b"/SGOff/", b"/"+NAMESPACE.encode()+b"/").replace(b"/SGOffPY", b"/"+NAMESPACE.encode()+b"PY")
        new = new.replace(b"gSGOffNotify", b"g"+NAMESPACE.encode()+b"Notify").replace(b"kSGOffNotify", b"k"+NAMESPACE.encode()+b"Notify")
        if value == b"SGOff": new = NAMESPACE.encode()
        if value == b"SGOffPY": new = NAMESPACE.encode()+b"PY"
        if len(new) != len(value): raise RuntimeError("Test namespace length changed.")
        if new != value:
            native[section.offset+cursor:section.offset+cursor+len(value)] = new
            count += 1
        cursor += len(value)+1
    path.write_bytes(native)
    return count


def sign(path):
    subprocess.run(["codesign", "--force", "--sign", "-", "--options", "0", "--timestamp=none", str(path)], check=True, capture_output=True)


def prepare():
    if TEST.exists() or PROFILE.exists(): raise RuntimeError("A previous contact test exists; preserve it before rerunning.")
    TEST.mkdir(mode=0o700)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(SOURCE)], check=True)
    subprocess.run(["ditto", str(SOURCE), str(APP)], check=True)
    pref = APP / "Contents/HaoGouSettings.app"
    for p in [APP / "Contents/MacOS/HaoGouInput", APP / "Contents/Frameworks/HaoGou.dylib",
              pref / "Contents/MacOS/HaoGouSettings", pref / "Contents/Frameworks/HaoGouPrefs.dylib"]:
        patch_test_namespace(p)
    for bundle in [APP, pref]:
        path = bundle / "Contents/Info.plist"
        d = plistlib.loads(path.read_bytes())
        d["CFBundleIdentifier"] = d["CFBundleIdentifier"].replace("dev.haogou", "dev.hatest")
        if bundle == APP:
            mode = d["ComponentInputModeDict"]["tsInputModeListKey"].pop(project.CONFIG["mode_identifier"])
            mode["TISInputSourceID"] = "dev.hatest.inputmethod.pinyin"
            d["ComponentInputModeDict"]["tsInputModeListKey"]["dev.hatest.inputmethod.pinyin"] = mode
            d["ComponentInputModeDict"]["tsVisibleInputModeOrderedArrayKey"] = ["dev.hatest.inputmethod.pinyin"]
        path.write_bytes(plistlib.dumps(d, sort_keys=False))
    for p in [pref / "Contents/Frameworks/HaoGouPrefs.dylib", pref,
              APP / "Contents/Frameworks/HaoGou.dylib", APP]: sign(p)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(APP)], check=True)
    PROFILE.mkdir(parents=True)
    values = {"keyEnableContactFunction":"1", "keyEnablePhoneCandidate":"1", "keyHasContactAuthorization":"1"}
    (PROFILE / "UserPreferences.plist").write_bytes(plistlib.dumps(values))
    for settings in [False, True]:
        shim = pref / "Contents/Frameworks/HaoGouPrefs.dylib" if settings else APP / "Contents/Frameworks/HaoGou.dylib"
        sources = [ROOT / "contacts_probe.mm", ROOT / ("preferences_ui_probe.mm" if settings else "engine_probe.mm")]
        output = TEST / ("settings-probe.dylib" if settings else "engine-contacts-probe.dylib")
        subprocess.run(["xcrun", "clang++", "-arch", "arm64", "-std=c++17", "-fobjc-arc", "-dynamiclib",
                        "-framework", "Foundation", "-framework", "AppKit", "-framework", "AddressBook",
                        "-Wl,-needed_library,"+str(shim), "-Wl,-rpath,"+str(shim.parent),
                        *map(str,sources), "-o", str(output)], check=True)
        sign(output)


def phase(name, train=False, settings=False):
    paths = {"contacts": TEST / (name+"-contacts.json"), "secondary": TEST / (name+("-ui.json" if settings else "-engine.json"))}
    for path in paths.values():
        if path.exists(): path.rename(path.with_name(path.stem+"-previous-"+str(time.time_ns())+path.suffix))
    env = os.environ.copy()
    env.update(SGOFF_CONTACTS_REPORT=str(paths["contacts"]))
    if settings:
        env.update(SGOFF_CONTACTS_PREFS="1", SGOFF_UI_TEST_REPORT=str(paths["secondary"]), SGOFF_SETTINGS_TAB="1")
        exe = APP / "Contents/HaoGouSettings.app/Contents/MacOS/HaoGouSettings"
        args = [str(exe), "-SGPreferences", "-1"]
        env["DYLD_INSERT_LIBRARIES"] = str(TEST / "settings-probe.dylib")
    else:
        env["SGOFF_TEST_REPORT"] = str(paths["secondary"])
        if train: env["SGOFF_TRAIN_LEARNING"] = "1"
        env["DYLD_INSERT_LIBRARIES"] = str(TEST / "engine-contacts-probe.dylib")
        exe = APP / "Contents/MacOS/HaoGouInput"
        args = [str(exe)]
    with (TEST / (name+"-runtime.log")).open("wb") as log:
        p = subprocess.Popen(args, env=env, cwd=str(exe.parent), stdout=log, stderr=log, start_new_session=True)
        try:
            deadline = time.monotonic()+25
            while time.monotonic()<deadline:
                if p.poll() is not None: raise RuntimeError(name+" exited: "+str(p.returncode))
                if all(path.exists() for path in paths.values()):
                    secondary = json.loads(paths["secondary"].read_text())
                    if not settings or len(secondary)==4: break
                time.sleep(0.2)
            else: raise RuntimeError(name+" did not finish")
            contact = json.loads(paths["contacts"].read_text())
            if not contact.get("passed"): raise RuntimeError(name+" contacts check failed: "+json.dumps(contact))
            if settings:
                assert len(secondary)==4 and all(not page["unexpected_remote_labels"] for page in secondary)
                summary = {"contacts_passed":True, "settings_pages_checked":4, "address_book_calls":contact["address_book_calls_after_legacy_paths"]}
            else:
                assert secondary["status"]=="completed" and ("/"+NAMESPACE+"/") in secondary["configuration_path"]
                assert all(case["accepted"] and case["selected"] and case["candidate_count"]>0 for case in secondary["cases"])
                assert secondary["cases"][0]["committed"]==("你好" if train else "倪浩") and secondary["cases"][1]["committed"]=="中国"
                assert secondary["learning_rank_after"]==0 and secondary["inet_connect_attempts"]==0
                if train: assert secondary["learning_successful_lessons"]==30 and secondary["learning_rank_before"]>0
                else: assert secondary["learning_rank_before"]==0
                summary = {"contacts_passed":True, "conversion_passed":True, "learning_rank_before":secondary["learning_rank_before"],
                           "learning_rank_after":secondary["learning_rank_after"], "address_book_calls":contact["address_book_calls_after_legacy_paths"], "network_connect_calls":secondary["inet_connect_attempts"]}
            print(json.dumps({"phase":name, **summary}),flush=True)
            return summary
        finally:
            if p.poll() is None: p.terminate()
            try: p.wait(timeout=5)
            except subprocess.TimeoutExpired: p.kill(); p.wait()


if __name__=="__main__":
    prepare()
    results = {"training":phase("training",train=True), "restart":phase("restart"), "settings":phase("settings",settings=True)}
    (TEST / "summary.json").write_text(json.dumps(results,indent=2))
