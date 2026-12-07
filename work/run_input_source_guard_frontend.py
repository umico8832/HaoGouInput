import argparse
import hashlib
from contextlib import ExitStack
import json
import os
from pathlib import Path
import plistlib
import shlex
import shutil
import subprocess
import time
import uuid

import build_input_source_guard as guard_build
import project
from app_update import inventory
from development_hygiene import cleanup_lock, owner_alive, session_roots
from test_session import TestSession, sign


DIRECTORY = project.ROOT / "build/input-source-guard"
MANUAL_RECORD = DIRECTORY / "manual-chinese-verification.json"


def source_hashes():
    return guard_build.source_hashes()


CLIENT_SOURCES = {"input_source_guard_frontend_probe.m", "developer_window.h"}
HELPER_SWIFT = ["input_source_guard_policy.swift", "input_source_guard_coordinator.swift",
                "input_source_guard_mac.swift", "input_source_guard_storage.swift",
                "input_source_guard_service.swift", "input_source_guard_frontend_main.swift"]


def tool_hashes():
    names = CLIENT_SOURCES | set(HELPER_SWIFT) | {
        "input_source_guard_platform.h", "input_source_guard_platform.m", "data_access_lock.h",
        "input_source_guard_frontend_resources.h", "run_input_source_guard_frontend.py", "build_input_source_guard.py",
    }
    return {name: hashlib.sha256((project.ROOT / name).read_bytes()).hexdigest() for name in names}


def data_directory(session):
    return session.data_root / "guard-frontend"


def helper_app(session):
    return session.app / "Contents/Helpers/HaoGouGuardFrontend.app"


def write_json(path, value):
    if path.resolve() != path or path.is_symlink():
        raise ValueError("Frontend evidence path must not redirect")
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n")


def prepare_tools(session, expected_hashes=None):
    if guard_build.signing_identity() != guard_build.SIGNING_IDENTITY:
        raise ValueError("HT 取证需要本机签名证书 " + guard_build.SIGNING_IDENTITY)
    expected_hashes = expected_hashes or source_hashes()
    tool_inputs = tool_hashes()
    directory = data_directory(session)
    directory.mkdir(mode=0o700)
    helper = helper_app(session)
    native = directory / "platform.o"
    subprocess.run(["xcrun", "clang", "-arch", "arm64", "-mmacosx-version-min=13.0", "-c",
                    str(project.ROOT / "input_source_guard_platform.m"), "-o", str(native)],
                   check=True, capture_output=True, text=True)
    executable = helper / "Contents/MacOS/HaoGouGuardFrontend"
    executable.parent.mkdir(parents=True)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-D", "HAOGOU_GUARD_FRONTEND", "-target", "arm64-apple-macos13.0",
                    "-import-objc-header", str(project.ROOT / "input_source_guard_frontend_resources.h"),
                    *[str(project.ROOT / name) for name in HELPER_SWIFT], str(native), "-o", str(executable)],
                   check=True, capture_output=True, text=True)
    for app, role, identifier, name in [
        (helper, "helper", guard_build.FRONTEND_BUNDLE_ID, guard_build.FRONTEND_NAME),
        (helper.parent / "GuardFixture.app", "fixture", session.prefix + ".guardfixture", "HT 输入测试 " + session.namespace),
        (helper.parent / "GuardOutside.app", "outside", session.prefix + ".guardoutside", "HT 排除应用测试 " + session.namespace),
    ]:
        binary = app / "Contents/MacOS" / ("HaoGouGuardFrontend" if role == "helper" else "GuardFrontendClient")
        binary.parent.mkdir(parents=True, exist_ok=True)
        if role != "helper":
            subprocess.run(["xcrun", "clang", "-arch", "arm64", "-fobjc-arc", "-framework", "AppKit",
                            "-framework", "Carbon", str(project.ROOT / "input_source_guard_frontend_probe.m"),
                            "-o", str(binary)], check=True, capture_output=True, text=True)
        info = dict(CFBundleIdentifier=identifier, CFBundleName=name, CFBundleDisplayName=name,
                    CFBundleExecutable=binary.name, CFBundlePackageType="APPL", CFBundleVersion="1",
                    LSUIElement=True, LSMinimumSystemVersion="13.0", HaoGouFrontendRole=role,
                    HaoGouFrontendDirectory=str(directory), HaoGouFrontendNamespace=session.namespace,
                    HaoGouGuardTargetSource=session.source_id)
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
        if role == "helper":
            subprocess.run(["codesign", "--force", "--sign", guard_build.SIGNING_IDENTITY,
                            "--timestamp=none", str(app)], check=True, capture_output=True)
        else:
            sign(app)
    sign(session.app)
    subprocess.run(["/usr/bin/trash", "-s", str(native)], check=True, capture_output=True)
    if source_hashes() != expected_hashes or tool_hashes() != tool_inputs:
        raise RuntimeError("Sources changed while preparing HT tools; prepare a fresh session before authorization")
    write_json(directory / "tools.json", {"source_hashes": expected_hashes, "tool_hashes": tool_inputs, "app_hashes": inventory(session.app)})


