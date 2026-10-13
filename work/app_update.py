import argparse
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

INSTALL = Path.home() / "Library/Input Methods/HaoGouInput.app"


def inventory(directory):
    result={}
    for p in sorted(Path(directory).rglob("*")):
        if p.is_symlink(): result[str(p.relative_to(directory))]="symlink:"+os.readlink(p)
        elif p.is_file(): result[str(p.relative_to(directory))]=release.digest(p)
    return result


def verify_app(path):
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(path)], check=True, capture_output=True)
    info = plistlib.loads((Path(path) / "Contents/Info.plist").read_bytes())
    short,build=info.get("CFBundleShortVersionString",""),info.get("CFBundleVersion","")
    base=project.CONFIG["base_version"]
    valid_version=build==base.rsplit(".",1)[1] and short in {base,base.rsplit(".",1)[0]}
    if info.get("CFBundleIdentifier") != project.CONFIG["bundle_identifier"] or not valid_version:
        raise RuntimeError("Application identity or original engine version differs")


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


def ensure_stopped():
    executables = {str(INSTALL / "Contents/MacOS/HaoGouInput"), str(INSTALL / "Contents/HaoGouSettings.app/Contents/MacOS/HaoGouSettings")}
    running = set(subprocess.check_output(["ps", "-axo", "comm="], text=True).splitlines())
    if running & executables:
        raise RuntimeError("Installed HaoGou processes are still running; program update not applied")


def plan():
    verify_app(project.APP)
    verify_app(INSTALL)
    report = json.loads((project.ROOT / "build/verification.json").read_text())
    if report["build_hashes"] != release.build_hashes(): raise RuntimeError("Build changed after verification")
    core_integrity.verify_product()
    return {"target": str(INSTALL), "project_version": project.CONFIG["version"], "engine_version": project.CONFIG["base_version"], "update_needed": inventory(INSTALL) != inventory(project.APP), "data_modified": False}


def main():
    parser = argparse.ArgumentParser(description="只更新好狗程序，保留当前学习及统计数据；默认仅显示计划。")
    parser.add_argument("action", choices=["plan", "apply", "rollback"], nargs="?", default="plan")
    parser.add_argument("--backup", type=Path, help="回退所用的本工程程序快照目录")
    args = parser.parse_args()
    if args.action == "plan":
        print(json.dumps(plan(), ensure_ascii=False));return
    ensure_stopped()
    source = project.APP
    if args.action == "apply":
        if not plan()["update_needed"]:
            print(json.dumps({"status": "already_current", "data_modified": False}));return
    else:
        if not args.backup: raise SystemExit("Rollback requires a program backup")
        root = (project.ROOT / "private/program-updates").resolve()
        candidate = args.backup.resolve()
        if candidate.parent != root: raise SystemExit("Rollback backup is outside the managed program snapshot directory")
        source = candidate / "previous.app"
        verify_app(source)
    backup = project.ROOT / "private/program-updates" / str(time.time_ns())
    result = replace_program(INSTALL, source, backup, verify_app,before_swap=ensure_stopped)
    result.update(status="updated" if args.action == "apply" else "rolled_back", backup=str(backup))
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
