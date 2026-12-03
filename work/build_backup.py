import plistlib
import shutil
import subprocess
from pathlib import Path

import project

SOURCES = ["backup_storage.swift", "backup_application.swift", "backup_main.swift"]


def compile_app(app, source, session=None):
    app = Path(app)
    executable = app / "Contents/MacOS/HaoGouBackup"
    executable.parent.mkdir(parents=True, exist_ok=True)
    scratch = session.root if session else project.ROOT / "build"
    native = scratch / "backup-platform.o"
    subprocess.run(["xcrun", "clang", "-arch", "arm64", "-mmacosx-version-min=13.0", "-c",
                    str(project.ROOT / "backup_platform.m"), "-o", str(native)], check=True, capture_output=True)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-target", "arm64-apple-macos13.0",
                    *(["-DHAOGOU_BACKUP_TESTING"] if session else []), "-import-objc-header", str(project.ROOT / "backup_platform.h"),
                    *[str(project.ROOT / name) for name in SOURCES], str(native), "-o", str(executable)], check=True, capture_output=True, text=True)
    identifier = session.prefix + ".backup" if session else "dev.haogou.backup"
    metadata = {"CFBundleIdentifier": identifier,
                "CFBundleExecutable": executable.name, "CFBundleName": "HaoGouBackup", "CFBundleDisplayName": "好狗备份与恢复",
                "CFBundlePackageType": "APPL", "CFBundleVersion": project.CONFIG["build_number"],
                "CFBundleShortVersionString": project.CONFIG["version"], "LSMinimumSystemVersion": "13.0",
                "LSUIElement": True, "LSMultipleInstancesProhibited": True, "HaoGouBackupSource": source,
                "CFBundleURLTypes": [{"CFBundleTypeRole": "Viewer", "CFBundleURLName": identifier, "CFBundleURLSchemes": [identifier]}],
                "UTExportedTypeDeclarations": [{"UTTypeIdentifier": "dev.haogou.backup", "UTTypeConformsTo": ["public.data"],
                    "UTTypeDescription": "好狗用户数据备份", "UTTypeTagSpecification": {"public.filename-extension": ["haogoubackup"]}}]}
    if session:
        metadata["HaoGouDevelopmentWorkDirectory"] = str(project.ROOT)
    icon = project.ROOT / "build/assets/HaoGouSettings.icns"
    if icon.is_file():
        (app / "Contents/Resources").mkdir(exist_ok=True)
        shutil.copy2(icon, app / "Contents/Resources/HaoGou.icns")
        metadata["CFBundleIconFile"] = "HaoGou.icns"
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(metadata))
    subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(app)], check=True, capture_output=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True, capture_output=True)
