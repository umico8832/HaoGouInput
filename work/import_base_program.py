#!/usr/bin/env python3
"""Import only the pinned original program required to build HaoGouInput."""

import argparse
import hashlib
import json
import shutil
import stat
import subprocess
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
BASELINE = ROOT / "work/base_program.json"
DESTINATION = ROOT / "work/private/backup-6.25.1.11973"


def digest(path):
    value = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(4 * 1024 * 1024), b""):
            value.update(block)
    return value.hexdigest()


def check_parent_paths(path):
    path = Path(path)
    for parent in (path, *path.parents):
        if parent.is_symlink():
            raise RuntimeError("Program path must not use a symlink: " + str(parent))


def check_bundle_links(app):
    root = Path(app).resolve(strict=True)
    for entry in Path(app).rglob("*"):
        if not (entry.is_symlink() or stat.S_ISREG(entry.lstat().st_mode) or entry.is_dir()):
            raise RuntimeError("Original program contains a special file: " + str(entry))
        if not entry.is_symlink():
            continue
        target = (entry.parent / entry.readlink()).resolve(strict=False)
        if target != root and root not in target.parents:
            raise RuntimeError("Original program contains a symlink outside its bundle: " + str(entry))


def verify(app):
    baseline = json.loads(BASELINE.read_text(encoding="utf-8"))
    app = Path(app).expanduser().absolute()
    check_parent_paths(app)
    if not app.is_dir() or app.name != "SogouInput.app":
        raise RuntimeError("Source must be a SogouInput.app directory")
    check_bundle_links(app)
    for relative, expected in baseline["files"].items():
        actual = digest(app / relative)
        if actual != expected:
            raise RuntimeError("Original program differs from the pinned baseline: " + relative)
    return baseline


def import_program(source):
    source = Path(source).expanduser().absolute()
    baseline = verify(source)
    check_parent_paths(DESTINATION)
    destination_app = DESTINATION / "SogouInput.app"
    if source.resolve(strict=True) == destination_app.resolve(strict=False):
        raise RuntimeError("Source and destination program must differ")
    if DESTINATION.exists() or DESTINATION.is_symlink():
        raise RuntimeError("Refusing to replace existing local original-program backup")
    DESTINATION.parent.mkdir(parents=True, exist_ok=True)
    created = False
    try:
        DESTINATION.mkdir()
        created = True
        subprocess.run(["/usr/bin/ditto", str(source), str(destination_app)], check=True)
        verify(destination_app)
        report = {
            "version": baseline["version"],
            "program_verified": True,
            "program_only_import": True,
            "user_configuration_copied": False,
            "files_verified": len(baseline["files"]),
            "locked_executables_only": True,
            "all_original_resources_verified": False,
        }
        (DESTINATION / "verified.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    except BaseException:
        if created:
            shutil.rmtree(DESTINATION)
        raise
    return {"destination": str(DESTINATION), **report}


def main():
    parser = argparse.ArgumentParser(description="Import a pinned, program-only original SogouInput.app.")
    parser.add_argument("source", type=Path, help="Local SogouInput.app; no user data is read or copied")
    parser.add_argument("--check", action="store_true", help="Verify source hashes without copying")
    args = parser.parse_args()
    if args.check:
        print(json.dumps({"verified": True, "version": verify(args.source)["version"]}, ensure_ascii=False))
    else:
        print(json.dumps(import_program(args.source), ensure_ascii=False))


if __name__ == "__main__":
    main()
