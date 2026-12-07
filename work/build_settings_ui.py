import plistlib
import subprocess

import project

MINIMUM_MACOS = project.CONFIG["minimum_macos"]
SDK_VERSION = "27.2"
UNINSTALL_HELPER = "HaoGouUninstall"


def build_uninstaller(contents):
    from first_install import compile_tool

    app = contents / "Helpers" / (UNINSTALL_HELPER + ".app")
    executable = app / "Contents/MacOS" / UNINSTALL_HELPER
    executable.parent.mkdir(parents=True)
    compile_tool(executable, standalone=False)
    metadata = {"CFBundleIdentifier": "dev.haogou.uninstall", "CFBundleExecutable": UNINSTALL_HELPER,
                "CFBundleName": UNINSTALL_HELPER, "CFBundleDisplayName": "卸载好狗输入法",
                "CFBundlePackageType": "APPL", "CFBundleVersion": project.CONFIG["build_number"],
                "CFBundleShortVersionString": project.CONFIG["version"], "LSBackgroundOnly": True,
                "LSMinimumSystemVersion": MINIMUM_MACOS}
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(metadata))
    subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(app)], check=True)


def sources():
    return sorted(path for path in project.ROOT.glob("settings_ui_*.swift")
                  if path.name not in {"settings_ui_spike.swift", "settings_ui_inspect.swift"}) + [
                      project.ROOT / "uninstall_result.swift"]


def build(frameworks):
    destination = frameworks / "HaoGouSettingsUI.dylib"
    subprocess.run([
        "xcrun", "swiftc", "-emit-library", "-parse-as-library", "-O",
        "-module-name", "HaoGouSettingsUI",
        "-target", "arm64-apple-macosx" + MINIMUM_MACOS,
        "-import-objc-header", str(project.ROOT / "settings_ui_bridge.h"),
        "-Xlinker", "-install_name", "-Xlinker", "@rpath/HaoGouSettingsUI.dylib",
        "-Xlinker", "-needed_library", "-Xlinker", str(frameworks / "HaoGouPrefs.dylib"),
        "-Xlinker", "-rpath", "-Xlinker", "@loader_path",
        *map(str, sources()), "-o", str(destination),
    ], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", "--options", "0",
                    "--timestamp=none", str(destination)], check=True)
    return destination
