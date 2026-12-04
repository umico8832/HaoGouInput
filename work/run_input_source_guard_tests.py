import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess

import project


SOURCES = ["input_source_guard_policy.swift", "input_source_guard_coordinator.swift",
           "input_source_guard_mac.swift", "input_source_guard_main.swift", "input_source_guard_service.swift",
           "input_source_guard_storage.swift", "input_source_guard_test_context.swift", "input_source_guard_platform.h",
           "input_source_guard_platform.m", "input_source_guard_settings.swift"]
DIRECTORY = project.ROOT / "build/input-source-guard"


def build():
    DIRECTORY.mkdir(parents=True, exist_ok=True)
    app = DIRECTORY / "HaoGouInputGuardDevelopment.app"
    executable = app / "Contents/MacOS/HaoGouInputGuardDevelopment"
    executable.parent.mkdir(parents=True, exist_ok=True)
    platform = DIRECTORY / "platform.o"
    subprocess.run(["xcrun", "clang", "-arch", "arm64", "-mmacosx-version-min=13.0", "-c",
                    str(project.ROOT / "input_source_guard_platform.m"), "-o", str(platform)],
                   check=True, capture_output=True, text=True)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-target", "arm64-apple-macos13.0",
                    "-import-objc-header", str(project.ROOT / "input_source_guard_platform.h"),
                    *[str(project.ROOT / name) for name in SOURCES if name.endswith(".swift")],
                    str(platform),
                    "-o", str(executable)], check=True, capture_output=True, text=True)
    info = {"CFBundleIdentifier": "dev.haogou.inputguard.development", "CFBundleName": "HaoGouInputGuardDevelopment",
            "CFBundleExecutable": executable.name, "CFBundlePackageType": "APPL", "CFBundleVersion": "1",
            "LSBackgroundOnly": True, "LSMinimumSystemVersion": "13.0",
            "HaoGouDevelopmentWorkDirectory": str(project.ROOT), "HaoGouDevelopmentOnly": True}
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(app)],
                   check=True, capture_output=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True, capture_output=True)
    return executable


def verify_control_channel():
    import build_input_source_guard
    import os
    import signal
    from test_session import TestSession, sign

    session = TestSession().prepare()
    session.lease()
    fixture = session.data_root / "ControlFixture.app/Contents"
    fixture.mkdir(parents=True)
    (fixture / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": session.prefix + ".guardfixture",
        "CFBundleName": "ControlFixture", "CFBundlePackageType": "APPL",
    }))
    helper = session.app / "Contents/Helpers/HaoGouInputGuard.app"
    executable = helper / "Contents/MacOS/HaoGouInputGuard"
    client = session.root / "guard-control-tests.dylib"
    tests = project.ROOT / "input_source_guard_control_tests.swift"
    subprocess.run(["xcrun", "swiftc", "-emit-library", "-target", "arm64-apple-macos27.0",
                    str(project.ROOT / "settings_ui_guard_client.swift"), str(tests),
                    "-o", str(client)], check=True, capture_output=True, text=True)
    sign(client)
    probe = session.compile_probe("guard-control-probe.dylib", ["input_source_guard_control_probe.mm"],
                                  preferences=True, libraries=[client])
    results = {}
    try:
        for mode in ("normal", "pause"):
            if mode == "pause":
                subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-D", "HAOGOU_GUARD_CONTROL_FIXTURE",
                                "-target", "arm64-apple-macos13.0", "-import-objc-header",
                                str(project.ROOT / "input_source_guard_platform.h"),
                                *[str(project.ROOT / name) for name in build_input_source_guard.PRODUCTION_SWIFT],
                                str(tests), str(DIRECTORY / "platform.o"), "-o", str(executable)],
                               check=True, capture_output=True, text=True)
                sign(helper)
                sign(session.app)
            report = session.root / ("guard-control-" + mode + ".json")
            result, = session.launch([report], probe=probe, preferences=True, timeout=60,
                                     environment={"HAOGOU_TEST_QUIET_STARTUP": "1",
                                                  "HAOGOU_CONTROL_FIXTURE": str(int(mode == "pause"))})
            if not result.get("passed"):
                raise RuntimeError("Sandboxed guard control failed: " + json.dumps(result, ensure_ascii=False))
            config = json.loads((session.data_root / "input-source-guard/configuration.json").read_bytes())
            if config != {"schema": 2, "source": session.source_id, "enabled": False, "excluded": []}:
                raise RuntimeError("Guard did not persist the final isolated settings")
            results[mode] = result
    finally:
        for line in subprocess.check_output(["ps", "-axo", "pid=,comm="], text=True).splitlines():
            fields = line.strip().split(None, 1)
            if len(fields) == 2 and fields[1] == str(executable):
                try:
                    os.kill(int(fields[0]), signal.SIGTERM)
                except ProcessLookupError:
                    pass
    return {"passed": True, "session": session.namespace, **results}


