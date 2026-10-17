import argparse
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import time

import app_update
import core_integrity
import project
import release

INSTALL = Path("/Library/Input Methods/SGOffInput.app")
IDENTIFIER = "dev.sgoff.inputmethod.sogou"
SOURCE_ID = IDENTIFIER + ".pinyin"
SETTINGS_ID = "dev.sgoff.SGOffPreference"
SNAPSHOTS = project.ROOT / "private/legacy-program-updates"


def update_display_name(bundle, name):
    info_path = bundle / "Contents/Info.plist"
    info = plistlib.loads(info_path.read_bytes())
    info["CFBundleDisplayName"] = name
    info_path.write_bytes(plistlib.dumps(info, sort_keys=False))
    names = {"CFBundleDisplayName": name, "CFBundleName": name}
    modes = info.get("ComponentInputModeDict", {}).get("tsInputModeListKey", {})
    for mode_id, mode in modes.items():
        names[mode_id] = name
        if mode.get("TISInputSourceID"):
            names[mode["TISInputSourceID"]] = name
    for path in (bundle / "Contents/Resources").glob("*.lproj/InfoPlist.strings"):
        values = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(path)], text=True))
        values.update(names)
        path.write_bytes(plistlib.dumps(values, sort_keys=False))


def verify_identity(app, allow_mutable_resource=False):
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    settings = plistlib.loads((app / "Contents/SGOffPreference.app/Contents/Info.plist").read_bytes())
    mode = info.get("ComponentInputModeDict", {}).get("tsInputModeListKey", {})
    if info.get("CFBundleIdentifier") != IDENTIFIER or settings.get("CFBundleIdentifier") != SETTINGS_ID:
        raise RuntimeError("Legacy input identity differs")
    if {entry.get("TISInputSourceID") for entry in mode.values()} != {SOURCE_ID}:
        raise RuntimeError("Legacy input source differs")
    if info.get("InputMethodConnectionName") != "SGOff_InputMethod_Connection":
        raise RuntimeError("Legacy input connection differs")
    base = project.CONFIG["base_version"]
    if info.get("CFBundleShortVersionString") not in {base, base.rsplit(".", 1)[0]} or info.get("CFBundleVersion") != base.rsplit(".", 1)[1]:
        raise RuntimeError("Legacy input engine version differs")
    result = subprocess.run(["codesign", "--verify", "--deep", "--strict", "--verbose=4", str(app)], capture_output=True, text=True)
    if result.returncode:
        modified = result.stdout.splitlines()
        expected = "file modified: " + str(app / "Contents/Resources/SogouImeKernelResources.bundle/SogouInput/pingback.txt")
        failure = str(app) + ": a sealed resource is missing or invalid"
        diagnostics = result.stderr.splitlines()
        recognized = all(line == failure or line.startswith(("--prepared:" + str(app) + "/Contents/", "--validated:" + str(app) + "/Contents/")) for line in diagnostics)
        if not allow_mutable_resource or modified != [expected] or failure not in diagnostics or not recognized:
            raise RuntimeError("Legacy signature validation failed")


def restore_resources(app):
    core_integrity.verify_baseline()
    relative = Path("Contents/Resources/SogouImeKernelResources.bundle")
    shutil.rmtree(app / relative)
    shutil.copytree(core_integrity.SOURCE / relative, app / relative)
    expected = {str(p.relative_to(core_integrity.SOURCE / relative)): release.digest(p)
                for p in (core_integrity.SOURCE / relative).rglob("*") if p.is_file()}
    actual = {str(p.relative_to(app / relative)): release.digest(p)
              for p in (app / relative).rglob("*") if p.is_file()}
    if expected != actual:
        raise RuntimeError("Restored engine resources differ from the pinned original")


