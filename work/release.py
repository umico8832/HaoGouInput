import argparse
import ast
import contextlib
import fcntl
import hashlib
import json
import os
import pathlib
import stat
import subprocess
import sys
import tempfile
import time

import project

ROOT = project.ROOT
VERIFICATION_SCHEMA = 2


def digest(path):
    result = hashlib.sha256()
    with path.open("rb") as handle:
        for data in iter(lambda: handle.read(4 * 1024 * 1024), b""):
            result.update(data)
    return result.hexdigest()


def build_inventory(app=None):
    app = pathlib.Path(app if app is not None else project.APP)
    if app.is_symlink() or not app.is_dir():
        raise RuntimeError("Build must be a real application directory")
    root = app.resolve()
    hashes, metadata = {}, {}
    for path in sorted(app.rglob("*")):
        relative = path.relative_to(app).as_posix()
        mode = path.lstat().st_mode
        if stat.S_ISLNK(mode):
            target = path.resolve(strict=True)
            if target != root and root not in target.parents:
                raise RuntimeError("Build contains an external symlink: " + relative)
            hashes[relative] = "symlink:" + os.readlink(path)
            kind = "symlink"
        elif stat.S_ISREG(mode):
            hashes[relative] = digest(path)
            kind = "file"
        elif stat.S_ISDIR(mode):
            kind = "directory"
        else:
            raise RuntimeError("Build contains a special file: " + relative)
        metadata[relative] = {"kind": kind, "mode": stat.S_IMODE(mode)}
    if not hashes:
        raise RuntimeError("Build contains no files")
    return hashes, metadata


def build_hashes():
    return build_inventory()[0]


def verification_tool_hashes():
    import source_bundle
    names = sorted(relative for relative in source_bundle.active_allowlist()
                   if relative.startswith("work/") and pathlib.Path(relative).suffix in {".py", ".m", ".mm", ".h", ".swift"})
    return {name: digest(ROOT.parent / name) for name in names}