def run(session=None, register_source=True):
    audit_names = SOURCES + ["input_source_guard_tests.swift", "input_source_guard_coordinator_tests.swift",
                       "input_source_guard_lifecycle_tests.py", "run_input_source_guard_tests.py",
                       "test_input_source_helpers.py", "test_input_source.py", "input_source_guard_settings_tests.swift", "input_source_guard_sandbox_tests.swift", "input_source_guard_launch.swift", "input_source_guard_launch_tests.swift"]
    audit_names += ["test_input_source_guard_validation.py","input_source_guard_client_tests.mm","input_source_guard_client.mm","input_source_guard_client.h","input_source_guard_request_tests.mm"]
    audit_names += ["run_input_source_guard_frontend.py", "input_source_guard_frontend_main.swift",
                    "input_source_guard_frontend_probe.m", "input_source_guard_frontend_resources.h",
                    "input_source_guard_input.h", "input_source_guard_input.mm", "test_input_source_guard_frontend.py", "developer_window.h"]
    audit_names += ["input_source_guard_control_tests.swift", "input_source_guard_control_probe.mm",
                    "settings_ui_guard_client.swift", "input_source_guard_app_requests.swift",
                    "input_source_guard_production_main.swift"]
    hashes = {name: hashlib.sha256((project.ROOT / name).read_bytes()).hexdigest() for name in audit_names}
    executable = build()
    symbols = subprocess.check_output(["nm", str(executable)], text=True)
    if "GuardFrontendTrace" in symbols:
        raise RuntimeError("Frontend tracing leaked into a normal guard build")
    results = {"normal_build_has_no_frontend_trace": True}
    for kind in ["policy", "coordinator", "coordinator-frontend"]:
        binary = DIRECTORY / (kind + "-tests")
        names = ["input_source_guard_policy.swift"]
        if kind.startswith("coordinator"): names.append("input_source_guard_coordinator.swift")
        names.append("input_source_guard_" + ("coordinator_tests.swift" if kind.startswith("coordinator") else "tests.swift"))
        flags = ["-D", "HAOGOU_GUARD_FRONTEND"] if kind == "coordinator-frontend" else []
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", *flags, *[str(project.ROOT / name) for name in names],
                        "-o", str(binary)], check=True, capture_output=True, text=True)
        report = json.loads(subprocess.check_output([str(binary)], text=True, timeout=12))
        if not report.get("passed"): raise RuntimeError(kind + " checks failed")
        results[kind] = report
    refused = subprocess.run([str(executable), "--run-test", str(project.APP)], capture_output=True, timeout=5)
    if refused.returncode != 78: raise RuntimeError("Development guard accepted a formal program as a test session")
    results["formal_program_rejected"] = True
    results["registration_cleanup_safety"] = __import__("test_input_source_helpers").run()
    results["validation_gate"] = __import__("test_input_source_guard_validation").run()
    results["frontend_safety"] = __import__("test_input_source_guard_frontend").run()
    launch_test=DIRECTORY/"launch-tests"
    subprocess.run(["xcrun","swiftc","-swift-version","5",*[str(project.ROOT/name) for name in ["input_source_guard_policy.swift","input_source_guard_launch.swift","input_source_guard_launch_tests.swift"]],"-o",str(launch_test)],check=True,capture_output=True,text=True)
    results["launch_command"]=json.loads(subprocess.check_output([str(launch_test)],text=True,timeout=5))
    import tempfile
    with tempfile.TemporaryDirectory(prefix="guard-settings-",dir=project.ROOT/"private") as temporary:
        ui=DIRECTORY/"settings-tests"
        subprocess.run(["xcrun","swiftc","-swift-version","5",*[str(project.ROOT/name) for name in [
            "input_source_guard_policy.swift","input_source_guard_coordinator.swift","input_source_guard_mac.swift",
            "input_source_guard_storage.swift","input_source_guard_service.swift","input_source_guard_settings.swift",
            "input_source_guard_settings_tests.swift"]],str(DIRECTORY/"platform.o"),"-import-objc-header",str(project.ROOT/"input_source_guard_platform.h"),"-o",str(ui)],check=True,capture_output=True,text=True)
        results["settings"]=json.loads(subprocess.check_output([str(ui),temporary],text=True,timeout=10))
        protection=DIRECTORY/"sandbox-tests"
        subprocess.run(["xcrun","swiftc","-swift-version","5",*[str(project.ROOT/name) for name in [
            "input_source_guard_policy.swift","input_source_guard_coordinator.swift","input_source_guard_mac.swift",
            "input_source_guard_storage.swift","input_source_guard_service.swift","input_source_guard_sandbox_tests.swift"]],
            str(DIRECTORY/"platform.o"),"-import-objc-header",str(project.ROOT/"input_source_guard_frontend_resources.h"),"-o",str(protection)],check=True,capture_output=True,text=True)
        results["production_protection"]=json.loads(subprocess.check_output([str(protection),str(Path(temporary)/"protected-data")],text=True,timeout=10))
        client=DIRECTORY/"client-tests"
        subprocess.run(["xcrun","clang++","-std=c++17","-fobjc-arc","-framework","Foundation","-framework","AppKit","-include",str(project.write_runtime_header()),
                        str(project.ROOT/"input_source_guard_input.mm"),str(project.ROOT/"input_source_guard_client_tests.mm"),"-o",str(client)],check=True,capture_output=True,text=True)
        results["startup_parser"]=json.loads(subprocess.check_output([str(client),str(Path(temporary)/"client-config")],text=True,timeout=5))
        host=Path(temporary)/"RequestFixture.app"
        preferences=host/"Contents/Preferences.app"
        request_executable=preferences/"Contents/MacOS/RequestTests"
        request_executable.parent.mkdir(parents=True)
        for bundle,identifier in [(host,"dev.haogou.guard-request-test.host"),(preferences,"dev.haogou.guard-request-test.preferences")]:
            (bundle/"Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier":identifier,"CFBundlePackageType":"APPL","CFBundleExecutable":"RequestTests","LSUIElement":True}))
        header=Path(temporary)/"request-runtime.h"
        header.write_text('\n'.join(['#define HAOGOU_INPUT_SOURCE @"dev.haogou.guard-request-test.fixture"',
            '#define HAOGOU_SETTINGS_IDENTIFIER @"dev.haogou.guard-request-test.preferences"',
            '#define HAOGOU_TEST_ROOT '+json.dumps(temporary)])+'\n')
        subprocess.run(["xcrun","clang++","-std=c++17","-fobjc-arc","-DHAOGOU_TEST_SANDBOX=1","-include",str(header),"-framework","Foundation","-framework","AppKit",
            str(project.ROOT/"input_source_guard_request_tests.mm"),"-o",str(request_executable)],check=True,capture_output=True,text=True)
        results["request_delivery"]=json.loads(subprocess.check_output([str(request_executable)],text=True,timeout=12))
    results["control_channel"] = verify_control_channel()
    if session:
        session.lease()
        try:
            if register_source:
                results["registration"] = __import__("test_input_source").register(session)
                if results["registration"]["available"]:
                    results["enablement"] = __import__("test_input_source").enable(session)
                results["platform_preflight"] = json.loads(subprocess.check_output(
                    [str(executable), "--preflight", str(session.root)], text=True, timeout=5))
            results["sandbox"] = json.loads(subprocess.check_output(
                [str(executable), "--sandbox-check", str(session.root)], text=True, timeout=5))
            if not results["sandbox"]["passed"]: raise RuntimeError("Guard test sandbox failed")
            results["lifecycle"] = __import__("input_source_guard_lifecycle_tests").run(session, executable)
        finally:
            if register_source: results["registration_cleanup"] = __import__("test_input_source").stop(session)
    results.update(status="development_backend_verified_frontend_pending", enabled_in_product=False,
                   production_programs_modified=False, keyboard_events_posted=False,
                   sources=hashes)
    if hashes != {name: hashlib.sha256((project.ROOT / name).read_bytes()).hexdigest() for name in audit_names}:
        raise RuntimeError("Guard sources changed during verification")
    path = DIRECTORY / "verification.json"
    path.write_text(json.dumps(results, ensure_ascii=False, indent=2) + "\n")
    return results


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="独立输入源恢复开发验证，不安装或启用正式功能")
    parser.add_argument("--session", help="准备好的前台 HT 测试会话；只检查登记，不发送按键")
    parser.add_argument("--new-session", action="store_true", help="创建独立前台测试副本，仅执行后台预检查")
    args = parser.parse_args()
    try:
        from test_session import TestSession
        if args.session and args.new_session: parser.error("Choose an existing or a new session")
        session = TestSession(foreground=True).prepare() if args.new_session else (TestSession.load(args.session) if args.session else None)
        result = run(session)
        if session: result["session"] = str(session.root)
        print(json.dumps(result, ensure_ascii=False, indent=2))
    except subprocess.CalledProcessError as error:
        print(error.stderr.decode() if isinstance(error.stderr, bytes) else error.stderr)
        raise
