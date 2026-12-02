import hashlib
import json
import math
import platform
import re
from pathlib import Path
import plistlib
import shutil
import subprocess

import project


# D8：用户已批准在隔离 HT 真机取证通过后开放；正式构建仍须 frontend_validated() 认可当前源码的 L2 证据。
# 日常观察发现问题时改回 False 重新锁住。
PRODUCTION_RESTORE_RELEASED = True

# 辅助功能授权按签名认定。临时签名按内容指纹认，每次构建都要重新授权；本机自用证书按标识加证书认，更新后授权保留。
# 本机没有该证书时（例如在别的电脑从源码构建）退回临时签名。
SIGNING_IDENTITY = "HaoGou Local Signing"


COMMON = ["input_source_guard_policy.swift", "input_source_guard_coordinator.swift", "input_source_guard_mac.swift", "input_source_guard_launch.swift",
          "input_source_guard_storage.swift", "input_source_guard_service.swift", "input_source_guard_test_context.swift",
          "input_source_guard_production_context.swift", "input_source_guard_settings.swift"]


def source_hashes():
    names = COMMON + ["input_source_guard_production_main.swift", "input_source_guard_platform.h",
                      "input_source_guard_platform.m", "input_source_guard_client.h", "input_source_guard_client.mm",
                      "build_input_source_guard.py", "run_input_source_guard_frontend.py",
                      "input_source_guard_frontend_main.swift", "input_source_guard_frontend_probe.m",
                      "developer_window.h"]
    import build_settings_ui
    # 设置程序、备份和统计界面不进入输入法与辅助程序，改它们不应让取证作废。
    unrelated = {"build_preferences.py", "preferences_customization.mm", "statistics_heatmap.mm", "statistics_heatmap.h",
                 "backup_storage.swift", "backup_application.swift", "backup_main.swift", "backup_platform.h",
                 "backup_platform.m", "build_backup.py", "build_assets.swift", "assets/haogou-letter-h.svg",
                 "preferences-symbols.txt", "preferences-objc.txt", "build_settings_ui.py", "settings_ui_bridge.h",
                 "settings_ui_bridge.mm", "preferences_runtime.h", *[path.name for path in build_settings_ui.sources()]}
    result={name: value for name, value in project.source_hashes().items() if name not in unrelated}
    # 版本号只是发布标签，不影响辅助程序行为；升版本不应让取证作废。
    config={key: value for key, value in json.loads((project.ROOT / "project.json").read_text()).items()
            if key not in ("version", "build_number")}
    result["project.json"]=hashlib.sha256(json.dumps(config, sort_keys=True).encode()).hexdigest()
    result.update({name: hashlib.sha256((project.ROOT / name).read_bytes()).hexdigest() for name in names})
    return result


def signing_identity():
    listed = subprocess.run(["security", "find-identity", "-p", "codesigning"], capture_output=True, text=True)
    return SIGNING_IDENTITY if '"' + SIGNING_IDENTITY + '"' in listed.stdout else "-"


def idle_evidence_valid(value):
    if not isinstance(value, dict):
        return False
    def number(key, minimum):
        item = value.get(key)
        return type(item) in (int, float) and math.isfinite(item) and item >= minimum
    return (value.get("passed") is True and value.get("source_stayed_target") is True and
            value.get("resources_measured") is True and number("duration_seconds", 60) and
            type(value.get("focus_queries")) is int and value["focus_queries"] == 0 and
            type(value.get("application_subscriptions")) is int and value["application_subscriptions"] == 0 and
            number("cpu_seconds", 0) and number("phys_footprint_start", 1) and number("phys_footprint_end", 1))


def frontend_validated():
    path = project.ROOT / "build/input-source-guard/frontend-verification.json"
    if not path.is_file() or path.resolve()!=path or path.stat().st_size>131072: return False
    try: value = json.loads(path.read_text())
    except (ValueError,OSError): return False
    if not isinstance(value,dict):return False
    if not isinstance(value.get("test_source"),str):return False
    return (value.get("passed") is True and idle_evidence_valid(value.get("idle")) and value.get("formal_profile_used") is False and
            re.fullmatch(r"dev\.ht[0-9]{3}t\.inputmethod\.test\.pinyin",value.get("test_source","")) is not None and
            value.get("restore_chinese_committed") is True and value.get("application_switch_verified") is True and
            value.get("source_hashes") == source_hashes() and value.get("macos_version") == validation_os())


def validation_os():
    parts=platform.mac_ver()[0].split('.')
    return '.'.join((parts+['0','0'])[:3])


def production_validated():
    return PRODUCTION_RESTORE_RELEASED and frontend_validated()


def compile_app(app, source_id):
    app = Path(app)
    executable = app / "Contents/MacOS/HaoGouInputGuard"
    executable.parent.mkdir(parents=True, exist_ok=True)
    scratch = project.ROOT / "build/input-source-guard"
    scratch.mkdir(parents=True, exist_ok=True)
    native = scratch / "guard-platform.o"
    subprocess.run(["xcrun", "clang", "-arch", "arm64", "-mmacosx-version-min=13.0", "-c",
                    str(project.ROOT / "input_source_guard_platform.m"), "-o", str(native)], check=True, capture_output=True)
    command = ["xcrun", "swiftc", "-swift-version", "5", "-target", "arm64-apple-macos13.0", "-import-objc-header",
               str(project.ROOT / "input_source_guard_platform.h"),
               *[str(project.ROOT / name) for name in COMMON + ["input_source_guard_production_main.swift"]],
               str(native), "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks", "-o", str(executable)]
    subprocess.run(command, check=True, capture_output=True, text=True)
    verified = production_validated()
    resources = app / "Contents/Resources"
    resources.mkdir(exist_ok=True)
    icon = project.ROOT / "build/assets/HaoGouSettings.icns"
    if icon.is_file(): shutil.copy2(icon, resources / "HaoGou.icns")
    identifier="dev.haogou.inputguard"+(".legacy" if source_id=="dev.sgoff.inputmethod.sogou.pinyin" else "")
    info = {"CFBundleIdentifier": identifier, "CFBundleName": "HaoGouInputGuard",
            "CFBundleDisplayName": "好狗输入源保持", "CFBundleExecutable": executable.name,
            "CFBundlePackageType": "APPL", "CFBundleVersion": project.CONFIG["build_number"],
            "CFBundleShortVersionString": project.CONFIG["version"], "LSUIElement": True,
            "LSMinimumSystemVersion": "13.0", "CFBundleIconFile": "HaoGou.icns",
            "HaoGouGuardTargetSource": source_id, "HaoGouGuardValidated": verified,
            "HaoGouGuardValidationOS": validation_os() if verified else ""}
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    identity = signing_identity()
    subprocess.run(["codesign", "--force", "--sign", identity, "--timestamp=none", str(app)], check=True, capture_output=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True, capture_output=True)
    return {"validated": verified, "source_hashes": source_hashes(), "app": str(app), "signing": "local" if identity != "-" else "adhoc"}


if __name__ == "__main__":
    print(json.dumps(compile_app(project.APP / "Contents/Helpers/HaoGouInputGuard.app",
                                project.CONFIG["input_source_identifier"]), ensure_ascii=False))
