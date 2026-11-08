import argparse
import contextlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import time
import uuid

import core_integrity
import project
import release

INSTALL = project.INSTALL
SNAPSHOTS = project.UPDATES
RETIRED_INSTALL = Path.home() / "Library/Input Methods/HaoGouInput.app"


def inventory(directory):
    result={}
    for p in sorted(Path(directory).rglob("*")):
        if p.is_symlink(): result[str(p.relative_to(directory))]="symlink:"+os.readlink(p)
        elif p.is_file(): result[str(p.relative_to(directory))]=release.digest(p)
    return result


def verify_app(path):
    path = Path(path).absolute()
    if path.resolve() != path:
        raise ValueError("Installed program path redirects through a link")
    release.build_inventory(path)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(path)], check=True, capture_output=True)
    info = plistlib.loads((Path(path) / "Contents/Info.plist").read_bytes())
    short,build=info.get("CFBundleShortVersionString",""),info.get("CFBundleVersion","")
    base=project.CONFIG["base_version"]
    valid_version=build==base.rsplit(".",1)[1] and short in {base,base.rsplit(".",1)[0]}
    if info.get("CFBundleIdentifier") != project.CONFIG["bundle_identifier"] or not valid_version:
        raise RuntimeError("Application identity or original engine version differs")
    settings = project.settings_bundle(path)
    settings_info = plistlib.loads((settings / "Contents/Info.plist").read_bytes())
    modes = info.get("ComponentInputModeDict", {}).get("tsInputModeListKey", {})
    if (info.get("CFBundleExecutable") != project.CONFIG["name"] or
            info.get("InputMethodConnectionName") != project.CONFIG["connection_name"] or
            set(modes) != {project.CONFIG["mode_identifier"]} or
            {mode.get("TISInputSourceID") for mode in modes.values()} != {project.CONFIG["input_source_identifier"]} or
            settings.name != project.CONFIG["settings_name"] + ".app" or
            settings_info.get("CFBundleIdentifier") != project.CONFIG["settings_identifier"] or
            settings_info.get("CFBundleExecutable") != project.CONFIG["settings_name"]):
        raise RuntimeError("Installed input, settings or connection identity differs")