def read_manifest(session):
    path = data_directory(session) / "tools.json"
    if path.resolve() != path:
        raise ValueError("HT tools manifest must not redirect")
    value = json.loads(path.read_text())
    if not isinstance(value, dict):
        raise ValueError("Invalid HT tools manifest")
    return value


def validate_helper_identity(session):
    path = helper_app(session) / "Contents/Info.plist"
    if path.resolve() != path:
        raise ValueError("HT frontend helper path must not redirect")
    info = plistlib.loads(path.read_bytes())
    expected = guard_build.frontend_helper_identity(session.namespace, data_directory(session), session.source_id)
    if any(info.get(key) != value for key, value in expected.items()):
        raise ValueError("取证辅助程序身份或 HT 会话不匹配，请准备新会话")


def validate_tools(session):
    validate_helper_identity(session)
    manifest = read_manifest(session)
    if manifest["app_hashes"] != inventory(session.app):
        raise ValueError("HT tools changed; do not rebuild an authorized helper in place")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(session.app)],
                   check=True, capture_output=True)
    requirement = (f'=identifier "{guard_build.FRONTEND_BUNDLE_ID}" and '
                   f'certificate leaf[subject.CN] = "{guard_build.SIGNING_IDENTITY}"')
    subprocess.run(["codesign", "--verify", "--strict", "-R", requirement, str(helper_app(session))],
                   check=True, capture_output=True)
    return manifest


def reusable_session(expected_hashes):
    tools = tool_hashes()
    candidates = []
    for root in session_roots():
        try:
            session = TestSession.load(root)
            if not session.foreground or not helper_app(session).is_dir():
                continue
            if owner_alive(json.loads((root / "session.json").read_text())):
                continue
            manifest = read_manifest(session)
            if manifest.get("source_hashes") != expected_hashes or manifest.get("tool_hashes") != tools:
                continue
            validate_helper_identity(session)
            candidates.append(((root / "session.json").stat().st_mtime_ns, session))
        except (OSError, ValueError, KeyError, plistlib.InvalidFileException):
            continue
    if candidates:
        return max(candidates, key=lambda item: item[0])[1]
    return None