def stage(baseline):
    app_update.plan()
    verify_identity(INSTALL, allow_mutable_resource=True)
    baseline = Path(baseline).resolve()
    if baseline.name != "HaoGouInput.app" or (project.ROOT / "private").resolve() not in baseline.parents:
        raise ValueError("Baseline must be a private HaoGou program snapshot")
    root = SNAPSHOTS / str(time.time_ns())
    root.mkdir(parents=True, mode=0o700)
    destination = root / "staged/SGOffInput.app"
    subprocess.run(["ditto", str(INSTALL), str(destination)], check=True)
    restore_resources(destination)
    pairs = [
        ("Contents/MacOS/SGOffInput", "Contents/MacOS/HaoGouInput"),
        ("Contents/SGOffPreference.app/Contents/MacOS/SGOffPreference", "Contents/HaoGouSettings.app/Contents/MacOS/HaoGouSettings"),
    ]
    for relative, latest in pairs:
        old_owner, old = core_integrity.native(destination / relative)
        before_owner, before = core_integrity.native(baseline / latest)
        new_owner, new = core_integrity.native(project.APP / latest)
        section = old.get_section("__text")
        if bytes(section.content) not in [bytes(before.get_section("__text").content), bytes(new.get_section("__text").content)]:
            raise RuntimeError("Legacy native program differs from the verified baseline")
        if section.virtual_address != new.get_section("__text").virtual_address or section.size != new.get_section("__text").size:
            raise RuntimeError("Native instruction layout differs")
        data = bytearray((destination / relative).read_bytes())
        data[section.offset:section.offset + section.size] = bytes(new.get_section("__text").content)
        (destination / relative).write_bytes(data)
    header = root / "runtime.h"
    values = {"HAOGOU_INPUT_SOURCE": SOURCE_ID, "HAOGOU_SETTINGS_BUNDLE": "SGOffPreference.app",
              "HAOGOU_SETTINGS_IDENTIFIER": SETTINGS_ID, "HAOGOU_DISPLAY_NAME": "好狗输入法"}
    header.write_text("\n".join("#define " + key + " @" + json.dumps(value, ensure_ascii=False) for key, value in values.items()) + "\n")
    for preferences in [False, True]:
        bundle = destination / "Contents/SGOffPreference.app" if preferences else destination
        library = bundle / "Contents/Frameworks" / ("SGOffPrefs.dylib" if preferences else "SGOff.dylib")
        sources = ["offline_compatibility.mm", "statistics_storage.mm", "offline_network.mm", "local_settings.mm"]
        if preferences:
            sources += ["ui_helpers.mm", "preferences_customization.mm"]
        command = ["xcrun", "clang++", "-arch", "arm64", "-mmacosx-version-min=" + project.CONFIG["minimum_macos"],
                   "-std=c++17", "-fobjc-arc", "-dynamiclib", "-include", str(header)]
        if preferences:
            command.append("-DSG_OFF_PREFERENCES=1")
        else:
            bridge=bundle/"Contents/Frameworks/HaoGouCoreBridge.dylib"
            shutil.copy2(project.APP/"Contents/Frameworks/HaoGouCoreBridge.dylib",bridge)
            command += ["-Wl,-needed_library,"+str(bridge),"-Wl,-rpath,@loader_path"]
        command += ["-framework", "Foundation", "-framework", "AppKit", "-framework", "Carbon",
                    "-install_name", "@rpath/" + library.name, *[str(project.ROOT / name) for name in sources], "-o", str(library)]
        subprocess.run(command, check=True, capture_output=True)
        info_path = bundle / "Contents/Info.plist"
        info = plistlib.loads(info_path.read_bytes())
        info.update(HaoGouProjectVersion=project.CONFIG["version"], HaoGouProjectBuild=project.CONFIG["build_number"])
        info_path.write_bytes(plistlib.dumps(info, sort_keys=False))
        subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(library)], check=True, capture_output=True)
    for bundle,new_bundle in [(destination,project.APP),(destination/"Contents/SGOffPreference.app",project.SETTINGS)]:
        display_name = project.CONFIG["display_name"] + ("设置" if bundle != destination else "")
        update_display_name(bundle, display_name)
        for name in ["sogou.icns","menubarpinyin.pdf","statusIconSogouApp.png","statusIconSogouApp@2x.png","alert_logo.png","alert_logo@2x.png"]:
            asset=new_bundle/"Contents/Resources"/name
            if asset.exists() and (bundle/"Contents/Resources"/name).exists():shutil.copy2(asset,bundle/"Contents/Resources"/name)
    import network_policy
    for name in network_policy.REMOVED_RESOURCES:
        (destination / "Contents/Resources" / name).unlink(missing_ok=True)
    for bundle in [destination / "Contents/SGOffPreference.app", destination]:
        subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(bundle)], check=True, capture_output=True)
    verify_identity(destination)
    main = json.loads((project.ROOT / "build/patch-manifest.json").read_text())
    settings = json.loads((project.ROOT / "build/settings-patch-manifest.json").read_text())
    core_integrity.verify_text(core_integrity.SOURCE / "Contents/MacOS/SogouInput", destination / pairs[0][0], main["method_patches"])
    core_integrity.verify_text(core_integrity.SOURCE / "Contents/SogouPreference.app/Contents/MacOS/SogouPreference", destination / pairs[1][0], settings["patches"])
    descriptor = {"stage": str(destination), "version": project.CONFIG["version"], "source_id": SOURCE_ID,
                  "stage_hashes": app_update.inventory(destination), "data_modified": False}
    (root / "stage.json").write_text(json.dumps(descriptor, ensure_ascii=False, indent=2) + "\n")
    return root