def replace_program(target, source, backup, verify, before_swap=None):
    target, source, backup = map(Path, (target, source, backup))
    if target.is_symlink() or source.is_symlink() or backup.exists() or target.resolve() == source.resolve():
        raise ValueError("Unsafe or already used update paths")
    backup.mkdir(parents=True)
    stage = target.parent / ("." + target.name + ".stage-" + uuid.uuid4().hex)
    parked = target.parent / ("." + target.name + ".previous-" + uuid.uuid4().hex)
    expected, previous = inventory(source), inventory(target)
    subprocess.run(["ditto", str(source), str(stage)], check=True)
    verify(stage)
    if inventory(stage) != expected: raise RuntimeError("Staged program differs from source")
    subprocess.run(["ditto", str(target), str(backup / "previous.app")], check=True)
    if inventory(backup / "previous.app") != previous: raise RuntimeError("Program backup verification failed")
    moved = False
    try:
        if before_swap: before_swap()
        os.rename(target, parked)
        moved = True
        os.rename(stage, target)
        verify(target)
        if inventory(target) != expected: raise RuntimeError("Installed program differs from staged source")
    except BaseException:
        if moved:
            if target.exists(): os.rename(target, backup / "failed.app")
            os.rename(parked, target)
            verify(target)
            if inventory(target) != previous: raise RuntimeError("Restored program differs from preserved backup")
        raise
    os.rename(parked, backup / "parked.app")
    result = {"installed_files_verified": len(expected), "data_modified": False, "backup_verified": True}
    (backup / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    return result


def replace_contents(target, source, backup, verify, before_swap=None):
    target, source, backup = map(Path, (target, source, backup))
    if target.is_symlink() or source.is_symlink() or backup.exists() or target.resolve() == source.resolve():
        raise ValueError("Unsafe contents update paths")
    if target.stat().st_dev != source.stat().st_dev or target.stat().st_dev != backup.parent.stat().st_dev:
        raise RuntimeError("Contents transaction requires one filesystem")
    verify(target)
    verify(source)
    previous, expected = inventory(target), inventory(source)
    backup.mkdir()
    preserved = backup / "previous.app"
    subprocess.run(["ditto", str(target), str(preserved)], check=True)
    if inventory(preserved) != previous:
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
        if inventory(target) != expected:
            raise RuntimeError("Installed legacy program differs from stage")
    except BaseException:
        if moved:
            if (target / "Contents").exists():
                os.rename(target / "Contents", backup / "failed-Contents")
            os.rename(parked, target / "Contents")
            verify(target)
            if inventory(target) != previous:
                raise RuntimeError("Legacy program rollback differs")
        raise
    result = {"installed_files_verified": len(expected), "data_modified": False, "backup_verified": True,
              "previous_program_hashes": previous, "installed_program_hashes": expected}
    (backup / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    return result


def running_pids():
    prefix = str(INSTALL) + "/"
    rows = subprocess.check_output(["ps", "-axo", "pid=,comm="], text=True).splitlines()
    return [int(parts[0]) for row in rows if len(parts := row.strip().split(None, 1)) == 2 and parts[1].startswith(prefix)]


def ensure_stopped():
    if running_pids():
        raise RuntimeError("Installed HaoGou processes are still running")


def control(action, *arguments):
    source = project.ROOT / "installation_control.swift"
    executable = project.ROOT / "build/installation-control"
    command = [str(executable)] if executable.exists() and executable.stat().st_mtime >= source.stat().st_mtime else ["xcrun", "swift", str(source)]
    return subprocess.check_output([*command, action, *arguments], text=True).strip()


def prepare_control():
    destination = project.ROOT / "build/installation-control"
    subprocess.run(["xcrun", "swiftc", str(project.ROOT / "installation_control.swift"), "-o", str(destination)],
                   check=True, capture_output=True)


@contextlib.contextmanager
def suspend_input():
    prepare_control()
    previous = json.loads(control("query"))["current"]
    neutral = None
    try:
        if previous == project.CONFIG["input_source_identifier"]:
            neutral = control("neutral")
        deadline = time.monotonic() + 8
        while running_pids():
            control("quit")
            time.sleep(0.2)
            if time.monotonic() >= deadline:
                raise RuntimeError("Input process did not exit normally; update stopped")
        yield
    finally:
        if neutral and json.loads(control("query"))["current"] == neutral:
            control("select", previous)


def ensure_not_selected():
    if json.loads(control("query"))["current"] == project.CONFIG["input_source_identifier"]:
        raise RuntimeError("Input source became selected during staging")


def before_swap():
    ensure_not_selected()
    if running_pids():
        control("quit")
        time.sleep(0.3)
    ensure_stopped()


def plan():
    verify_app(project.APP)
    verify_app(INSTALL)
    report = json.loads((project.ROOT / "build/verification.json").read_text())
    release.validate_verification_report(report)
    core_integrity.verify_product()
    return {"target": str(INSTALL), "project_version": project.CONFIG["version"],
            "engine_version": project.CONFIG["base_version"],
            "update_needed": inventory(INSTALL) != inventory(project.APP), "data_modified": False,
            "single_installation_target": True}


def stage():
    if not plan()["update_needed"]:
        raise RuntimeError("The installed program already matches the verified build")
    root = SNAPSHOTS / str(time.time_ns())
    root.mkdir(parents=True, mode=0o700)
    destination = root / "staged/SGOffInput.app"
    destination.parent.mkdir()
    subprocess.run(["ditto", str(project.APP), str(destination)], check=True)
    verify_app(destination)
    hashes = inventory(destination)
    if hashes != inventory(project.APP):
        raise RuntimeError("Staged program differs from the verified build")
    report = json.loads((project.ROOT / "build/verification.json").read_text())
    descriptor = {"kind": "update", "stage": str(destination), "version": project.CONFIG["version"],
                  "source_id": project.CONFIG["input_source_identifier"], "stage_hashes": hashes,
                  "verification": report, "consumed": False, "data_modified": False}
    (root / "stage.json").write_text(json.dumps(descriptor, ensure_ascii=False, indent=2) + "\n")
    return root


def update(root=None):
    if root is None and not plan()["update_needed"]:
        return {"status": "already_current", "target": str(INSTALL), "data_modified": False}
    return apply_staged(root or stage())


def managed_root(root, historical=False):
    root = Path(root).absolute()
    parents = {SNAPSHOTS}
    if historical:
        parents.add(project.ROOT / "private/legacy-program-updates")
    if root.resolve() != root or root.parent not in parents or not root.name.isdigit():
        raise ValueError("Update directory is outside the managed installation snapshots")
    return root


def apply_staged(root):
    from development_retention import read_json
    root = managed_root(root)
    descriptor = read_json(root / "stage.json")
    source = root / "staged/SGOffInput.app"
    if descriptor.get("consumed") or descriptor.get("stage") != str(source):
        raise ValueError("Update stage is already consumed or has an invalid path")
    if descriptor.get("source_id") != project.CONFIG["input_source_identifier"]:
        raise ValueError("Update stage targets a different input source")
    if descriptor.get("kind") == "update":
        release.validate_verification_report(descriptor["verification"])
    elif descriptor.get("kind") != "rollback":
        raise ValueError("Unrecognized update stage")
    verify_app(source)
    if descriptor.get("stage_hashes") != inventory(source):
        raise ValueError("Update stage changed after verification")
    with suspend_input():
        result = replace_contents(INSTALL, source, root / "transaction", verify_app, before_swap=before_swap)
        descriptor["consumed"] = True
        (root / "stage.json").write_text(json.dumps(descriptor, ensure_ascii=False, indent=2) + "\n")
    result.update(version=descriptor["version"], source_id=descriptor["source_id"], backup=str(root),
                  relaunch_race="selection and processes checked immediately before the swap")
    return result


def rollback(root):
    from development_retention import read_json
    root = managed_root(root, historical=True)
    source = root / "transaction/previous.app"
    record = read_json(root / "transaction/result.json")
    verify_app(source)
    if inventory(source) != record.get("previous_program_hashes"):
        raise ValueError("Rollback program differs from its transaction hashes")
    destination_root = SNAPSHOTS / str(time.time_ns())
    destination = destination_root / "staged/SGOffInput.app"
    destination.parent.mkdir(parents=True, mode=0o700)
    subprocess.run(["ditto", str(source), str(destination)], check=True)
    verify_app(destination)
    if inventory(destination) != record["previous_program_hashes"]:
        raise ValueError("Copied rollback program differs")
    version = plistlib.loads((destination / "Contents/Info.plist").read_bytes())["HaoGouProjectVersion"]
    descriptor = {"kind": "rollback", "stage": str(destination), "version": version,
                  "source_id": project.CONFIG["input_source_identifier"], "stage_hashes": inventory(destination),
                  "consumed": False, "data_modified": False, "rollback_from": str(root)}
    (destination_root / "stage.json").write_text(json.dumps(descriptor, ensure_ascii=False, indent=2) + "\n")
    return apply_staged(destination_root)


def retire_unused_install():
    import development_retention as retention
    if plan()["update_needed"]:
        raise RuntimeError("Verify and install the single-target build before retiring the unused installation")
    if not RETIRED_INSTALL.exists():
        return {"already_absent": True, "data_modified": False}
    retention.canonical(RETIRED_INSTALL)
    metadata = plistlib.loads((RETIRED_INSTALL / "Contents/Info.plist").read_bytes())
    if metadata.get("CFBundleIdentifier") != "dev.haogou.inputmethod":
        raise ValueError("Retired path contains an unexpected application")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(RETIRED_INSTALL)], check=True, capture_output=True)
    state = json.loads(control("query"))
    if any(source["bundle"] == "dev.haogou.inputmethod" for source in state["sources"]):
        raise RuntimeError("The redundant installation is registered; review its enabled state before retirement")
    if not retention.unused(RETIRED_INSTALL):
        raise RuntimeError("The redundant installation still has open files")
    hashes = inventory(RETIRED_INSTALL)
    lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    subprocess.run([lsregister, "-u", str(RETIRED_INSTALL)], check=True, capture_output=True)
    retention.move_to_trash(RETIRED_INSTALL)
    return {"retired_path": str(RETIRED_INSTALL), "program_hashes": hashes, "trashed": True, "data_modified": False}


def main():
    parser = argparse.ArgumentParser(description="只维护已注册的好狗安装，不搬动词库、学习或统计数据。")
    parser.add_argument("action", choices=["plan", "stage", "apply", "rollback", "retire-unused"], nargs="?", default="plan")
    parser.add_argument("--stage", type=Path)
    parser.add_argument("--backup", type=Path)
    args = parser.parse_args()
    if args.action == "plan": result = plan()
    elif args.action == "stage": result = {"stage_directory": str(stage()), "installed_program_changed": False}
    elif args.action == "apply": result = update(args.stage)
    elif args.action == "retire-unused": result = retire_unused_install()
    else:
        if not args.backup: parser.error("rollback requires --backup")
        result = rollback(args.backup)
    print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
