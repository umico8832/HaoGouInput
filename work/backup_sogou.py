import hashlib
import json
import os
import pathlib
import shutil
import subprocess
import time

ROOT = pathlib.Path(__file__).resolve().parent
BACKUP = ROOT / "private" / "backup-6.25.1.11973"
ORIGINAL = pathlib.Path("/Library/Input Methods/SogouInput.app")


def manifest(root):
    rows = {}
    for p in sorted(root.rglob("*")):
        rel = str(p.relative_to(root))
        if p.is_symlink():
            rows[rel] = {"symlink": os.readlink(p)}
        elif p.is_file():
            digest = hashlib.sha256()
            with p.open("rb") as stream:
                for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                    digest.update(chunk)
            rows[rel] = {"sha256": digest.hexdigest(), "size": p.stat().st_size}
    return rows


def main():
    os.umask(0o077)
    BACKUP.mkdir(parents=True, exist_ok=True)
    if (BACKUP / "verified.json").exists():
        raise SystemExit("Verified backup already exists; refusing to replace it.")
    original_manifest = manifest(ORIGINAL)
    app_copy = BACKUP / "SogouInput.app"
    subprocess.run(["/usr/bin/ditto", str(ORIGINAL), str(app_copy)], check=True)
    if manifest(app_copy) != original_manifest or manifest(ORIGINAL) != original_manifest:
        raise SystemExit("Program backup verification failed.")
    source_signature = subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(ORIGINAL)], capture_output=True, text=True)
    copy_signature = subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app_copy)], capture_output=True, text=True)
    if source_signature.returncode != copy_signature.returncode:
        raise SystemExit("Backup signature status differs from the original.")
    (BACKUP / "program-manifest.json").write_text(json.dumps(original_manifest, ensure_ascii=False, indent=2))
    data = pathlib.Path("/Users/umico/Library/Application Support/Sogou/InputMethod")
    exclusions = {"TDOSLog", "Logs", "logs", "Log", "log", "Beacon", "Bugly", "CrashReporter", "Caches", "cache"}
    target = BACKUP / "user-data"
    stable = False
    for attempt in range(3):
        if target.exists():
            shutil.rmtree(target)
        before = {k: v for k, v in manifest(data).items() if not any(x in exclusions for x in pathlib.Path(k).parts)}
        shutil.copytree(data, target, symlinks=True, ignore=shutil.ignore_patterns(*exclusions))
        after = {k: v for k, v in manifest(data).items() if not any(x in exclusions for x in pathlib.Path(k).parts)}
        if before == after == manifest(target):
            stable = True
            break
        time.sleep(0.2)
    prefs = BACKUP / "preferences"
    prefs.mkdir(exist_ok=True)
    for p in pathlib.Path("/Users/umico/Library/Preferences").glob("*sogou*.plist"):
        shutil.copy2(p, prefs / p.name)
    agents = BACKUP / "launch-agents"
    agents.mkdir(exist_ok=True)
    for p in pathlib.Path("/Library/LaunchAgents").glob("*sogou*.plist"):
        shutil.copy2(p, agents / p.name)
    report = {"version": "6.25.1.11973", "program_verified": True, "original_unchanged": True, "user_data_stable_during_copy": stable, "program_files": len(original_manifest), "original_signature_valid": source_signature.returncode == 0, "backup_signature_matches_original": True, "private_user_data_exported": False}
    (BACKUP / "verified.json").write_text(json.dumps(report, indent=2))
    print(json.dumps(report))


if __name__ == "__main__":
    main()
