import argparse
import hashlib
import json
from pathlib import Path
import shutil
import struct
import subprocess
import time

import candidate_skin
import core_integrity
import project
import release
from run_core_adapter_tests import build_bridge, run as run_adapter_tests

CAPSULES = project.ROOT / "private/core-capsules"


def unsigned_runtime_digest(path):
    data = bytearray(Path(path).read_bytes())
    if len(data) < 32 or struct.unpack_from("<II", data) != (0xFEEDFACF, 0x100000C):
        raise RuntimeError("Core runtime must be a thin ARM64 Mach-O program")
    commands, command_bytes = struct.unpack_from("<II", data, 16)
    if commands > command_bytes // 8 or 32 + command_bytes > len(data):
        raise RuntimeError("Invalid native load command bounds")
    position = 32
    signature_offset = None
    for _ in range(commands):
        if position + 8 > 32 + command_bytes:
            raise RuntimeError("Native load command exceeds its header")
        command, size = struct.unpack_from("<II", data, position)
        if size < 8 or position + size > 32 + command_bytes:
            raise RuntimeError("Invalid native load command size")
        if command == 0x1D:
            if size != 16 or signature_offset is not None:
                raise RuntimeError("Invalid native signature command")
            signature_offset, signature_size = struct.unpack_from("<II", data, position + 8)
            if signature_offset < 32 + command_bytes or signature_offset + signature_size > len(data):
                raise RuntimeError("Invalid native signature bounds")
            data[position + 8:position + 16] = bytes(8)
        elif command == 0x19:
            if size < 72:
                raise RuntimeError("Invalid native segment command")
            if bytes(data[position + 8:position + 24]).rstrip(b"\0") == b"__LINKEDIT":
                # Re-signing changes the signature tail and the segment's total sizes.
                struct.pack_into("<Q", data, position + 32, 0)
                struct.pack_into("<Q", data, position + 48, 0)
        position += size
    if signature_offset is None:
        raise RuntimeError("Native runtime has no signature command")
    return hashlib.sha256(data[:signature_offset]).hexdigest()


def native_fingerprint(path):
    unsigned_digest = unsigned_runtime_digest(path)
    owner, binary = core_integrity.native(path)
    return {
        "unsigned_runtime_sha256": unsigned_digest,
        "sections": {section.segment_name + "/" + section.name:
                     {"size": section.size, "sha256": hashlib.sha256(bytes(section.content)).hexdigest()}
                     for section in binary.sections if section.segment_name != "__LINKEDIT"},
        "libraries": [library.name for library in binary.libraries],
    }


def inventory(root):
    root = Path(root)
    result = {}
    for path in sorted(root.rglob("*")):
        if path.is_symlink():
            raise RuntimeError("A core capsule must not link to external programs or personal data")
        if path.is_file(): result[str(path.relative_to(root))] = release.digest(path)
    return result


def managed_root(root):
    supplied = Path(root)
    root = supplied.resolve()
    if root.parent != CAPSULES.resolve() or supplied.is_symlink():
        raise ValueError("Core capsule is outside the private managed directory")
    return root


def verify_core(root, app, *, allow_registered_replacements=False):
    root, app = managed_root(root), Path(app)
    manifest = json.loads((root / "manifest.json").read_text())
    expected = manifest["core"]
    if any(path.is_symlink() for path in [app, app / "Contents", app / "Contents/Resources",
                                        app / "Contents/MacOS", app / expected["executable"]]):
        raise RuntimeError("Frozen runtime paths must not redirect through links")
    if any(p.is_symlink() for p in (app / "Contents/Resources").rglob("*")):
        raise RuntimeError("Frozen runtime resources must not redirect through links")
    registered_replacements = 0
    for relative, digest in expected["resources"].items():
        actual_digest = release.digest(app / relative)
        if actual_digest == digest:
            continue
        if not allow_registered_replacements or not candidate_skin.allows_replacement(relative, digest, actual_digest):
            raise RuntimeError("A frozen runtime resource changed: " + relative)
        registered_replacements += 1
    actual_resources = {str(p.relative_to(app)) for p in (app / "Contents/Resources").rglob("*") if p.is_file()}
    if actual_resources != set(expected["resources"]):
        raise RuntimeError("Frozen runtime resource membership changed")
    if unsigned_runtime_digest(app / expected["executable"]) != expected["native_fingerprint"]["unsigned_runtime_sha256"]:
        raise RuntimeError("Frozen native runtime bytes changed outside the signature")
    if native_fingerprint(app / expected["executable"]) != expected["native_fingerprint"]:
        raise RuntimeError("Frozen native runtime sections or library dependencies changed")
    return {"passed": True, "native_sections_verified": len(expected["native_fingerprint"]["sections"]),
            "runtime_resource_files_verified": len(expected["resources"]),
            "registered_resource_replacements": registered_replacements}


