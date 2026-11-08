"""Run isolated input, model-state and learning persistence experiments."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import time

import core_integrity
import project
from test_session import TestSession, sign, stop_process
from run_engine_host_tests import digest, program_fingerprint, synthetic_metadata, initial_identity

PROBE_SOURCES = ["engine_research_probe.mm", "engine_input_contract_probe.mm", "engine_learning_probe.mm"]


def compile_probe(session):
    frameworks = session.app / "Contents/Frameworks"
    target = session.root / "engine-research-probe.dylib"
    command = ["xcrun", "clang++", "-arch", "arm64", "-std=c++17", "-fobjc-arc", "-dynamiclib",
               "-framework", "Foundation", "-framework", "AppKit", "-framework", "Carbon",
               "-Wl,-needed_library," + str(frameworks / "HaoGou.dylib"),
               "-Wl,-needed_library," + str(frameworks / "HaoGouCoreBridge.dylib"),
               "-Wl,-rpath," + str(frameworks), *[str(project.ROOT / p) for p in PROBE_SOURCES], "-o", str(target)]
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode:
        (session.root / "research-build-errors.txt").write_text(result.stderr)
        raise RuntimeError("Research probe compilation failed: " + str(session.root))
    sign(target)
    return target


def force_degraded(session):
    session.validate()
    path = session.app / "Contents/MacOS/HaoGouInput"
    owner, native = core_integrity.native(path)
    offset = native.virtual_address_to_offset(0x100592fc8)
    data = bytearray(path.read_bytes())
    before = bytes.fromhex("02000052")
    after = bytes.fromhex("22008052")
    if data[offset:offset+4] != before:
        raise RuntimeError("Pinned host-flag computation does not match")
    original = digest(path)
    data[offset:offset+4] = after
    path.write_bytes(data)
    sign(path)
    sign(session.app)
    result = {"scope": "isolated test executable only", "address": "0x100592fc8",
              "before": before.hex(), "after": after.hex(), "meaning": "force ConfigKey 0x34 to true before initialization",
              "original_sha256": original, "modified_sha256": digest(path)}
    (session.root / "research-mutation.json").write_text(json.dumps(result, indent=2) + "\n")
    return result


def reset_seed(session, seed):
    session.validate()
    root = session.profile.parent.parent
    expected = Path.home() / "Library/Application Support" / session.namespace
    if root != expected or root.resolve() != root or root.is_symlink():
        raise RuntimeError("Synthetic root redirected")
    if any(p.is_symlink() for p in root.rglob("*")):
        raise RuntimeError("Synthetic data contains an unexpected symbolic link")
    shutil.rmtree(root)
    shutil.copytree(seed, root)


def launch(session, probe, kind, phase, label, guard_scenario=None):
    session.validate()
    session.lease()
    path = session.root / ("research-" + label + ".json")
    log_path = session.root / ("research-" + label + ".log")
    if path.exists() or log_path.exists():
        raise RuntimeError("Experiment label already exists")
    executable = session.app / "Contents/MacOS/HaoGouInput"
    env = os.environ.copy()
    env.update(DYLD_INSERT_LIBRARIES=str(probe), HAOGOU_RESEARCH_REPORT=str(path),
               HAOGOU_RESEARCH_KIND=kind, HAOGOU_RESEARCH_PHASE=phase)
    if guard_scenario is not None:
        env["HAOGOU_RESEARCH_GUARD_SCENARIO"] = guard_scenario
    start = time.monotonic()
    with log_path.open("xb") as log:
        process = subprocess.Popen([str(executable)], cwd=executable.parent, env=env,
                                   stdout=log, stderr=log, start_new_session=True)
        forced = False
        try:
            deadline = start + 45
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
    result = json.loads(path.read_text()) if path.exists() else {"passed": False, "failure": "process exited without report"}
    result.update(exit_code=process.returncode, forced_termination=forced, elapsed_seconds=round(time.monotonic()-start,3),
                  report=str(path), log=str(log_path), synthetic_file_metadata=synthetic_metadata(session.profile.parent.parent))
    if forced or process.returncode != 0:
        result["passed"] = False
    print(json.dumps({"session": session.namespace, "label": label, "passed": result["passed"],
                      "failure": result.get("failure"), "exit_code": result["exit_code"]}, ensure_ascii=False), flush=True)
    return result


def require(value, message):
    if not value:
        raise RuntimeError(message)


def run(output, section="all", flags=(False, True), selected_scenarios=None):
    output.mkdir(parents=True, exist_ok=False)
    result = {"schema": 1, "passed": False, "version": project.CONFIG["version"], "section": section, "groups": {}, "sessions": []}
    result["integrity"] = core_integrity.verify_product()
    protected = [project.APP, Path("/Library/Input Methods/SogouInput.app"),
                 Path("/Library/Input Methods/SGOffInput.app"), Path.home() / "Library/Input Methods/HaoGouInput.app"]
    baseline = {str(p): program_fingerprint(p) for p in protected}
    (output / "program-baseline.json").write_text(json.dumps(baseline, ensure_ascii=False, indent=2) + "\n")
    try:
        for degraded in flags:
            label = "degraded-" + str(int(degraded))
            print("准备模型与接口隔离组 " + label, flush=True)
            session = TestSession()
            result["sessions"].append({"group": label, "root": str(session.root), "namespace": session.namespace})
            session.prepare()
            seed = session.root / "research-seed"
            shutil.copytree(session.profile.parent.parent, seed)
            group = {"host_identity": initial_identity(session), "expected_degraded": degraded, "runs": {}}
            result["groups"][label] = group
            if degraded:
                group["isolated_flag_mutation"] = force_degraded(session)
            probe = compile_probe(session)
            if section != "learning":
                contract = launch(session, probe, "input", "contract", "input-contract")
                group["runs"]["input_contract"] = contract
                require(contract["passed"], "Input contract failed in " + label)
                require(contract["models_before"]["degraded"] == degraded, "Controlled model flag differs")
            scenarios = ["observe", "train_without_save", "train_and_save", "fail_save", "fail_retry"] if not degraded else ["train_and_save"]
            if selected_scenarios is not None:
                scenarios = selected_scenarios
            if section == "input":
                scenarios = []
            for scenario in scenarios:
                reset_seed(session, seed)
                existing = scenario in ("fail_existing", "retry_existing")
                record = {}
                if existing:
                    baseline_run = launch(session, probe, "learning", "train_and_save", scenario + "-baseline")
                    record["baseline"] = baseline_run
                    require(baseline_run["passed"] and (session.profile / "sgim_gd_usr.bin").is_file(), "Existing dictionary baseline not created")
                phase = {"fail_existing": "fail_save", "retry_existing": "fail_retry"}.get(scenario, scenario)
                training = launch(session, probe, "learning", phase, scenario)
                record["training"] = training
                group["runs"][scenario] = record
                require(training["passed"], "Learning invocation failed: " + scenario)
                require(training["models_before"]["degraded"] == degraded, "Controlled model flag differs")
                require(training["learning"]["rank_before"] == 0 if existing else training["learning"]["rank_before"] > 0,
                        "Synthetic starting rank differs")
                if scenario != "observe":
                    require(training["learning"]["rank_after"] == 0, "Explicit learning did not promote target")
                restart = launch(session, probe, "learning", "restart", scenario + "-restart")
                group["runs"][scenario]["restart"] = restart
                require(restart["passed"], "Restart query failed: " + scenario)
                preserved = restart["learning"]["rank_after"] == training["learning"]["rank_after"]
                group["runs"][scenario]["observed_rank_preserved"] = preserved
                if scenario in ("train_and_save", "fail_retry", "retry_existing"):
                    require(restart["learning"]["rank_after"] == 0, "Saved learning did not survive _exit: " + scenario)
                if scenario == "fail_save":
                    require(restart["learning"]["rank_after"] == training["learning"]["rank_before"], "Failed save unexpectedly persisted trained rank")
                if existing:
                    before_file = training["primary_dictionary_before_learning"]
                    after_file = training["primary_dictionary_after_failure"]
                    record["existing_dictionary_preserved_after_failure"] = before_file == after_file
        if section != "learning" and len(flags)==2:
            first = result["groups"]["degraded-0"]["runs"]["input_contract"]
            second = result["groups"]["degraded-1"]["runs"]["input_contract"]
            result["model_input_comparison"] = {"samples": len(first["model_input_samples"]),
                "candidates_equal": first["model_input_samples"] == second["model_input_samples"],
                "degraded_0": first["models_before"], "degraded_1": second["models_before"]}
        result["passed"] = True
    except Exception as error:
        result["failure"] = str(error)
    finally:
        differences = {}
        for p in protected:
            before, after = baseline[str(p)], program_fingerprint(p)
            changed = [key for key in sorted(before.keys() | after.keys()) if before.get(key) != after.get(key)]
            if changed:
                differences[str(p)] = changed
        result["program_file_or_link_differences"] = differences
        if differences:
            result["passed"] = False
        for item in result["sessions"]:
            for report in Path(item["root"]).glob("research-*.json"):
                shutil.copy2(report, output / (item["group"] + "-" + report.name))
        result["tool_hashes"] = {p: digest(project.ROOT / p) for p in PROBE_SOURCES +
                                ["run_engine_research.py", "test_session.py", "test_isolation.mm"]}
        (output / "results.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--section", choices=["all", "input", "learning"], default="all")
    parser.add_argument("--flag", choices=["0", "1", "both"], default="both")
    parser.add_argument("--scenarios", nargs="+", choices=["observe", "train_without_save", "train_and_save", "fail_save", "fail_retry", "fail_existing", "retry_existing"])
    args = parser.parse_args()
    flags=(False,True) if args.flag=="both" else (args.flag=="1",)
    result = run(args.output.resolve(), args.section, flags, args.scenarios)
    print(json.dumps({"passed": result["passed"], "failure": result.get("failure"),
                      "results": str(args.output.resolve() / "results.json")}, ensure_ascii=False))
    raise SystemExit(0 if result["passed"] else 1)