@contextlib.contextmanager
def release_lock():
    (ROOT / "build").mkdir(parents=True, exist_ok=True)
    with (ROOT / "build/.release.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise RuntimeError("Another verification or packaging operation is running") from error
        yield


def ensure_unchanged(sources, inventory, tools):
    if project.source_hashes() != sources:
        raise RuntimeError("Production sources changed during verification or packaging")
    if build_inventory() != inventory:
        raise RuntimeError("Build changed during verification or packaging")
    if verification_tool_hashes() != tools:
        raise RuntimeError("Verification tools changed during verification or packaging")


def validate_verification_report(report):
    if (ROOT / "build/verification-in-progress.json").exists():
        raise RuntimeError("The latest verification did not complete; rerun verification")
    if report.get("schema") != VERIFICATION_SCHEMA or report.get("status") != "backend_verified":
        raise RuntimeError("A complete current-format backend verification report is required")
    if report.get("project") != project.CONFIG:
        raise RuntimeError("Project configuration changed after verification")
    ensure_unchanged(report.get("build_sources"),
                     (report.get("build_hashes"), report.get("build_metadata")),
                     report.get("verification_tools"))
    return report


def dictionary_save_verification(report_path=None):
    import run_dictionary_save_guard_tests
    if report_path is None:
        output=ROOT.parent/"outputs"/("dictionary-save-guard-"+str(time.time_ns()))
        result=run_dictionary_save_guard_tests.run(output)
    else:
        report_path=pathlib.Path(report_path)
        result=json.loads(report_path.read_text())
    if result.get("passed") is not True or result.get("program_file_or_link_differences") != {}:
        raise RuntimeError("Dictionary save guard verification failed")
    if result.get("schema") != 2 or not all(result.get(name) is True for name in
                                            ("sources_unchanged", "tools_unchanged", "build_unchanged")):
        raise RuntimeError("Dictionary save guard report lacks start-to-finish evidence")
    if result.get("post_run_attestation") is not None:
        raise RuntimeError("Dictionary save guard requires a complete run using the current tools")
    if result.get("version") != project.CONFIG["version"] or result.get("unit_probe", {}).get("passed") is not True:
        raise RuntimeError("Dictionary save guard version or standalone probe is incomplete")
    if set(result.get("scenarios", {})) != set(run_dictionary_save_guard_tests.SCENARIOS):
        raise RuntimeError("Dictionary save guard scenarios are incomplete")
    if result.get("build_sources")!=project.source_hashes():
        raise RuntimeError("Dictionary save guard report does not match current production sources")
    if result.get("build_hashes")!=build_hashes():
        raise RuntimeError("Dictionary save guard report does not match current build")
    hashes=result.get("tool_hashes",{})
    required = set(run_dictionary_save_guard_tests.TOOL_FILES)
    if set(hashes) != required or any(digest(ROOT/name)!=value for name,value in hashes.items()):
        raise RuntimeError("Dictionary save guard test sources changed after verification")
    return result


def verify(dictionary_save_report=None):
    with release_lock():
        marker = ROOT / "build/verification-in-progress.json"
        marker.write_text(json.dumps({"started_ns": time.time_ns(), "status": "running"}) + "\n")
        _verify(dictionary_save_report)
        marker.unlink()


def _verify(dictionary_save_report=None):
    import source_bundle
    # 打包清单漏登记新的源码或工具时，在跑完整回归之前就停下。
    source_bundle.checked_files()
    sources = project.source_hashes()
    inventory = build_inventory()
    tools = verification_tool_hashes()
    import core_integrity
    import run_contacts_tests
    import run_layout_tests
    import run_network_tests
    import run_core_adapter_tests
    import run_settings_tests
    import run_settings_ui_bridge_tests
    import development_hygiene
    import test_process_lifecycle
    import run_statistics_popover_tests
    import run_settings_window_tests
    import run_settings_navigation_tests
    import run_custom_phrases_tests
    import run_statistics_tests
    import run_device_grade_tests
    import run_native_network_tests
    import network_audit
    import run_input_source_guard_tests
    import run_backup_tests
    import run_dictionary_import_tests
    manifest=json.loads((ROOT/"build/patch-manifest.json").read_text())
    if manifest.get("build_sources")!=sources:
        raise RuntimeError("Production sources changed after the build; run make build before verification")
    cached_save_report=dictionary_save_verification(dictionary_save_report) if dictionary_save_report else None
    for path in ROOT.glob("*.py"):
        ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(project.APP)], check=True)
    harness_log = ROOT / "build/delivery-regressions.log"
    with harness_log.open("w") as log:
        subprocess.run([sys.executable, "-B", "-m", "unittest", "-v",
                        "delivery_regressions", "test_dictionary_guard_harness", "test_development_hygiene", "test_single_installation"],
                       cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, check=True)
    test = run_contacts_tests.TEST
    run_contacts_tests.prepare()
    executable = test / "local-regressions"
    subprocess.run(["xcrun", "clang++", "-arch", "arm64", "-mmacosx-version-min="+project.CONFIG["minimum_macos"], "-std=c++17", "-fobjc-arc", "-framework", "Foundation", "-framework", "AppKit", str(ROOT/"local_regressions.mm"), str(ROOT/"statistics_storage.mm"), str(ROOT/"ui_helpers.mm"), "-o", str(executable)], check=True)
    subprocess.run([str(executable), str(test/"regressions")], check=True)
    results = {
        "delivery_regressions": {"passed": True, "log": str(harness_log)},
        "core_integrity": core_integrity.verify_product(),
        "test_isolation": run_contacts_tests.SESSION.check_isolation(),
        "regressions": json.loads((test/"regressions/summary.json").read_text()),
        "training": run_contacts_tests.phase("training", train=True),
        "restart": run_contacts_tests.phase("restart"),
        "settings": run_contacts_tests.phase("settings", settings=True),
        "layout": run_layout_tests.run(test, run_contacts_tests.PROFILE),
        "network": run_network_tests.run(run_contacts_tests.SESSION),
        "network_audit": network_audit.verify(),
        "native_network": run_native_network_tests.run(),
        "core_adapter": run_core_adapter_tests.run(),
        "local_settings": run_settings_tests.run(),
        "settings_ui_bridge":run_settings_ui_bridge_tests.run(run_contacts_tests.SESSION),
        "test_process_lifecycle":test_process_lifecycle.run(),
        "statistics_popover":run_statistics_popover_tests.run(),
        "settings_window":run_settings_window_tests.run(),
        "settings_navigation":run_settings_navigation_tests.run(run_contacts_tests.SESSION),
        "custom_phrases":run_custom_phrases_tests.run(),
        "statistics_persistence":run_statistics_tests.run(),
        "device_grade":run_device_grade_tests.run(),
        "input_source_guard":run_input_source_guard_tests.run(run_contacts_tests.SESSION,register_source=False),
        "data_backup":run_backup_tests.run(),
        "dictionary_import":run_dictionary_import_tests.run(),
        "dictionary_save_guard":cached_save_report or dictionary_save_verification(),
    }
    ensure_unchanged(sources, inventory, tools)
    results["schema"] = VERIFICATION_SCHEMA
    results["build_sources"]=sources
    results["project"] = project.CONFIG
    results["test_directory"] = str(test)
    results["build_hashes"], results["build_metadata"] = inventory
    results["verification_tools"] = tools
    results["keyboard_frontend"] = "pending: isolated input-source availability and real keyboard acceptance; never substitute the formal input source"
    results["status"] = "backend_verified"
    path = ROOT/"build/verification.json"
    hygiene=development_hygiene.plan(keep=2,older_than_hours=0)[1]
    hygiene["mode"]="audit_only"
    results["development_hygiene"]=hygiene
    ensure_unchanged(sources, inventory, tools)
    temporary = path.with_suffix(".tmp")
    temporary.write_text(json.dumps(results, ensure_ascii=False, indent=2)+"\n", encoding="utf-8")
    temporary.replace(path)
    print(json.dumps({"backend_verified": True, "report": str(path)}, ensure_ascii=False))


