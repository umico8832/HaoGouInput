import argparse
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile

import component_policy
import core_capsule
import core_integrity
import project


def rejected(operation):
    try:
        operation()
    except (RuntimeError, FileNotFoundError):
        return True
    return False


def run(root):
    root = core_capsule.managed_root(root)
    core_capsule.verify(root)
    with tempfile.TemporaryDirectory(prefix="core-boundary-", dir=project.ROOT / "private") as temporary:
        app = Path(temporary) / "HaoGouInput.app"
        subprocess.run(["ditto", str(root / "HaoGouInput.app"), str(app)], check=True)
        checks = {"baseline_matches": core_capsule.verify_core(root, app)["passed"]}
        info = app / "Contents/HaoGouSettings.app/Contents/Info.plist"
        before = info.read_bytes()
        values = plistlib.loads(before)
        values["CFBundleDisplayName"] = "Boundary test settings"
        info.write_bytes(plistlib.dumps(values))
        for bundle in [app / "Contents/HaoGouSettings.app", app]:
            subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(bundle)], check=True, capture_output=True)
        checks["outer_settings_can_change"] = core_capsule.verify_core(root, app)["passed"]
        info.write_bytes(before)
        resource = app / "Contents/Resources/Skins/搜狗输入法默认皮肤/Skin/skin.plist"
        original_resource = resource.read_bytes()
        resource.unlink()
        checks["missing_candidate_resource_rejected"] = rejected(lambda: core_capsule.verify_core(root, app))
        resource.write_bytes(original_resource)
        extra = app / "Contents/Resources/unexpected-resource"
        extra.write_text("boundary fixture\n")
        checks["additional_core_resource_rejected"] = rejected(lambda: core_capsule.verify_core(root, app))
        extra.unlink()
        source = Path(temporary) / "external-resource"
        source.write_bytes(original_resource)
        resource.unlink()
        resource.symlink_to(source)
        checks["external_resource_link_rejected"] = rejected(lambda: core_capsule.verify_core(root, app))
        resource.unlink()
        resource.write_bytes(original_resource)
        executable = app / "Contents/MacOS/HaoGouInput"
        original_executable = executable.read_bytes()
        owner, native = core_integrity.native(executable)
        offset = native.get_section("__text").offset
        changed = bytearray(original_executable)
        changed[offset] ^= 1
        executable.write_bytes(changed)
        checks["native_instruction_change_rejected"] = rejected(lambda: core_capsule.verify_core(root, app))
        executable.write_bytes(original_executable)
        owner, native = core_integrity.native(executable)
        linkedit_offset = native.get_segment("__LINKEDIT").file_offset
        changed = bytearray(original_executable)
        changed[linkedit_offset] ^= 1
        executable.write_bytes(changed)
        checks["linkedit_payload_change_rejected"] = rejected(lambda: core_capsule.verify_core(root, app))
        executable.write_bytes(original_executable)
        forbidden = app / "Contents/SogouServices"
        forbidden.write_text("boundary fixture\n")
        checks["removed_component_return_rejected"] = rejected(lambda: component_policy.verify(app))
        forbidden.unlink()
        checks["restored_core_matches"] = core_capsule.verify_core(root, app)["passed"]
    if not all(checks.values()):
        raise RuntimeError("Core boundary regression failed: " + json.dumps(checks))
    return {"passed": True, "checks": checks, "installed_program_modified": False, "personal_data_read": False}


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--capsule", type=Path, required=True)
    args = parser.parse_args()
    result = run(args.capsule)
    report = project.ROOT.parent / ("outputs/核心边界校验-"+project.CONFIG["version"]+".json")
    report.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps(result, ensure_ascii=False, indent=2))
