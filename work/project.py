import json
from pathlib import Path

ROOT = Path(__file__).resolve().parent
CONFIG = json.loads((ROOT / "project.json").read_text(encoding="utf-8"))
APP = ROOT / "build" / (CONFIG["name"] + ".app")
SETTINGS = APP / "Contents" / (CONFIG["settings_name"] + ".app")
INSTALL = Path("/Library/Input Methods/SGOffInput.app")
UPDATES = ROOT / "private/installation-updates"
PROFILE = Path.home() / "Library/Application Support/HaoGouInput/InputMethod/HaoGouPY"


def executable(app):
    import plistlib
    metadata = plistlib.loads((Path(app) / "Contents/Info.plist").read_bytes())
    name = metadata["CFBundleExecutable"]
    if Path(name).name != name:
        raise ValueError("Application executable must be a bundle-local name")
    return Path(app) / "Contents/MacOS" / name


def settings_bundle(app):
    candidates = [Path(app) / "Contents" / name for name in ("SGOffPreference.app", "HaoGouSettings.app")]
    present = [path for path in candidates if path.is_dir() and not path.is_symlink()]
    if len(present) != 1:
        raise ValueError("Expected exactly one settings application")
    return present[0]


def source_hashes():
    import hashlib
    import candidate_skin
    names=["project.json","base_program.json","project.py","build_offline.py","build_preferences.py",
           "component_policy.py","network_policy.py","device_grade_policy.py","native_network_policy.py","native_network_guards.json",
           "network_audit.py","network_review.json","run_native_network_tests.py","native_network_probe.mm","run_core_adapter_tests.py",
           "offline_compatibility.mm","offline_network.mm","offline_network.h","dictionary_save_guard.mm","dictionary_save_guard.h","dictionary_import.mm","dictionary_import.h",
           "statistics_storage.mm","statistics_storage.h","statistics_heatmap.mm","statistics_heatmap.h","local_settings.mm","local_settings.h",
           "input_core_adapter.mm","input_core_adapter.h","preferences_customization.mm",
           "input_source_guard_client.mm","input_source_guard_client.h","build_input_source_guard.py",
           "input_source_guard_input.h","input_source_guard_input.mm","input_source_guard_app_requests.swift",
           "input_source_guard_policy.swift","input_source_guard_coordinator.swift","input_source_guard_mac.swift",
           "input_source_guard_storage.swift","input_source_guard_service.swift","input_source_guard_settings.swift",
           "input_source_guard_production_context.swift","input_source_guard_production_main.swift",
           "input_source_guard_launch.swift",
           "data_access_lock.h","backup_storage.swift","backup_application.swift","backup_main.swift",
           "backup_platform.h","backup_platform.m","build_backup.py",
           "input_source_guard_test_context.swift","input_source_guard_platform.h","input_source_guard_platform.m",
           "ui_helpers.mm","ui_helpers.h","build_assets.swift","assets/haogou-letter-h.svg",
           "objc_original.txt","preferences-symbols.txt","preferences-objc.txt"]
    import build_settings_ui
    names += ["build_settings_ui.py", "settings_ui_bridge.h", "settings_ui_bridge.mm", "preferences_runtime.h"]
    names += [path.name for path in build_settings_ui.sources()]
    names += ["first_install.py", "first_install_tool.swift"]
    names += ["candidate_skin.py", *(candidate_skin.asset_path(name).as_posix() for name in candidate_skin.REPLACEMENTS)]
    return {name:hashlib.sha256((ROOT/name).read_bytes()).hexdigest() for name in names}


def rewrite_short_cstring(native, binary, offset, old, new):
    if len(new) > len(old):
        raise ValueError("Replacement exceeds the existing string storage")
    if bytes(native[offset:offset + len(old)]) != old:
        raise ValueError("Original string does not match")
    native[offset:offset + len(old)] = new + b"\0" * (len(old) - len(new))
    updated = 0
    for section in binary.sections:
        if section.name != "__cfstring":
            continue
        import struct
        pointer = binary.offset_to_virtual_address(offset)
        for position in range(section.offset, section.offset + section.size, 32):
            backing, length = struct.unpack_from("<QQ", native, position + 16)
            if backing == pointer:
                if length != len(old):
                    raise ValueError("Unexpected constant-string length")
                struct.pack_into("<Q", native, position + 24, len(new))
                updated += 1
    return updated


def write_runtime_header():
    fields = {
        "HAOGOU_INPUT_SOURCE": CONFIG["input_source_identifier"],
        "HAOGOU_SETTINGS_BUNDLE": CONFIG["settings_name"] + ".app",
        "HAOGOU_SETTINGS_IDENTIFIER": CONFIG["settings_identifier"],
        "HAOGOU_DISPLAY_NAME": CONFIG["display_name"],
    }
    path = ROOT / "build/project_runtime.h"
    path.parent.mkdir(exist_ok=True)
    path.write_text("\n".join("#define " + key + " @" + json.dumps(value, ensure_ascii=False)
                              for key, value in fields.items()) + "\n", encoding="utf-8")
    return path