def package():
    with release_lock():
        _package()


def _package():
    report_path = ROOT/"build/verification.json"
    report = validate_verification_report(json.loads(report_path.read_text()))
    outputs = ROOT.parent/"outputs"
    outputs.mkdir(parents=True, exist_ok=True)
    archive = outputs/("HaoGouInput-"+project.CONFIG["version"]+"-arm64.zip")
    checksum_path = outputs/("SHA256-HaoGouInput-"+project.CONFIG["version"]+".txt")
    output_report = outputs/("HaoGouInput-"+project.CONFIG["version"]+"-验证.json")
    destinations = (archive, checksum_path, output_report)
    if any(path.exists() or path.is_symlink() for path in destinations):
        raise RuntimeError("Release output exists; preserve it before replacing")
    with tempfile.TemporaryDirectory(prefix=".haogou-release-", dir=outputs) as temporary:
        stage = pathlib.Path(temporary)
        staged_archive = stage/archive.name
        subprocess.run(["codesign", "--verify", "--deep", "--strict", str(project.APP)], check=True)
        subprocess.run(["ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", str(project.APP), str(staged_archive)], check=True)
        extracted_root = stage/"extracted"
        extracted_root.mkdir()
        subprocess.run(["ditto", "-x", "-k", str(staged_archive), str(extracted_root)], check=True)
        extracted = extracted_root/project.APP.name
        subprocess.run(["codesign", "--verify", "--deep", "--strict", str(extracted)], check=True)
        if build_inventory(extracted) != (report["build_hashes"], report["build_metadata"]):
            raise RuntimeError("Extracted archive differs from verified build")
        validate_verification_report(report)
        checksum = digest(staged_archive)
        (stage/checksum_path.name).write_text(checksum+"  "+archive.name+"\n")
        report["archive"] = {"name": archive.name, "sha256": checksum, "extraction_verified": True, "personal_data_included": False}
        (stage/output_report.name).write_text(json.dumps(report, ensure_ascii=False, indent=2)+"\n", encoding="utf-8")
        published = []
        try:
            for destination in destinations:
                os.link(stage/destination.name, destination)
                published.append(destination)
        except BaseException:
            for destination in published:
                destination.unlink()
            raise
    print(json.dumps({"archive": str(archive), "sha256": checksum}, ensure_ascii=False))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["verify", "package"])
    parser.add_argument("--dictionary-save-report", type=pathlib.Path,
                        help="Reuse a passing save-guard report only if build and source hashes still match")
    args = parser.parse_args()
    if args.action != "verify" and args.dictionary_save_report:
        parser.error("--dictionary-save-report applies only to verify")
    verify(args.dictionary_save_report) if args.action == "verify" else package()
