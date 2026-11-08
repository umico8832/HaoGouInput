"""Compare isolated engine behavior with and without an IMKServer instance."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import time

import core_integrity
import project
from test_session import TestSession, sign, stop_process


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def program_fingerprint(root):
    root = Path(root)
    files = {}
    for path in sorted(root.rglob("*")):
        relative = str(path.relative_to(root))
        if path.is_symlink():
            files[relative] = {"link": os.readlink(path)}
        elif path.is_file():
            files[relative] = {"sha256": digest(path)}
    if not files:
        raise RuntimeError("Program snapshot is empty: " + str(root))
    return files


def synthetic_metadata(root):
    return {str(p.relative_to(root)): {"size": p.stat().st_size, "mtime_ns": p.stat().st_mtime_ns}
            for p in root.rglob("*") if p.is_file() and not p.is_symlink()}


def compile_probe(session):
    shim = session.app / "Contents/Frameworks/HaoGou.dylib"
    bridge = session.app / "Contents/Frameworks/HaoGouCoreBridge.dylib"
    output = session.root / "engine-host-probe.dylib"
    command = ["xcrun", "clang++", "-arch", "arm64", "-std=c++17", "-fobjc-arc", "-dynamiclib",
               "-framework", "Foundation", "-framework", "AppKit", "-framework", "Carbon",
               "-Wl,-needed_library," + str(shim), "-Wl,-needed_library," + str(bridge),
               "-Wl,-rpath," + str(shim.parent), str(project.ROOT / "engine_host_probe.mm"), "-o", str(output)]
    result = subprocess.run(command, text=True, capture_output=True)
    if result.returncode:
        (session.root / "engine-host-build-errors.txt").write_text(result.stderr)
        raise RuntimeError("Probe compilation failed; see " + str(session.root / "engine-host-build-errors.txt"))
    sign(output)
    return output


def initial_identity(session):
    owner, native = core_integrity.native(session.app / "Contents/MacOS/HaoGouInput")
    raw = bytes(native.get_content_from_virtual_address(0x102a6c8e8, 32))
    _, _, pointer, size = struct.unpack("<4Q", raw)
    if not 0 < size < 200:
        raise RuntimeError("Pinned host comparison literal unavailable")
    expected = bytes(native.get_content_from_virtual_address(pointer, size)).decode("utf-8")
    return {"bundle_id": session.bundle_id, "expected_host_literal": expected,
            "expected_initial_degraded_flag": session.bundle_id != expected}


def launch(session, probe, group, phase):
    session.validate()
    session.lease()
    report = session.root / f"engine-host-{phase}.json"
    if report.exists():
        raise RuntimeError("Report already exists: " + str(report))
    executable = session.app / "Contents/MacOS/HaoGouInput"
    env = os.environ.copy()
    env.update(DYLD_INSERT_LIBRARIES=str(probe), HAOGOU_E2_REPORT=str(report),
               HAOGOU_E2_GROUP=group, HAOGOU_E2_PHASE=phase)
    log_path = session.root / f"engine-host-{phase}.log"
    started = time.monotonic()
    with log_path.open("xb") as log:
        process = subprocess.Popen([str(executable)], cwd=executable.parent, env=env,
                                   stdout=log, stderr=log, start_new_session=True)
        forced = False
        try:
            deadline = started + 40
            while process.poll() is None and time.monotonic() < deadline:
                time.sleep(0.1)
            if process.poll() is None:
                forced = True
                stop_process(process)
        finally:
            if process.poll() is None:
                forced = True
                stop_process(process)
            process.wait()
    result = json.loads(report.read_text()) if report.exists() else {
        "passed": False, "failed_stage": "process lifecycle", "failure": "process produced no report"}
    result.update(exit_code=process.returncode, forced_termination=forced,
                  elapsed_seconds=round(time.monotonic() - started, 3), report=str(report), log=str(log_path))
    if forced or process.returncode != 0:
        result["passed"] = False
    result["synthetic_file_metadata_after_exit"] = synthetic_metadata(session.profile.parent.parent)
    print(json.dumps({"group": group, "phase": phase, "passed": result["passed"],
                      "exit_code": result["exit_code"], "elapsed_seconds": result["elapsed_seconds"]}), flush=True)
    if not result["passed"]:
        raise ExperimentFailure(result)
    return result


class ExperimentFailure(RuntimeError):
    def __init__(self, result):
        super().__init__(result.get("failure", "Isolated engine experiment failed"))
        self.result = result


def restore_synthetic_seed(session, seed):
    session.validate()
    root = session.profile.parent.parent
    expected = Path.home() / "Library/Application Support" / session.namespace
    if root != expected or root.is_symlink() or root.resolve() != root:
        raise RuntimeError("Synthetic profile must not redirect")
    if any(p.is_symlink() for p in root.rglob("*")):
        raise RuntimeError("Unexpected symbolic link in synthetic test data")
    saved = session.root / "trained-synthetic-data"
    shutil.move(str(root), str(saved))
    shutil.copytree(seed, root)


def run(output):
    output.mkdir(parents=True, exist_ok=False)
    protected = [project.APP, Path("/Library/Input Methods/SogouInput.app"), project.INSTALL]
    retired = Path.home() / "Library/Input Methods/HaoGouInput.app"
    if retired.exists(): protected.append(retired)
    print("核对锁定程序及隔离前基线", flush=True)
    integrity = core_integrity.verify_product()
    before = {str(p): program_fingerprint(p) for p in protected}
    summary = {"schema": 1, "version": project.CONFIG["version"], "passed": False,
               "integrity": integrity, "groups": {}, "sessions": [],
               "scope": "A/B/D isolated synthetic engine experiment; no source registration or keyboard events",
               "run_loop_removed": False, "independent_sdk_verified": False, "xpc_verified": False}
    (output / "program-baseline.json").write_text(json.dumps(before, ensure_ascii=False, indent=2) + "\n")
    try:
        for group in ("A", "B", "D"):
            print("准备隔离实验组 " + group, flush=True)
            session = TestSession()
            summary["sessions"].append({"group": group, "root": str(session.root), "namespace": session.namespace})
            session.prepare()
            seed = session.root / "synthetic-seed"
            shutil.copytree(session.profile.parent.parent, seed)
            (session.root / "empty-resources").mkdir()
            probe = compile_probe(session)
            identity = initial_identity(session)
            result = {"identity": identity, "phases": {}}
            summary["groups"][group] = result
            phases = ("negative",) if group == "D" else ("training", "restart", "fresh")
            for phase in phases:
                if phase == "fresh":
                    restore_synthetic_seed(session, seed)
                phase_result = launch(session, probe, group, phase)
                result["phases"][phase] = phase_result
                if group != "D" and phase_result["initial_degraded_flag"] != identity["expected_initial_degraded_flag"]:
                    raise RuntimeError("Runtime degradation differs from the isolated host comparison")
            if group != "D":
                training, fresh = result["phases"]["training"], result["phases"]["fresh"]
                if training["input_cases"] != fresh["input_cases"] or training["target_rank_before"] != fresh["target_rank_before"]:
                    raise RuntimeError("Fresh synthetic profile did not recover original input results")
                result["fresh_profile_recovered_baseline"] = True
        a, b = summary["groups"]["A"], summary["groups"]["B"]
        for phase in ("training", "restart", "fresh"):
            left, right = a["phases"][phase], b["phases"][phase]
            for key in ("input_cases", "target_rank_before", "initial_degraded_flag"):
                if left[key] != right[key]:
                    raise RuntimeError(f"A/B difference in {phase}: {key}")
        summary["comparison"] = {"candidate_order_and_commits_equal": True, "phases_compared": 3,
            "input_cases_per_phase": len(a["phases"]["training"]["input_cases"]),
            "degraded_flag": a["phases"]["training"]["initial_degraded_flag"],
            "learning_promoted_to_first_and_survived_restart": True,
            "fresh_profile_recovered_baseline_in_both_groups": True}
        summary["passed"] = True
    except ExperimentFailure as exc:
        summary["failure"] = str(exc)
        summary["failed_result"] = exc.result
    except Exception as exc:
        summary["failure"] = str(exc)
    finally:
        differences = {}
        for path in protected:
            after = program_fingerprint(path)
            old = before[str(path)]
            changed = [name for name in sorted(old.keys() | after.keys()) if old.get(name) != after.get(name)]
            if changed:
                differences[str(path)] = changed
        summary["program_file_or_link_differences"] = differences
        if differences:
            summary["passed"] = False
        for item in summary["sessions"]:
            root = Path(item["root"])
            for report in root.glob("engine-host-*.json"):
                shutil.copy2(report, output / (item["group"] + "-" + report.name))
        summary["tool_hashes"] = {name: digest(project.ROOT / name)
                                  for name in ("run_engine_host_tests.py", "engine_host_probe.mm", "test_session.py", "test_isolation.mm")}
        (output / "results.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    arguments = parser.parse_args()
    result = run(arguments.output.resolve())
    print(json.dumps({"passed": result["passed"], "failure": result.get("failure"),
                      "results": str(arguments.output.resolve() / "results.json")}, ensure_ascii=False))
    raise SystemExit(0 if result["passed"] else 1)
