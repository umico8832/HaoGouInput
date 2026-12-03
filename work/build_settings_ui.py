import subprocess

import project

# 设置程序单独要求 macOS 27：主程序标成 27.2 SDK 才有系统新外观，界面也用到 27 的 SwiftUI。
# 输入法整体的最低系统在 project.json，属于输入源保持取证范围，不跟着改。
MINIMUM_MACOS = "27.0"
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
