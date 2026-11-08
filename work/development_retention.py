"""Retire verified development programs while preserving rollback and evidence."""

import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess

import project


RETIRED_BASELINES = (
    "review-baseline-0.5.18/HaoGouInput.app",
    "slim-baseline-0.5.17/HaoGouInput.app",
    "pre-hover-install-0.5.20/build/HaoGouInput.app",
    "pre-hover-install-0.5.20/installed/HaoGouInput.app",
)


def canonical(path):
    path = Path(path).absolute()
    if path.resolve() != path or path.is_symlink():
        raise ValueError("Cleanup path redirects through a link")
    return path


def read_json(path):
    path = canonical(path)
    if not path.is_file() or path.stat().st_size > 4 * 1024 * 1024:
        raise ValueError("Missing or oversized development descriptor")
    value = json.loads(path.read_text())
    if not isinstance(value, dict):
        raise ValueError("Development descriptor is not an object")
    return value


def inventory(root):
    root = canonical(root)
    files = {}
    for folder, directories, names in os.walk(root, followlinks=False):
        for name in list(directories) + names:
            path = Path(folder) / name
            relative = str(path.relative_to(root))
            if path.is_symlink():
                target = path.resolve(strict=True)
                if target != root and root not in target.parents:
                    raise ValueError("Program contains an external symlink")
                files[relative] = "symlink:" + os.readlink(path)
            elif path.is_file():
                digest = hashlib.sha256()
                with path.open("rb") as stream:
                    for block in iter(lambda: stream.read(4 * 1024 * 1024), b""):
                        digest.update(block)
                files[relative] = digest.hexdigest()
    if not files:
        raise ValueError("Empty development payload")
    return files


def fingerprint(path):
    path = canonical(path)
    if path.is_dir():
        values = inventory(path)
        return hashlib.sha256(json.dumps(values, sort_keys=True).encode()).hexdigest()
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(4 * 1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def allocated_bytes(path):
    return int(subprocess.check_output(["du", "-sk", str(path)], text=True).split()[0]) * 1024


def unused(path):
    try:
        result = subprocess.run(["/usr/sbin/lsof", "-nP", "-Fn", "+D", str(path)]
                                if path.is_dir() else ["/usr/sbin/lsof", "-nP", "-Fn", str(path)],
                                capture_output=True, text=True, timeout=10)
    except subprocess.TimeoutExpired:
        return False
    return result.returncode == 1 and not result.stdout.strip() and not result.stderr.strip()


def move_to_trash(path):
    path = canonical(path)
    subprocess.run(["/usr/bin/trash", "-s", str(path)], check=True, capture_output=True)
    if path.exists() or path.is_symlink():
        raise RuntimeError("Trash did not retire the development payload")


def verify_program(app, identifier):
    app = canonical(app)
    info = canonical(app / "Contents/Info.plist")
    metadata = plistlib.loads(info.read_bytes())
    if metadata.get("CFBundleIdentifier") != identifier:
        raise ValueError("Development program identity differs")
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){2}", metadata.get("HaoGouProjectVersion", "")):
        raise ValueError("Development program has no project version")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)],
                   check=True, capture_output=True)
    return inventory(app)


def candidate(path, category):
    return {"path": str(canonical(path)), "category": category,
            "fingerprint": fingerprint(path), "allocated_bytes": allocated_bytes(path)}


