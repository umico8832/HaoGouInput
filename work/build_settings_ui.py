import subprocess

import project

MINIMUM_MACOS = project.CONFIG["minimum_macos"]
SDK_VERSION = "27.2"


def sources():
    return sorted(path for path in project.ROOT.glob("settings_ui_*.swift")
                  if path.name not in {"settings_ui_spike.swift", "settings_ui_inspect.swift"})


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
