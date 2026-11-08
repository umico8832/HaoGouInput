"""Validate the protected native user-dictionary fallback in isolated HT sessions."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

import core_integrity
import project
from run_engine_host_tests import digest, initial_identity, program_fingerprint, synthetic_metadata
from run_engine_research import compile_probe, launch, reset_seed
from test_session import TestSession


SCENARIOS = (
    "fallback_success",
    "existing_copy_failure",
    "existing_commit_failure",
    "retry_existing_copy_failure",
    "first_copy_failure",
)
TOOL_FILES = (
    "dictionary_save_guard.h", "dictionary_save_guard.mm", "dictionary_save_guard_probe.mm",
    "engine_research_probe.mm", "engine_learning_probe.h", "engine_learning_probe.mm",
    "engine_input_contract_probe.h", "engine_input_contract_probe.mm",
    "run_engine_research.py", "run_engine_host_tests.py", "run_dictionary_save_guard_tests.py",
    "test_session.py", "test_isolation.h", "test_isolation.mm", "developer_window.h",
    "development_hygiene.py", "test_sources.swift", "core_integrity.py", "audit_binary.py",
)


def tool_hashes():
    return {name: digest(project.ROOT / name) for name in TOOL_FILES}


def require(value, message):
    if not value:
        raise RuntimeError(message)


def cleanup_session(session):
    import development_hygiene

    session.validate()
    profile_root = session.profile.parent.parent
    expected = Path.home() / "Library/Application Support" / session.namespace
    if profile_root != expected or profile_root.resolve() != profile_root or profile_root.is_symlink():
        raise RuntimeError("Refusing to clean an unexpected synthetic profile")
    descriptor_path = session.root / "session.json"
    descriptor = json.loads(descriptor_path.read_text())
    if (descriptor.get("namespace") != session.namespace or descriptor.get("app") != str(session.app)
            or descriptor.get("owner_pid") != os.getpid() or not descriptor.get("ready")
            or descriptor.get("foreground")):
        raise RuntimeError("Synthetic session descriptor differs from its allocated paths")
    info = development_hygiene.session_info(session.root)
    if development_hygiene.owned_processes(info, development_hygiene.processes()):
        raise RuntimeError("Synthetic session still has a running process")
    for directory in (session.root, profile_root):
        opened = subprocess.run(["lsof", "-nP", "+D", str(directory)], capture_output=True, text=True, timeout=30)
        if opened.returncode != 1 or opened.stdout.strip():
            raise RuntimeError("Synthetic session has open files or cannot be checked")
    reports = session.root / "reports"
    if reports.is_symlink() or reports.resolve() != reports:
        raise RuntimeError("Synthetic report directory redirects")
    reports.mkdir(exist_ok=True)
    retained = []
    for item in list(session.root.iterdir()):
        if item in (descriptor_path, reports):
            continue
        if item.suffix == ".json":
            destination = reports / item.name
            os.replace(item, destination)
            retained.append(destination.name)
        elif item.is_dir():
            shutil.rmtree(item)
        elif item.suffix not in (".log", ".txt"):
            item.unlink()
    descriptor.update(archived=True, ready=False, archive_reason="dictionary-save-guard-test", archived_reports=sorted(retained))
    descriptor_path.write_text(json.dumps(descriptor, ensure_ascii=False, indent=2) + "\n")
    shutil.rmtree(profile_root)
    profile_root.mkdir(mode=0o700)
    (profile_root / "haogou-test-reservation.json").write_text(
        json.dumps({"namespace": session.namespace, "archived": True}) + "\n")


def archive_session(session, output):
    try:
        for report in session.root.glob("*.json"):
            destination = output / (session.namespace + "-" + report.name)
            if not destination.exists():
                shutil.copy2(report, destination)
        cleanup_session(session)
        return {"session": session.namespace, "archived": True}
    except Exception as error:
        return {"session": session.namespace, "archived": False, "retained": str(session.root), "reason": str(error)}


def run_unit_probe():
    with tempfile.TemporaryDirectory(prefix="haogou-dictionary-save-guard-") as temporary:
        directory = Path(temporary)
        common = ["xcrun", "clang++", "-arch", "arm64", "-std=c++17", "-fobjc-arc",
                  "-DHAOGOU_SAVE_GUARD_TEST=1", "-framework", "Foundation"]
        guard = str(project.ROOT / "dictionary_save_guard.mm")
        probe = str(project.ROOT / "dictionary_save_guard_probe.mm")
        library = directory / "guard.dylib"
        commands = [
            common + [guard, probe, "-o", str(directory / "direct")],
            common + ["-dynamiclib", guard, "-o", str(library)],
            common + ["-DHAOGOU_SAVE_GUARD_NATIVE_STUB=1", "-Wl,-export_dynamic",
                      "-Wl,-needed_library," + str(library), probe, "-o", str(directory / "interpose")],
        ]
        for command in commands:
            build = subprocess.run(command, capture_output=True, text=True, timeout=60)
            if build.returncode:
                raise RuntimeError("Dictionary save guard unit probe failed to compile: " + build.stderr)
        reports = {}
        for name in ("direct", "interpose"):
            run = subprocess.run([str(directory / name)], capture_output=True, text=True, timeout=30)
            if run.returncode:
                raise RuntimeError("Dictionary save guard " + name + " probe failed: " + run.stderr)
            reports[name] = json.loads(run.stdout)
            require(reports[name].get("passed") is True, "Dictionary save guard unit probe did not pass")
        return {"passed": True, "probes": reports}


def run(output: Path):
    from release import build_hashes

    output = output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    protected = [project.APP, Path("/Library/Input Methods/SogouInput.app"), project.INSTALL]
    retired = Path.home() / "Library/Input Methods/HaoGouInput.app"
    if retired.exists(): protected.append(retired)
    baseline = {str(path): program_fingerprint(path) for path in protected}
    result = {"schema": 2, "passed": False, "version": project.CONFIG["version"],
              "scenarios": {}, "cleanup": [],
              "build_sources": project.source_hashes(), "build_hashes": build_hashes(),
              "tool_hashes": tool_hashes()}
    (output / "program-baseline.json").write_text(json.dumps(baseline, ensure_ascii=False, indent=2) + "\n")
    sessions = []
    try:
        result["integrity"] = core_integrity.verify_product()
        result["unit_probe"] = run_unit_probe()
        for scenario in SCENARIOS:
            session = TestSession()
            sessions.append(session)
            session.prepare()
            seed = session.root / "dictionary-save-guard-seed"
            shutil.copytree(session.profile.parent.parent, seed)
            record = {"host_identity": initial_identity(session), "session": session.namespace}
            result["scenarios"][scenario] = record
            existing = "existing" in scenario
            if existing:
                baseline_run = launch(session, compile_probe(session), "learning", "train_and_save", scenario + "-baseline")
                record["baseline"] = baseline_run
                require(baseline_run["passed"], scenario + ": baseline learning failed")
                require((session.profile / "sgim_gd_usr.bin").is_file(), scenario + ": baseline dictionary missing")
            else:
                reset_seed(session, seed)

            probe = compile_probe(session)
            guarded = launch(session, probe, "learning", "guard", scenario, guard_scenario=scenario)
            record["guarded"] = guarded
            require(guarded["passed"], scenario + ": guarded process failed")
            require(guarded["guard_hits_after_save"] > 0, scenario + ": guard did not observe native fallback")
            require(guarded["refused_primary_dictionary_renames"] > 0, scenario + ": native rename fault was not reached")

            if scenario == "fallback_success":
                require(guarded["guard_save"]["passed"], "fallback success returned an error")
                require(guarded["primary_dictionary_after_guard_save"]["exists"], "fallback success did not create dictionary")
            else:
                require(not guarded["guard_save"]["passed"], scenario + ": injected protected failure was not reported")
                require(guarded["guard_save"]["error_code"] == 7, scenario + ": persistence error code differs")
                if "copy_failure" in scenario:
                    require(guarded["refused_guard_copy_operations"] > 0, scenario + ": guard copy fault missed")
                if "commit_failure" in scenario:
                    require(guarded["refused_guard_commit_operations"] > 0, scenario + ": guard commit fault missed")
                if existing:
                    require(guarded["primary_dictionary_before_learning"] == guarded["primary_dictionary_after_guard_save"],
                            scenario + ": existing dictionary changed after failed protected save")
                else:
                    require(not guarded["primary_dictionary_after_guard_save"]["exists"],
                            scenario + ": failed first save created dictionary")
            if scenario.startswith("retry_"):
                require(guarded["guard_retry_save"]["passed"], scenario + ": retry was not successful")
                require(guarded["primary_dictionary_after_retry"]["exists"], scenario + ": retry dictionary missing")

            restart = launch(session, probe, "learning", "restart", scenario + "-restart")
            record["restart"] = restart
            require(restart["passed"], scenario + ": restart query failed")
            if scenario == "first_copy_failure":
                require(restart["learning"]["rank_after"] > 0, scenario + ": failed first save persisted learning")
            else:
                require(restart["learning"]["rank_after"] == 0, scenario + ": expected saved learning was not retained")
            record["synthetic_file_metadata"] = synthetic_metadata(session.profile.parent.parent)
            for report in session.root.glob("research-*.json"):
                shutil.copy2(report, output / (scenario + "-" + report.name))
            result["cleanup"].append(archive_session(session, output))
            sessions.remove(session)
        result["passed"] = True
    except Exception as error:
        result["failure"] = str(error)
    finally:
        for session in list(sessions):
            result["cleanup"].append(archive_session(session, output))
            sessions.remove(session)
        differences = {}
        verification_errors = []
        for path in protected:
            try:
                before, after = baseline[str(path)], program_fingerprint(path)
                changed = [key for key in sorted(before.keys() | after.keys()) if before.get(key) != after.get(key)]
                if changed:
                    differences[str(path)] = changed
            except Exception as error:
                differences[str(path)] = ["fingerprint_unavailable"]
                verification_errors.append({"check": "program_fingerprint", "path": str(path), "error": str(error)})
        result["program_file_or_link_differences"] = differences
        if differences:
            result["passed"] = False
        for field, expected, current in (
                ("sources_unchanged", result["build_sources"], project.source_hashes),
                ("tools_unchanged", result["tool_hashes"], tool_hashes),
                ("build_unchanged", result["build_hashes"], build_hashes)):
            try:
                result[field] = expected == current()
            except Exception as error:
                result[field] = False
                verification_errors.append({"check": field, "error": str(error)})
        result["verification_errors"] = verification_errors
        if not all(result[name] for name in ("sources_unchanged", "tools_unchanged", "build_unchanged")):
            result["passed"] = False
            result.setdefault("failure", "Build, production sources or experiment tools changed or became unreadable during verification")
        (output / "results.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    return result


if __name__ == "__main__":
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    report = run(args.output)
    print(json.dumps({"passed": report["passed"], "failure": report.get("failure"),
                      "results": str(args.output.resolve() / "results.json")}, ensure_ascii=False))
    raise SystemExit(0 if report["passed"] else 1)