def refresh_clients(session):
    manifest = validate_tools(session)
    current = source_hashes()
    tools = tool_hashes()
    previous = manifest.get("tool_hashes", {})
    changed = {name for name in tools.keys() | previous.keys() if tools.get(name) != previous.get(name)}
    if current != manifest["source_hashes"] or not changed or not changed <= CLIENT_SOURCES:
        raise ValueError("Client refresh requires unchanged runtime and helper sources")
    helper = helper_app(session)
    helper_before = inventory(helper)
    import test_input_source
    registered = test_input_source.registration_path(session)
    if registered.exists():
        test_input_source.install_registration_copy(session)
        if test_input_source.current_source() == session.source_id:
            raise ValueError("Cannot refresh clients while their test input source is selected")
        for line in subprocess.check_output(["ps", "-axo", "comm="], text=True).splitlines():
            if line.strip().startswith(str(registered / "Contents/MacOS") + "/"):
                raise ValueError("Cannot refresh the registration copy while its input method is running")
    for name in ["GuardFixture.app", "GuardOutside.app"]:
        app = helper.parent / name
        binary = app / "Contents/MacOS/GuardFrontendClient"
        subprocess.run(["xcrun", "clang", "-arch", "arm64", "-fobjc-arc", "-framework", "AppKit",
                        "-framework", "Carbon", str(project.ROOT / "input_source_guard_frontend_probe.m"),
                        "-o", str(binary)], check=True, capture_output=True, text=True)
        sign(app)
    sign(session.app)
    if registered.exists():
        for name in ["GuardFixture.app", "GuardOutside.app"]:
            shutil.copytree(helper.parent / name, registered / "Contents/Helpers" / name, dirs_exist_ok=True)
        sign(registered)
        if inventory(registered) != inventory(session.app) or inventory(registered / "Contents/Helpers/HaoGouGuardFrontend.app") != helper_before:
            raise RuntimeError("Refreshed registration clients differ or changed the authorized helper")
        write_json(session.root / "registration-copy.json", {"path": str(registered), "hashes": inventory(registered)})
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(session.app)], check=True, capture_output=True)
    if inventory(helper) != helper_before or source_hashes() != current or tool_hashes() != tools:
        raise RuntimeError("Authorized helper or sources changed during client refresh")
    record = {"changed_sources": sorted(changed), "authorized_helper_unchanged": True,
              "authorized_helper_hashes": helper_before, "registration_clients_refreshed": registered.exists()}
    write_json(data_directory(session) / "tools.json",
               {"source_hashes": current, "tool_hashes": tools, "app_hashes": inventory(session.app), "client_refresh": record})
    return record


