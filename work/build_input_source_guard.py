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
FRONTEND_BUNDLE_ID = "dev.haogou.ht.guardfrontend"
FRONTEND_NAME = "好狗输入源保持取证（HT）"


def frontend_helper_identity(namespace, directory, source):
    return {"CFBundleIdentifier": FRONTEND_BUNDLE_ID, "CFBundleName": FRONTEND_NAME,
            "CFBundleDisplayName": FRONTEND_NAME, "HaoGouFrontendRole": "helper",
            "HaoGouFrontendNamespace": namespace, "HaoGouFrontendDirectory": str(directory),
            "HaoGouGuardTargetSource": source}


GUARD_RUNTIME = [
    "input_source_guard_policy.swift", "input_source_guard_coordinator.swift",
    "input_source_guard_mac.swift", "input_source_guard_storage.swift",
    "input_source_guard_service.swift", "input_source_guard_launch.swift",
    "input_source_guard_production_context.swift", "input_source_guard_production_main.swift",
]
RESTORE_SOURCES = GUARD_RUNTIME + [
    "input_source_guard_platform.h", "input_source_guard_platform.m",
    "input_source_guard_input.h", "input_source_guard_input.mm",
]
PRODUCTION_SWIFT = GUARD_RUNTIME + [
    "input_source_guard_app_requests.swift",
    "input_source_guard_settings.swift", "input_source_guard_test_context.swift",
]


def source_hashes():
    result = {}
    for name in RESTORE_SOURCES:
        data = (project.ROOT / name).read_bytes()
        if name.endswith(".swift"):
            # 只略过整个分支均专供 HT 的块。含嵌套条件或生产分支的块保留在指纹中。
            data = re.sub(rb"(?m)^#if HAOGOU_GUARD_FRONTEND\n(?:(?![ \t]*#)[^\n]*\n)*^#endif[ \t]*\n", b"", data)
        result[name] = hashlib.sha256(data).hexdigest()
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


def automatic_commit_valid(client, source):
    return (isinstance(client, dict) and client.get("active_context_source") == source and
            type(client.get("posted_key_pairs")) is int and client["posted_key_pairs"] == 7 and client.get("actual_text") == "美国" and
            client.get("marked_text") is False and client.get("restore_chinese_committed") is True)


def restored_field_valid(sample, source, start_key):
    if not isinstance(sample, dict):
        return False
    start, end = sample.get(start_key), sample.get("after_restore")
    return (type(sample.get("fixture_pid")) is int and sample["fixture_pid"] > 1 and
            all(type(t) in (int, float) and math.isfinite(t) for t in (start, end)) and 0 < start <= end and
            sample.get("client_source") == source and sample.get("active_context_source") == source)


def background_secure_restore_valid(client, source):
    sample = client.get("background_secure_input")
    return (restored_field_valid(sample, source, "before_abc") and sample.get("released") is True and
            type(sample.get("holder_pid")) is int and sample["holder_pid"] > 1 and sample["fixture_pid"] != sample["holder_pid"])


def abc_origin_sample_valid(client, source):
    sample = client.get("abc_origin_check")
    if not restored_field_valid(sample, source, "before_return"):
        return False
    times = [sample.get(key) for key in ("before_initial_abc", "same_field_abc_at", "yield_observed_until",
                                         "outside_abc_at", "before_return", "after_restore")]
    if not all(type(t) in (int, float) and math.isfinite(t) for t in times):
        return False
    initial, same_field, yielded, outside, returning, restored = times
    holder = sample.get("holder_pid")
    return (client.get("same_field_yielded") is True and client.get("excluded_abc_preserved") is True and
            type(holder) is int and holder > 1 and holder != sample["fixture_pid"] and
            0 < initial < same_field < yielded < outside < returning < restored and
            yielded - same_field >= 1.2 and restored - initial < 15)


def roman_exit_valid(client, source):
    sample = client.get("roman_field_exit")
    return (client.get("roman_field_forced_abc") is True and client.get("roman_field_exit_restored") is True and
            restored_field_valid(sample, source, "before_exit") and sample.get("source_before_exit") == "com.apple.keylayout.ABC")


def validated_frontend_report():
    path = project.ROOT / "build/input-source-guard/frontend-verification.json"
    try:
        if path.resolve() != path or not path.is_file() or path.stat().st_size > 131072:
            return None
        value = json.loads(path.read_text())
    except (ValueError, OSError):
        return None
    if not isinstance(value, dict):
        return None
    source = value.get("test_source")
    if not isinstance(source, str) or not re.fullmatch(r"dev\.ht[0-9]{3}t\.inputmethod\.test\.pinyin", source):
        return None
    valid = (value.get("status") == "completed" and value.get("level") == "L2" and
             value.get("manual_mode") is False and value.get("diagnostic_mode") is False and
             value.get("passed") is True and value.get("formal_profile_used") is False and
             idle_evidence_valid(value.get("idle")) and value.get("application_switch_verified") is True and
             value.get("restore_chinese_committed") is True and automatic_commit_valid(value.get("client"), source) and
             value.get("background_secure_selection_verified") is True and background_secure_restore_valid(value["client"], source) and
             value.get("abc_origin_verified") is True and abc_origin_sample_valid(value["client"], source) and
             value.get("roman_exit_selection_verified") is True and roman_exit_valid(value["client"], source) and
             value.get("source_hashes") == source_hashes())
    return value if valid else None


def frontend_validated():
    return validated_frontend_report() is not None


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
               *[str(project.ROOT / name) for name in PRODUCTION_SWIFT],
               str(native), "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks", "-o", str(executable)]
    subprocess.run(command, check=True, capture_output=True, text=True)
    evidence = validated_frontend_report() if PRODUCTION_RESTORE_RELEASED else None
    verified = evidence is not None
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
            "CFBundleAllowMixedLocalizations": True,
            "HaoGouGuardTargetSource": source_id, "HaoGouGuardValidated": verified,
            "HaoGouGuardValidationOS": evidence.get("macos_version", "") if verified else ""}
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    identity = signing_identity()
    subprocess.run(["codesign", "--force", "--sign", identity, "--timestamp=none", str(app)], check=True, capture_output=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True, capture_output=True)
    return {"validated": verified, "source_hashes": source_hashes(), "app": str(app), "signing": "local" if identity != "-" else "adhoc"}


if __name__ == "__main__":
    print(json.dumps(compile_app(project.APP / "Contents/Helpers/HaoGouInputGuard.app",
                                project.CONFIG["input_source_identifier"]), ensure_ascii=False))
