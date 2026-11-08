"""只在独立测试会话中检查性能对比的前置条件，不发送键盘事件。"""

import argparse
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import plistlib
import subprocess
import time

import project
from test_session import TestSession
import test_input_source


def write(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n")


def inspect_package(path):
    manifest = {}
    size = 0
    nested = []
    for item in sorted(path.rglob("*")):
        relative = str(item.relative_to(path))
        if item.is_symlink():
            manifest[relative] = "symlink:" + os.readlink(item)
        elif item.is_file():
            size += item.stat().st_size
            digest = hashlib.sha256()
            with item.open("rb") as stream:
                for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                    digest.update(chunk)
            manifest[relative] = digest.hexdigest()
        elif item.is_dir() and item.suffix == ".app":
            nested.append(relative)
    with (path / "Contents/Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    return {
        "project_version": info.get("HaoGouProjectVersion"),
        "engine_version": info.get("CFBundleShortVersionString"),
        "engine_build": info.get("CFBundleVersion"),
        "regular_file_bytes": size,
        "nested_app_count": len(nested), "nested_apps": nested,
        "file_and_link_count": len(manifest), "manifest": manifest,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--not-before")
    args = parser.parse_args()
    os.umask(0o077)
    if args.not_before:
        deadline = dt.datetime.fromisoformat(args.not_before).timestamp()
        while time.time() < deadline:
            time.sleep(max(0, min(1, deadline - time.time())))
    output = args.output.resolve()
    if output.parent != (project.ROOT.parent / "outputs").resolve():
        parser.error("output must be a new direct child of outputs")
    output.mkdir()
    packages = {
        "sogou": Path("/Library/Input Methods/SogouInput.app"),
        "haogou": project.INSTALL,
    }
    result = {
        "started_utc": dt.datetime.now(dt.timezone.utc).isoformat(),
        "status": "preparing", "key_events_posted": False, "window_opened": False,
        "original_sogou_launched": False,
        "environment": {
            "macos": subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip(),
            "model": subprocess.check_output(["sysctl", "-n", "hw.model"], text=True).strip(),
            "cpu": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
            "physical_memory_bytes": int(subprocess.check_output(["sysctl", "-n", "hw.memsize"], text=True)),
        },
    }
    write(output / "result.json", result)
    before = {label: inspect_package(path) for label, path in packages.items()}
    for label, data in before.items():
        write(output / (label + "-manifest-before.json"), data["manifest"])
    result["packages"] = {label: {k: v for k, v in data.items() if k != "manifest"}
                          for label, data in before.items()}
    session = None
    keeper = subprocess.Popen(["/usr/bin/caffeinate", "-i", "-w", str(os.getpid())])
    try:
        session = TestSession(foreground=True).prepare()
        result["session"] = str(session.root.relative_to(project.ROOT.parent))
        result["test_source"] = session.source_id
        result["status"] = "checking_isolation"
        write(output / "result.json", result)
        quiet_before = os.environ.get("HAOGOU_TEST_QUIET_STARTUP")
        os.environ["HAOGOU_TEST_QUIET_STARTUP"] = "1"
        try:
            result["isolation"] = session.check_isolation()
        finally:
            if quiet_before is None:
                os.environ.pop("HAOGOU_TEST_QUIET_STARTUP", None)
            else:
                os.environ["HAOGOU_TEST_QUIET_STARTUP"] = quiet_before
        result["registration"] = test_input_source.register(session)
        if result["registration"]["available"]:
            result["enablement"] = test_input_source.enable(session)
        else:
            result["enablement"] = {"ready": False, "reason": "not_enumerated"}
        result["status"] = "ready_for_next_stage" if result["enablement"]["ready"] else "pending_system_enablement"
        result["original_sogou_isolation"] = {
            "status": "not_implemented",
            "reason": "Existing TestSession supports HaoGou snapshots and recompiles the offline compatibility layer; it is unsuitable for an unmodified Sogou comparison.",
        }
    except Exception as error:
        result["status"] = "preflight_failed"
        result["error_type"] = type(error).__name__
        result["error"] = str(error)
    finally:
        if session is not None:
            try:
                result["cleanup"] = test_input_source.stop(session)
            except Exception as error:
                result["cleanup"] = {"removed": False, "error": str(error)}
        keeper.terminate()
        keeper.wait(timeout=5)
        result["installed_packages_unchanged"] = {
            label: inspect_package(path)["manifest"] == before[label]["manifest"]
            for label, path in packages.items()
        }
        result["ended_utc"] = dt.datetime.now(dt.timezone.utc).isoformat()
        write(output / "result.json", result)
    print(json.dumps({k: result.get(k) for k in
                      ("status", "session", "registration", "enablement", "cleanup",
                       "installed_packages_unchanged", "error")}, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