def launch(app):
    return subprocess.Popen(["/usr/bin/open", "-g", "-j", "-n", "-W", str(app)],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def read_response(path, run_id, process, timeout=12):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if path.is_file():
            value = json.loads(path.read_text())
            if value.get("run_id") == run_id:
                return value
        if process.poll() is not None:
            raise RuntimeError("Test application exited without current evidence: " + path.name)
        time.sleep(0.05)
    raise TimeoutError("Timed out waiting for " + path.name)


def stop_app(app):
    # open -W 的进程并非应用本身，只回收路径完全匹配的本次 HT 客户端。
    import signal
    for line in subprocess.check_output(["ps", "-axo", "pid=,comm="], text=True).splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2 and parts[1].startswith(str(app / "Contents/MacOS") + "/"):
            try:
                os.kill(int(parts[0]), signal.SIGTERM)
            except ProcessLookupError:
                pass


def evidence_passed(preflight, runtime, client, source, idle=None, diagnostic=False):
    return (not diagnostic and guard_build.automatic_commit_valid(client, source) and guard_build.idle_evidence_valid(idle) and
            guard_build.background_secure_restore_valid(client, source) and guard_build.abc_origin_sample_valid(client, source) and
            preflight.get("accessibility_trusted") is True and runtime.get("runtime_started") is True and
            runtime.get("accessibility_trusted") is True and client.get("passed") is True and
            client.get("status") == "completed" and client.get("application_switch_verified") is True and
            client.get("same_field_yielded") is True and client.get("excluded_abc_preserved") is True and
            client.get("return_same_field_yielded") is True and client.get("source_restored") is True and
            client.get("return_source_restored") is True and guard_build.roman_exit_valid(client, source))


def selection_verified(sample, events, start_key):
    start, end = sample[start_key], sample["after_restore"]
    return isinstance(events, list) and any(
        isinstance(event, dict) and event.get("event") == "tis_select" and type(event.get("osstatus")) is int and
        event["osstatus"] == 0 and event.get("focus_pid") == sample["fixture_pid"] and
        event.get("secure_test_owner_pid") == sample.get("holder_pid") and
        type(event.get("requested_at")) in (int, float) and start <= event["requested_at"] <= end
        for event in events)


def abc_origin_verified(sample, events):
    if not isinstance(events, list):
        return False
    def tokens(event_name, time_key, start_key, end_key, **required):
        return {event["focus_token"] for event in events if isinstance(event, dict) and
                event.get("event") == event_name and event.get("focus_pid") == sample["fixture_pid"] and
                type(event.get("focus_token")) is int and type(event.get(time_key)) in (int, float) and
                sample[start_key] <= event[time_key] <= sample[end_key] and
                all(type(event.get(k)) is type(v) and event[k] == v for k, v in required.items())}
    initial = tokens("tis_select", "requested_at", "before_initial_abc", "same_field_abc_at", osstatus=0)
    yielded = tokens("same_field_yield", "uptime", "same_field_abc_at", "yield_observed_until")
    returned = tokens("tis_select", "requested_at", "before_return", "after_restore",
                      osstatus=0, secure_test_owner_pid=sample["holder_pid"])
    return bool(initial & yielded & returned) and not tokens("tis_select", "requested_at", "same_field_abc_at", "yield_observed_until")


def run(session, pending_only=False, trace_input_method=False, manual=False):
    DIRECTORY.mkdir(parents=True, exist_ok=True)
    qualifying_run = not (manual or pending_only or trace_input_method)
    if qualifying_run:
        write_json(DIRECTORY / "frontend-verification.json", {"status": "pending_starting", "passed": None})
    if not session.foreground:
        raise ValueError("Frontend evidence requires a foreground HT session")
    session.validate()
    directory = data_directory(session)
    manifest = validate_tools(session)
    session.lease()
    run_id = str(uuid.uuid4())
    request = {"run_id": run_id, "mode": "preflight", "owner_pid": os.getpid(), "test_source": session.source_id, "manual": manual}
    write_json(directory / "request.json", request)
    helper = helper_app(session)
    result = {"status": "failed", "passed": False, "level": "L1", "session": str(session.root),
              "run_id": run_id, "test_source": session.source_id, "formal_profile_used": False,
              "diagnostic_mode": trace_input_method, "manual_mode": manual,
              "production_programs_modified": False, "window_opened": False, "key_events_posted": False,
              "input_source_selection_attempted": False, "restore_chinese_committed": False,
              "application_switch_verified": False, "source_hashes": manifest["source_hashes"],
              "macos_version": guard_build.validation_os(),
              "authorization": {"name": guard_build.FRONTEND_NAME, "path": str(helper),
                                "bundle_id": guard_build.FRONTEND_BUNDLE_ID,
                                "settings": "系统设置 → 隐私与安全性 → 辅助功能"},
              "resume_command": "make accept-input-guard DEV_RUN= SESSION=" + shlex.quote(str(session.root))}
    if "client_refresh" in manifest:
        result["client_refresh"] = manifest["client_refresh"]
    process = None
    registered = False
    original_source = None
    clients = [helper.parent / name for name in ["GuardFixture.app", "GuardOutside.app"]]
    client_process = None
    input_stack = ExitStack()
    try:
        process = launch(helper)
        preflight = read_response(directory / "preflight.json", run_id, process)
        process.wait(5)
        if process.returncode:
            raise RuntimeError("Accessibility preflight process failed")
        if preflight.get("helper_bundle") != str(helper):
            raise RuntimeError("Accessibility evidence came from a different helper")
        result["preflight"] = preflight
        if not pending_only and (source_hashes() != manifest["source_hashes"] or tool_hashes() != manifest.get("tool_hashes")):
            result.update(status="pending_stale_session", passed=None)
            return result
        if preflight.get("accessibility_trusted") is not True:
            result.update(status="pending_accessibility", passed=None)
            return result
        if pending_only:
            result.update(status="pending_frontend_authorization", passed=None)
            return result
        import test_input_source
        import deploy
        result["isolation"] = session.check_isolation()
        original_source = deploy.current_source()
        registered = True
        result["registration"] = test_input_source.register(session)
        result["enablement"] = test_input_source.enable(session) if result["registration"]["available"] else {"ready": False}
        if not result["enablement"]["ready"]:
            result.update(status="pending_system_enablement", passed=None)
            return result
        result["input_method_startup"] = input_stack.enter_context(test_input_source.running_input_method(session, trace=trace_input_method))
        request["mode"] = "runtime"
        write_json(directory / "request.json", request)
        result.update(level="L2", window_opened=None, input_source_selection_attempted=None)
        client_process = launch(clients[0])
        ready = read_response(directory / "client-ready.json", run_id, client_process, timeout=75 if manual else 12)
        result.update(window_opened=ready.get("window_opened"), input_source_selection_attempted=ready.get("input_source_selection_attempted"))
        process = launch(helper)
        runtime = read_response(directory / "runtime.json", run_id, process)
        result["runtime"] = runtime
        if runtime.get("helper_bundle") != str(helper):
            raise RuntimeError("Runtime evidence came from a different helper")
        if runtime.get("runtime_started") is not True:
            result.update(status=runtime.get("status", "failed_runtime"), passed=None)
            return result
        try:
            client = read_response(directory / "client.json", run_id, client_process, timeout=125 if manual else 115)
            client_process.wait(5)
        finally:
            if client_process.poll() is None:
                stop_app(clients[0])
                client_process.wait(5)
        result.update(client=client, level="L2", window_opened=client.get("window_opened", False),
                      key_events_posted=client.get("posted_key_pairs", 0) > 0,
                      input_source_selection_attempted=client.get("input_source_selection_attempted", False))
        if manual:
            # 人工输入只记录中文上屏，不测空闲开销；最新一次记录替换旧记录，仅作单独观察。
            record = {key: client.get(key) for key in ["status", "actual_text", "marked_text", "source_restored",
                                                         "source_restored_at", "context_source_after_restore"]}
            record.update(run_id=run_id, session=str(session.root), test_source=session.source_id,
                          source_hashes=manifest["source_hashes"], macos_version=result["macos_version"],
                          restore_chinese_committed=client.get("restore_chinese_committed") is True,
                          recorded_at=time.strftime("%Y-%m-%dT%H:%M:%S%z"))
            write_json(MANUAL_RECORD, record)
            result.update(status=client.get("status", "manual_failed"), passed=None,
                          restore_chinese_committed=record["restore_chinese_committed"],
                          helper_alive_through_test=process.poll() is None)
            return result
        idle = read_response(directory / "idle.json", run_id, process)
        result["idle"] = idle
        helper_live = process.poll() is None
        unchanged = (source_hashes() == manifest["source_hashes"] and tool_hashes() == manifest["tool_hashes"]
                     and inventory(session.app) == manifest["app_hashes"])
        passed = (evidence_passed(preflight, runtime, client, session.source_id, idle, diagnostic=trace_input_method)
                  and helper_live and unchanged and client_process.returncode == 0)
        status = "diagnostic_only" if trace_input_method else ("completed" if passed else "failed_frontend")
        result.update(passed=passed, status=status,
                      restore_chinese_committed=guard_build.automatic_commit_valid(client, session.source_id),
                      application_switch_verified=client.get("application_switch_verified") is True,
                      helper_alive_through_test=helper_live, sources_unchanged=unchanged)
        return result
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        result.update(status="failed", passed=False, error=str(error))
        return result
    finally:
        write_json(directory / "stop.json", {"run_id": run_id})
        if process is not None and process.poll() is None:
            try:
                process.wait(5)
            except subprocess.TimeoutExpired:
                stop_app(helper)
                process.wait(5)
        if registered:
            observed = directory / "client.json"
            if observed.is_file():
                client = json.loads(observed.read_text())
                if client.get("run_id") == run_id:
                    result.update(client=client, window_opened=client.get("window_opened"),
                                  key_events_posted=client.get("posted_key_pairs", 0) > 0,
                                  input_source_selection_attempted=client.get("input_source_selection_attempted"))
            for app in clients:
                stop_app(app)
            if client_process is not None:
                client_process.wait(5)
            if original_source:
                test_input_source.restore_source(session, original_source)
            input_stack.close()
            if result.get("passed") is True and result["input_method_startup"].get("alive_through_test") is not True:
                result.update(status="failed_input_method_exit", passed=False,
                              restore_chinese_committed=False, application_switch_verified=False)
            result["registration_cleanup"] = test_input_source.stop(session)
        trace_path = directory / "trace.json"
        try:
            trace = json.loads(trace_path.read_text())
            expected_mode = "runtime" if "runtime" in result else "preflight"
            if (trace.get("run_id") != run_id or trace.get("helper_bundle") != str(helper) or
                    trace.get("mode") != expected_mode):
                raise ValueError("Trace belongs to another helper, run or phase")
            result["guard_trace"] = {key: value for key, value in trace.items() if key != "events"}
            result["guard_trace"]["path"] = str(trace_path)
            if result.get("passed") is True:
                client = result["client"]
                events = trace.get("events")
                background = selection_verified(client["background_secure_input"], events, "before_abc")
                roman = selection_verified(client["roman_field_exit"], events, "before_exit")
                origin = abc_origin_verified(client["abc_origin_check"], events)
                result.update(abc_origin_verified=origin, background_secure_selection_verified=background, roman_exit_selection_verified=roman,
                              background_secure_chinese_evidence="独立实体键盘记录 secure-realkey-result.log（2026-12-06，正式环境，Chrome 后台占用时上屏“美国”）。本轮 HT 仅核对换回。")
                if not origin:
                    result.update(status="failed_abc_origin", passed=False)
                elif not background or not roman:
                    result.update(status="failed_secure_owner_selection" if not background else "failed_roman_exit_selection", passed=False)
        except (OSError, ValueError) as error:
            result["guard_trace_error"] = str(error)
            if result.get("passed") is True:
                result.update(status="failed_trace", passed=False)
        DIRECTORY.mkdir(parents=True, exist_ok=True)
        write_json(directory / "verification.json", result)
        if qualifying_run:
            write_json(DIRECTORY / "frontend-verification.json", result)


def main():
    parser = argparse.ArgumentParser(description="HT 输入源保持资格取证；先检查辅助程序权限，缺权限时无前台动作")
    parser.add_argument("--session", help="复用会话及已签名辅助程序")
    parser.add_argument("--pending-only", action="store_true", help="仅检查权限，即使已授权也不进入前台")
    parser.add_argument("--refresh-clients", action="store_true", help="只刷新测试客户端，保持授权辅助程序原样")
    parser.add_argument("--trace-input-method", action="store_true", help="仅诊断隔离引擎接收状态，不生成通过资格")
    parser.add_argument("--manual", action="store_true", help="由人用实体键盘切 ABC 并输入，只记录观察结果，不生成通过资格")
    args = parser.parse_args()
    if args.manual and (not args.session or args.pending_only or args.refresh_clients):
        parser.error("--manual requires --session and a full run")
    if args.refresh_clients and (not args.session or args.pending_only):
        parser.error("--refresh-clients requires --session and cannot run preflight")
    with ExitStack() as stack:
        try:
            stack.enter_context(cleanup_lock())
        except BlockingIOError:
            parser.exit(1, "另一取证会话或开发清理正在运行，请稍后重试。\n")
        return execute(args)


def execute(args):
    DIRECTORY.mkdir(parents=True, exist_ok=True)
    if args.session:
        session = TestSession.load(args.session)
        if owner_alive(json.loads((session.root / "session.json").read_text())):
            raise ValueError("该 HT 会话正在由其他进程使用")
    if not (args.manual or args.trace_input_method or args.pending_only or args.refresh_clients):
        write_json(DIRECTORY / "frontend-verification.json", {"status": "pending_starting", "passed": None})
    if not args.session:
        expected_hashes = source_hashes()
        session = reusable_session(expected_hashes)
        if session is None:
            session = TestSession(foreground=True).prepare()
            prepare_tools(session, expected_hashes)
    if args.refresh_clients:
        print(json.dumps(refresh_clients(session), ensure_ascii=False, indent=2))
        return 0
    result = run(session, pending_only=args.pending_only, trace_input_method=args.trace_input_method, manual=args.manual)
    print(json.dumps({key: value for key, value in result.items() if key != "source_hashes"}, ensure_ascii=False, indent=2))
    return 1 if result["passed"] is False else 0


if __name__ == "__main__":
    raise SystemExit(main())
