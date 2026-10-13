import json
from pathlib import Path
import plistlib
import subprocess

import app_update
import project
import release


def inspect():
    installed = app_update.INSTALL
    info = plistlib.loads((installed / "Contents/Info.plist").read_bytes()) if installed.exists() else {}
    current = subprocess.check_output(["xcrun", "swift", "-e", 'import Carbon; if let s=TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),let p=TISGetInputSourceProperty(s,kTISPropertyInputSourceID){print(Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue())}'], text=True).strip()
    legacy = Path("/Library/Input Methods/SGOffInput.app/Contents/Info.plist")
    legacy_info = plistlib.loads(legacy.read_bytes()) if legacy.exists() else {}
    variant = "legacy-offline" if current.startswith("dev.sgoff.") else "haogou" if current.startswith("dev.haogou.") else "original" if current.startswith("com.sogou.") else "other"
    support = Path.home() / "Library/Application Support"
    verification = project.ROOT / "build/verification.json"
    report = json.loads(verification.read_text()) if verification.exists() else {}
    return {
        "project_version": project.CONFIG["version"], "engine_version": project.CONFIG["base_version"],
        "installed_version": info.get("HaoGouProjectVersion"), "current_input_source": current,
        "current_input_program": variant,
        "legacy_installed_version": legacy_info.get("HaoGouProjectVersion"),
        "current_project_version": legacy_info.get("HaoGouProjectVersion") if variant == "legacy-offline" else info.get("HaoGouProjectVersion") if variant == "haogou" else None,
        "installed_matches_build": installed.exists() and app_update.inventory(installed) == app_update.inventory(project.APP),
        "build_matches_verification": report.get("build_hashes") == release.build_hashes(),
        "legacy_data_alias_matches": (support / "SGOff").is_symlink() and (support / "SGOff").resolve() == (support / "HaoGouInput").resolve(),
        "official_auto_update": "disabled in the offline build", "data_contents_read": False,
    }


if __name__ == "__main__":
    print(json.dumps(inspect(), ensure_ascii=False, indent=2))