def verify(root):
    root = managed_root(root)
    manifest = json.loads((root / "manifest.json").read_text())
    if manifest.get("schema") != 2 or manifest.get("interface_version") != 1:
        raise RuntimeError("Unsupported core capsule manifest")
    recorded = manifest["files"]
    actual = {name: digest for name, digest in inventory(root).items() if name != "manifest.json"}
    if actual != recorded:
        raise RuntimeError("Core capsule differs from its recorded program and interface files")
    app = root / "HaoGouInput.app"
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True, capture_output=True)
    subprocess.run(["codesign", "--verify", "--strict", str(root / "bridge/HaoGouCoreBridge.dylib")], check=True, capture_output=True)
    return {"capsule": str(root), "files_verified": len(actual), "core": verify_core(root, app),
            "acceptance": manifest["acceptance"], "personal_data_included": False}


def create():
    report = json.loads((project.ROOT / "build/verification.json").read_text())
    if report.get("status") != "backend_verified" or report.get("project") != project.CONFIG or report["build_hashes"] != release.build_hashes():
        raise RuntimeError("A current verified build is required before archiving the core")
    integrity = core_integrity.verify_product()
    inventory(project.APP)
    root = CAPSULES / (project.CONFIG["base_version"] + "-offline-" + project.CONFIG["version"] + "-" + str(time.time_ns()))
    root.mkdir(parents=True, mode=0o700)
    app = root / "HaoGouInput.app"
    subprocess.run(["ditto", str(project.APP), str(app)], check=True)
    if release.build_hashes() != report["build_hashes"] or inventory(app) != report["build_hashes"]:
        raise RuntimeError("The verified build changed during core archiving")
    bridge = root / "bridge/HaoGouCoreBridge.dylib"
    bridge.parent.mkdir()
    shutil.copy2(app/"Contents/Frameworks/HaoGouCoreBridge.dylib",bridge)
    for name in ["input_core_adapter.h", "input_core_adapter.mm","local_settings.h","local_settings.mm"]:
        shutil.copy2(project.ROOT / name, root / "bridge" / name)
    tests = run_adapter_tests(source=app, bridge=bridge)
    (root / "adapter-verification.json").write_text(json.dumps(tests, ensure_ascii=False, indent=2) + "\n")
    resources = {name: digest for name, digest in report["build_hashes"].items() if name.startswith("Contents/Resources/")}
    manifest = {
        "schema": 2, "interface_version": 1, "project_version": project.CONFIG["version"],
        "engine_base_version": project.CONFIG["base_version"],
        "kind": "opaque native runtime with retained candidate UI; in-process adapter; complete runnable app envelope",
        "acceptance": "backend_verified_frontend_pending",
        "core": {"executable": str(project.executable(app).relative_to(app)), "resources": resources,
                 "native_fingerprint": native_fingerprint(project.executable(app))},
        "outer_layers": ["Contents/Frameworks/HaoGou.dylib", str(project.settings_bundle(app).relative_to(app)), "bridge"],
        "core_integrity": integrity,
        "adapter": {"library": str(bridge.relative_to(root)), "training_and_restart_passed": tests["passed"]},
        "data_policy": "program and interface files only; learned dictionaries and statistics stay outside the capsule",
        "files": inventory(root),
    }
    (root / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n")
    result = verify(root)
    (project.ROOT / "build/core-capsule.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Archive or verify a private native core baseline; does not install or activate it.")
    parser.add_argument("action", choices=["create", "verify", "check-core"])
    parser.add_argument("--capsule", type=Path)
    parser.add_argument("--app", type=Path)
    args = parser.parse_args()
    if args.action == "create":
        result = create()
    else:
        if not args.capsule: parser.error("--capsule is required")
        if args.action == "verify": result = verify(args.capsule)
        else:
            if not args.app: parser.error("--app is required")
            verify(args.capsule)
            result = verify_core(args.capsule, args.app, allow_registered_replacements=True)
    print(json.dumps(result, ensure_ascii=False, indent=2))