def replace_contents(target, source, backup, verify, before_swap=None):
    target, source, backup = map(Path, (target, source, backup))
    if target.is_symlink() or source.is_symlink() or backup.exists() or target.resolve() == source.resolve():
        raise ValueError("Unsafe contents update paths")
    if target.stat().st_dev != source.stat().st_dev or target.stat().st_dev != backup.parent.stat().st_dev:
        raise RuntimeError("Contents transaction requires one filesystem")
    verify(target)
    verify(source)
    previous, expected = app_update.inventory(target), app_update.inventory(source)
    backup.mkdir()
    preserved = backup / "previous.app"
    subprocess.run(["ditto", str(target), str(preserved)], check=True)
    if app_update.inventory(preserved) != previous:
        raise RuntimeError("Legacy program backup differs")
    if before_swap:
        before_swap()
    parked = backup / "parked-Contents"
    moved = False
    try:
        os.rename(target / "Contents", parked)
        moved = True
        os.rename(source / "Contents", target / "Contents")
        verify(target)
        if app_update.inventory(target) != expected:
            raise RuntimeError("Installed legacy program differs from stage")
    except BaseException:
        if moved:
            if (target / "Contents").exists():
                os.rename(target / "Contents", backup / "failed-Contents")
            os.rename(parked, target / "Contents")
            verify(target)
            if app_update.inventory(target) != previous:
                raise RuntimeError("Legacy program rollback differs")
        raise
    result = {"installed_files_verified": len(expected), "data_modified": False, "backup_verified": True,
              "previous_program_hashes": previous, "installed_program_hashes": expected}
    (backup / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    return result


def running_pids():
    executables = {str(INSTALL / "Contents/MacOS/SGOffInput"), str(INSTALL / "Contents/SGOffPreference.app/Contents/MacOS/SGOffPreference")}
    rows = subprocess.check_output(["ps", "-axo", "pid=,comm="], text=True).splitlines()
    return [int(parts[0]) for row in rows if len(parts := row.strip().split(None, 1)) == 2 and parts[1] in executables]


def ensure_stopped():
    if running_pids():
        raise RuntimeError("Legacy input processes are still running")


def ensure_not_selected():
    code = 'import Carbon; import Foundation; if let s=TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),let p=TISGetInputSourceProperty(s,kTISPropertyInputSourceID){print(Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue())}'
    current = subprocess.check_output(["xcrun", "swift", "-e", code], text=True).strip()
    if current == SOURCE_ID:
        raise RuntimeError("Switch away from the legacy input source before updating")


def apply(root):
    root = Path(root).resolve()
    if root.parent != SNAPSHOTS.resolve():
        raise ValueError("Legacy stage is outside managed snapshots")
    descriptor = json.loads((root / "stage.json").read_text())
    if descriptor.get("consumed"):
        raise RuntimeError("This validated stage was already consumed")
    source = root / "staged/SGOffInput.app"
    if descriptor["stage"] != str(source) or descriptor["stage_hashes"] != app_update.inventory(source):
        raise RuntimeError("Legacy stage changed after validation")
    ensure_not_selected()
    ensure_stopped()
    result = replace_contents(INSTALL, source, root / "transaction", lambda app:verify_identity(app, allow_mutable_resource=True), before_swap=ensure_stopped)
    descriptor["consumed"] = True
    (root / "stage.json").write_text(json.dumps(descriptor, ensure_ascii=False, indent=2) + "\n")
    result.update(version=descriptor["version"], source_id=SOURCE_ID,
                  relaunch_race="source switched away and processes checked; concurrent system relaunch cannot be locked")
    return result


def rollback(root):
    root = Path(root).resolve()
    if root.parent != SNAPSHOTS.resolve():
        raise ValueError("Rollback source is outside managed snapshots")
    source = root / "transaction/previous.app"
    recorded = json.loads((root / "transaction/result.json").read_text())
    if app_update.inventory(source) != recorded["previous_program_hashes"]:
        raise RuntimeError("Rollback program differs from the preserved snapshot")
    verify_identity(source, allow_mutable_resource=True)
    next_root = SNAPSHOTS / str(time.time_ns())
    next_root.mkdir(mode=0o700)
    staged = next_root / "staged/SGOffInput.app"
    subprocess.run(["ditto", str(source), str(staged)], check=True)
    restore_resources(staged)
    subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(staged)], check=True, capture_output=True)
    verify_identity(staged)
    info = plistlib.loads((staged / "Contents/Info.plist").read_bytes())
    descriptor = {"stage": str(staged), "version": info.get("HaoGouProjectVersion", "legacy"),
                  "source_id": SOURCE_ID, "stage_hashes": app_update.inventory(staged),
                  "data_modified": False, "rollback_from": str(root)}
    (next_root / "stage.json").write_text(json.dumps(descriptor, ensure_ascii=False, indent=2) + "\n")
    return apply(next_root)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="保留已注册旧输入源身份，分阶段更新离线程序；不操作用户数据。")
    parser.add_argument("action", choices=["stage", "apply", "rollback"])
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--stage", type=Path)
    args = parser.parse_args()
    if args.action == "stage":
        if not args.baseline:
            parser.error("stage requires --baseline")
        print(json.dumps({"stage_directory": str(stage(args.baseline)), "installed_program_changed": False}))
    else:
        if not args.stage:
            parser.error("apply requires --stage")
        result = apply(args.stage) if args.action == "apply" else rollback(args.stage)
        print(json.dumps({key: result[key] for key in ["version", "source_id", "installed_files_verified", "data_modified", "backup_verified", "relaunch_race"]}))