def rollback_plan(private):
    candidates, retained, skipped = [], [], []
    single_target_verified = False
    for group, identifier, suffix in (
        ("installation-updates", "dev.sgoff.inputmethod.sogou", "transaction"),
        ("program-updates", "dev.haogou.inputmethod", ""),
        ("legacy-program-updates", "dev.sgoff.inputmethod.sogou", "transaction"),
    ):
        folder = private / group
        completed = []
        if not folder.exists():
            continue
        try:
            canonical(folder)
            for stamp in sorted(folder.iterdir(), reverse=True):
                if not re.fullmatch(r"[0-9]{19}", stamp.name):
                    continue
                transaction = stamp / suffix
                previous = transaction / "previous.app"
                if not previous.exists():
                    continue
                canonical(stamp)
                record = read_json(transaction / "result.json")
                if record.get("backup_verified") is not True or record.get("data_modified") is not False:
                    raise ValueError("Update transaction is not verified")
                if suffix and read_json(stamp / "stage.json").get("consumed") is not True:
                    raise ValueError("Legacy update transaction is incomplete")
                hashes = verify_program(previous, identifier)
                if suffix and hashes != record.get("previous_program_hashes"):
                    raise ValueError("Legacy rollback differs from its recorded hashes")
                completed.append((transaction, previous, hashes))
            if not completed and not single_target_verified:
                continue
            retire_group = group != "installation-updates" and single_target_verified
            if not retire_group:
                retained.append(candidate(completed[0][1], "retained_rollback"))
            if group == "installation-updates" and not (Path.home() / "Library/Input Methods/HaoGouInput.app").exists():
                import app_update
                app_update.verify_app(project.INSTALL)
                latest_record = read_json(completed[0][0] / "result.json")
                if inventory(project.INSTALL) == latest_record.get("installed_program_hashes"):
                    single_target_verified = True
            group_candidates = []
            for index, (transaction, previous, hashes) in enumerate(completed):
                if index or retire_group:
                    group_candidates.append(candidate(previous, "obsolete_rollback"))
                parked = transaction / ("parked-Contents" if suffix else "parked.app")
                if parked.exists():
                    expected = {name.removeprefix("Contents/"): value for name, value in hashes.items()
                                if name.startswith("Contents/")} if suffix else hashes
                    if inventory(parked) != expected:
                        raise ValueError("Parked program differs from its preserved rollback")
                    group_candidates.append(candidate(parked, "duplicate_parked_program"))
            if suffix:
                for stamp in sorted(folder.iterdir()):
                    if not re.fullmatch(r"[0-9]{19}", stamp.name):
                        continue
                    transaction = stamp / suffix
                    parked = transaction / "parked-Contents"
                    if (transaction / "previous.app").exists() or not parked.exists():
                        continue
                    record = read_json(transaction / "result.json")
                    if record.get("backup_verified") is not True or record.get("data_modified") is not False:
                        raise ValueError("Orphaned parked program lacks a verified transaction")
                    expected = {name.removeprefix("Contents/"): value
                                for name, value in record.get("previous_program_hashes", {}).items()
                                if name.startswith("Contents/")}
                    if not expected or inventory(parked) != expected:
                        raise ValueError("Orphaned parked program differs from transaction hashes")
                    group_candidates.append(candidate(parked, "duplicate_parked_program"))
            candidates.extend(group_candidates)
        except (ValueError, OSError, subprocess.SubprocessError) as error:
            skipped.append({"path": str(folder), "reason": str(error)})
    return candidates, retained, skipped


def plan():
    private = canonical(project.ROOT / "private")
    candidates, retained, skipped = rollback_plan(private)
    current = tuple(map(int, project.CONFIG["version"].split(".")))
    for relative in RETIRED_BASELINES:
        app = private / relative
        if not app.exists():
            continue
        try:
            hashes = verify_program(app, "dev.haogou.inputmethod")
            metadata = plistlib.loads((app / "Contents/Info.plist").read_bytes())
            if tuple(map(int, metadata["HaoGouProjectVersion"].split("."))) >= current:
                raise ValueError("Baseline is not older than the current project")
            baseline = private / Path(relative).parts[0]
            evidence = read_json(baseline / "verification.json")
            if evidence.get("status") != "backend_verified" or not evidence.get("build_hashes"):
                raise ValueError("Baseline lacks verification evidence")
            if app.parent == baseline or app.parent.name == "build":
                if hashes != evidence["build_hashes"]:
                    raise ValueError("Baseline differs from its verification hashes")
            candidates.append(candidate(app, "retired_baseline"))
        except (ValueError, OSError, subprocess.SubprocessError) as error:
            skipped.append({"path": str(app), "reason": str(error)})
    outputs = canonical(project.ROOT.parent / "outputs")
    archives = []
    for path in outputs.glob("HaoGouInput-*-arm64.zip"):
        match = re.fullmatch(r"HaoGouInput-([0-9]+\.[0-9]+\.[0-9]+)-arm64\.zip", path.name)
        if match:
            archives.append((tuple(map(int, match[1].split("."))), match[1], path))
    archives.sort(reverse=True)
    try:
        for _, version, path in archives:
            canonical(path)
            checksum = canonical(outputs / ("SHA256-HaoGouInput-" + version + ".txt"))
            entries = [line.split() for line in checksum.read_text().splitlines() if line.strip()]
            matches = [fields[0] for fields in entries if len(fields) == 2 and fields[1] == path.name]
            if len(matches) != 1 or matches[0] != fingerprint(path):
                raise ValueError("Installer archive differs from its recorded checksum")
        candidates.extend(candidate(path, "obsolete_installer") for _, _, path in archives[2:])
        retained.extend(candidate(path, "retained_installer") for _, _, path in archives[:2])
    except (ValueError, OSError) as error:
        skipped.append({"path": str(outputs), "reason": str(error)})
    return {"candidates": candidates, "retained": retained, "skipped": skipped}


def clean():
    result = plan()
    result["trashed"], result["in_use_or_changed"] = [], []
    for item in result["candidates"]:
        path = Path(item["path"])
        try:
            if not unused(path):
                raise ValueError("Program is open or its open-file status is unknown")
            if fingerprint(path) != item["fingerprint"]:
                raise ValueError("Payload changed after cleanup planning")
            for retained in result["retained"]:
                if fingerprint(Path(retained["path"])) != retained["fingerprint"]:
                    raise ValueError("Retained rollback or installer changed during cleanup")
            move_to_trash(path)
            result["trashed"].append(item)
        except (ValueError, OSError, subprocess.SubprocessError) as error:
            result["in_use_or_changed"].append({"path": str(path), "reason": str(error)})
    result["allocated_bytes_moved_to_trash"] = sum(item["allocated_bytes"] for item in result["trashed"])
    return result
