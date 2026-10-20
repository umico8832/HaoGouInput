import argparse
import ast
import hashlib
import json
import pathlib
import subprocess
import tempfile

import project

ROOT = project.ROOT


def digest(path):
    result = hashlib.sha256()
    with path.open("rb") as handle:
        for data in iter(lambda: handle.read(4 * 1024 * 1024), b""):
            result.update(data)
    return result.hexdigest()


def build_hashes():
    return {str(p.relative_to(project.APP)): digest(p)
            for p in sorted(project.APP.rglob("*")) if p.is_file() and not p.is_symlink()}


def verify():
    import core_integrity
    import run_contacts_tests
    import run_layout_tests
    import run_network_tests
    import run_core_adapter_tests
    import run_settings_tests
    import development_hygiene
    import test_process_lifecycle
    import run_statistics_popover_tests
    import run_settings_window_tests
    import run_custom_phrases_tests
    import run_statistics_tests
    import run_device_grade_tests
    import run_native_network_tests
    import network_audit
    sources=project.source_hashes()
    manifest=json.loads((ROOT/"build/patch-manifest.json").read_text())
    if manifest.get("build_sources")!=sources:
        raise RuntimeError("Production sources changed after the build; run make build before verification")
    for path in ROOT.glob("*.py"):
        ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(project.APP)], check=True)
    test = run_contacts_tests.TEST
    run_contacts_tests.prepare()
    executable = test / "local-regressions"
    subprocess.run(["xcrun", "clang++", "-arch", "arm64", "-mmacosx-version-min="+project.CONFIG["minimum_macos"], "-std=c++17", "-fobjc-arc", "-framework", "Foundation", "-framework", "AppKit", str(ROOT/"local_regressions.mm"), str(ROOT/"statistics_storage.mm"), str(ROOT/"ui_helpers.mm"), "-o", str(executable)], check=True)
    subprocess.run([str(executable), str(test/"regressions")], check=True)
    results = {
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
        "test_process_lifecycle":test_process_lifecycle.run(),
        "statistics_popover":run_statistics_popover_tests.run(),
        "settings_window":run_settings_window_tests.run(),
        "custom_phrases":run_custom_phrases_tests.run(),
        "statistics_persistence":run_statistics_tests.run(),
        "device_grade":run_device_grade_tests.run(),
    }
    if project.source_hashes()!=sources:raise RuntimeError("Production sources changed during verification")
    results["build_sources"]=sources
    results["project"] = project.CONFIG
    results["test_directory"] = str(test)
    results["build_hashes"] = build_hashes()
    results["keyboard_frontend"] = "pending: isolated input-source availability and real keyboard acceptance; never substitute the formal input source"
    results["status"] = "backend_verified"
    path = ROOT/"build/verification.json"
    path.write_text(json.dumps(results, ensure_ascii=False, indent=2)+"\n", encoding="utf-8")
    hygiene=development_hygiene.clean(keep=2,older_than_hours=0)
    results["development_hygiene"]=hygiene
    path.write_text(json.dumps(results, ensure_ascii=False, indent=2)+"\n", encoding="utf-8")
    print(json.dumps({"backend_verified": True, "report": str(path)}, ensure_ascii=False))


def package():
    report_path = ROOT/"build/verification.json"
    report = json.loads(report_path.read_text())
    if report["build_hashes"] != build_hashes():
        raise SystemExit("Build changed after verification; rerun checks")
    outputs = ROOT.parent/"outputs"
    archive = outputs/("HaoGouInput-"+project.CONFIG["version"]+"-arm64.zip")
    if archive.exists():
        raise SystemExit("Release archive exists; preserve it before replacing")
    subprocess.run(["ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", str(project.APP), str(archive)], check=True)
    with tempfile.TemporaryDirectory(prefix="haogou-archive-", dir=ROOT/"private") as temporary:
        subprocess.run(["ditto", "-x", "-k", str(archive), temporary], check=True)
        extracted = pathlib.Path(temporary)/project.APP.name
        subprocess.run(["codesign", "--verify", "--deep", "--strict", str(extracted)], check=True)
        extracted_hashes = {str(p.relative_to(extracted)): digest(p) for p in sorted(extracted.rglob("*")) if p.is_file() and not p.is_symlink()}
        if extracted_hashes != report["build_hashes"]:
            raise SystemExit("Extracted archive differs from verified build")
    checksum = digest(archive)
    (outputs/("SHA256-HaoGouInput-"+project.CONFIG["version"]+".txt")).write_text(checksum+"  "+archive.name+"\n")
    report["archive"] = {"name": archive.name, "sha256": checksum, "extraction_verified": True, "personal_data_included": False}
    (outputs/("HaoGouInput-"+project.CONFIG["version"]+"-验证.json")).write_text(json.dumps(report, ensure_ascii=False, indent=2)+"\n", encoding="utf-8")
    print(json.dumps({"archive": str(archive), "sha256": checksum}, ensure_ascii=False))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["verify", "package"])
    args = parser.parse_args()
    verify() if args.action == "verify" else package()
