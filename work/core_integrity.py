import hashlib
import json
from pathlib import Path

import candidate_skin
import lief
import project
import network_policy
import component_policy
import device_grade_policy
import native_network_policy

SOURCE = project.ROOT / "private/backup-6.25.1.11973/SogouInput.app"


def digest(path):
    result = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for block in iter(lambda: stream.read(4 * 1024 * 1024), b""):
            result.update(block)
    return result.hexdigest()


def verify_baseline(source=SOURCE):
    baseline = json.loads((project.ROOT / "base_program.json").read_text())
    for relative, expected in baseline["files"].items():
        if digest(Path(source) / relative) != expected:
            raise RuntimeError("Original program differs from the pinned baseline: " + relative)
    return {"version": baseline["version"], "executables_verified": len(baseline["files"])}


def native(path):
    owner = lief.MachO.parse(str(path))
    return owner, next(b for b in owner if str(b.header.cpu_type).endswith("ARM64"))


def verify_text(original_path, modified_path, patches):
    original_owner, original = native(original_path)
    modified_owner, modified = native(modified_path)
    section = original.get_section("__text")
    expected = bytearray(section.content)
    for patch in patches:
        before, after = bytes.fromhex(patch["before"]), bytes.fromhex(patch["after"])
        offset = patch["offset"] - section.offset
        if offset < 0 or offset + len(before) > len(expected):
            raise RuntimeError("Patch falls outside the original text section")
        if bytes(expected[offset:offset + len(before)]) != before or len(before) != len(after):
            raise RuntimeError("Patch preimage differs from the original text")
        expected[offset:offset + len(after)] = after
    if bytes(modified.get_section("__text").content) != expected:
        raise RuntimeError("Native instructions changed outside the recorded patches")
    return {"recorded_patches": len(patches), "unrecorded_instruction_changes": 0}


def verify_product(app=project.APP):
    baseline = verify_baseline()
    main = json.loads((project.ROOT / "build/patch-manifest.json").read_text())
    settings = json.loads((project.ROOT / "build/settings-patch-manifest.json").read_text())
    changed = {patch["symbol"] for patch in main["method_patches"]}
    if changed & network_policy.PROTECTED_METHODS:
        raise RuntimeError("A protected input or state-cleanup method was patched")
    if not set(network_policy.ENTRY_GUARDS) | set(network_policy.NIL_ENTRY_GUARDS) <= changed:
        raise RuntimeError("An offline network entry guard is missing")
    result = {
        "baseline": baseline,
        "main": verify_text(SOURCE / "Contents/MacOS/SogouInput", project.executable(app), main["method_patches"]),
        "settings": verify_text(SOURCE / "Contents/SogouPreference.app/Contents/MacOS/SogouPreference", project.executable(project.settings_bundle(app)), settings["patches"]),
    }
    result["device_grade"] = {"main": device_grade_policy.verify(main["method_patches"]),
                              "settings": device_grade_policy.verify(settings["patches"])}
    result["native_network"] = {"main": native_network_policy.verify(main["method_patches"], "main"),
                                "settings": native_network_policy.verify(settings["patches"], "settings")}
    resource = Path("Contents/Resources/SogouImeKernelResources.bundle")
    expected = {str(p.relative_to(SOURCE / resource)): digest(p) for p in (SOURCE / resource).rglob("*") if p.is_file()}
    actual = {str(p.relative_to(app / resource)): digest(p) for p in (app / resource).rglob("*") if p.is_file()}
    if not expected or expected != actual:
        raise RuntimeError("Bundled engine resources differ from the original program")
    result["bundled_engine_resources_verified"] = len(expected)
    result["candidate_skin"] = candidate_skin.verify(SOURCE, Path(app), component_policy.RETAINED_SKINS)
    result["offline_entry_guards"] = len(network_policy.ENTRY_GUARDS)
    result["protected_methods_unpatched"] = len(network_policy.PROTECTED_METHODS)
    result["components"] = component_policy.verify(app)
    if any((app / "Contents/Resources" / name).exists() for name in network_policy.REMOVED_RESOURCES):
        raise RuntimeError("Removed recommendation assets are still bundled")
    return result


if __name__ == "__main__":
    print(json.dumps(verify_product(), ensure_ascii=False, indent=2))
