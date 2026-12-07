import json
import os
from pathlib import Path
import plistlib
import sys
import tempfile
import subprocess
import shutil
from unittest.mock import Mock, patch

import build_input_source_guard
import project
import run_input_source_guard_frontend as frontend
import test_input_source
from app_update import inventory


def run():
    checks = {}
    temporary = tempfile.mkdtemp(prefix="guard-frontend-tests-", dir=project.ROOT / "build")
    try:
        root = Path(temporary).resolve()
        session = Mock(namespace="HT999", prefix="dev.ht999t", source_id="dev.ht999t.inputmethod.test.pinyin",
                       foreground=True, root=root / "session", app=root / "session/HaoGouInput.app", data_root=root)
        directory = frontend.data_directory(session)
        directory.mkdir()
        process = Mock(returncode=0)
        process.poll.return_value = 0
        preflight = {"accessibility_trusted": False, "ax_status": -25211,
                     "helper_bundle": str(frontend.helper_app(session)), "window_opened": False,
                     "input_source_selection_attempted": False, "key_events_posted": False}
        proof = root / "build/input-source-guard/frontend-verification.json"
        proof.parent.mkdir(parents=True)
        proof.write_text(json.dumps({"passed": True}))
        trace = {"run_id": "fixture-run", "mode": "preflight", "helper_bundle": str(frontend.helper_app(session)),
                 "events": [{"event": "focus_read", "reason": "timeout"}], "event_count": 1,
                 "focus_result_counts": {"timeout": 1}, "selection_status_counts": {"0": 1}}
        frontend.write_json(directory / "trace.json", trace)
        with patch.object(frontend.uuid, "uuid4", return_value="fixture-run"), \
             patch.object(frontend, "DIRECTORY", proof.parent), \
             patch.object(frontend, "validate_tools", return_value={"source_hashes": {"fixture": "known"}, "tool_hashes": {"tool": "known"}}), \
             patch.object(frontend, "source_hashes", return_value={"fixture": "known"}), \
             patch.object(frontend, "tool_hashes", return_value={"tool": "known"}), \
             patch.object(frontend, "prepare_tools") as prepare, \
             patch.object(frontend, "launch", return_value=process) as launch, \
             patch.object(frontend, "read_response", return_value=preflight), \
             patch("test_input_source.register") as register, patch("test_input_source.enable") as enable, \
             patch("test_input_source.restore_source") as restore, patch("test_input_source.stop") as stop:
            value = frontend.run(session)
            saved = json.loads(proof.read_text())
            checks["trace_summary_collected_without_event_payload"] = saved["guard_trace"]["focus_result_counts"] == {"timeout": 1} and "events" not in saved["guard_trace"] and saved["guard_trace"]["selection_status_counts"] == {"0": 1}
            trace["run_id"] = "old-run"
            frontend.write_json(directory / "trace.json", trace)
            checks["missing_permission_is_pending_not_pass"] = value["status"] == "pending_accessibility" and saved["passed"] is None
            checks["no_foreground_actions"] = all(saved[key] is False for key in ["window_opened", "key_events_posted", "input_source_selection_attempted"])
            checks["no_registration_or_source_operations"] = not any(mock.called for mock in [register, enable, restore, stop, session.check_isolation])
            checks["only_permission_helper_launched"] = launch.call_count == 1 and launch.call_args.args == (frontend.helper_app(session),)
            checks["no_helper_rebuild_on_resume"] = not prepare.called
            authorization = saved["authorization"]
            checks["exact_authorization_identity"] = (
                authorization["path"] == str(frontend.helper_app(session))
                and authorization["name"] == build_input_source_guard.FRONTEND_NAME
                and session.namespace not in authorization["name"]
                and authorization["bundle_id"] == build_input_source_guard.FRONTEND_BUNDLE_ID
            )
            checks["resume_reuses_session"] = "SESSION=" + str(session.root) in saved["resume_command"] and "--new-session" not in saved["resume_command"]
            checks["pending_replaces_previous_proof"] = not saved["restore_chinese_committed"] and not saved["application_switch_verified"]
            preflight["accessibility_trusted"] = True
            value = frontend.run(session, pending_only=True)
            checks["preflight_does_not_replace_qualification"] = json.loads(proof.read_text()) == saved
            checks["stale_trace_not_mixed_into_current_run"] = "guard_trace" not in value and "guard_trace_error" in value
            checks["pending_only_never_opens_frontend_even_when_trusted"] = value["status"] == "pending_frontend_authorization" and launch.call_count == 2 and not register.called
        with patch.object(build_input_source_guard.project, "ROOT", root):
            checks["pending_is_rejected_by_build_gate"] = not build_input_source_guard.frontend_validated()
        with patch.object(frontend, "DIRECTORY", proof.parent), \
             patch.object(frontend, "validate_tools", side_effect=ValueError("changed helper")):
            proof.write_text('{"passed":true}')
            try:
                frontend.run(session)
            except ValueError:
                pass
            checks["changed_helper_invalidates_stale_proof"] = json.loads(proof.read_text())["passed"] is None
    finally:
        subprocess.run(["/usr/bin/trash", "-s", temporary], check=True, capture_output=True)
    idle = {"passed": True, "source_stayed_target": True, "resources_measured": True,
            "duration_seconds": 60, "focus_queries": 0, "application_subscriptions": 0,
            "cpu_seconds": 0.02, "phys_footprint_start": 1000, "phys_footprint_end": 1100}
    source_id = "dev.ht999t.inputmethod.test.pinyin"
    client = dict(passed=True, status="completed", application_switch_verified=True,
                  same_field_yielded=True, excluded_abc_preserved=True, return_same_field_yielded=True,
                  source_restored=True, return_source_restored=True, posted_key_pairs=7,
                  roman_field_forced_abc=True, roman_field_exit_restored=True,
                  active_context_source=source_id, actual_text="美国", marked_text=False, restore_chinese_committed=True)
    preflight = {"accessibility_trusted": True}
    runtime = {"runtime_started": True, "accessibility_trusted": True}
    roman = dict(active_context_source=source_id, client_source=source_id, source_before_exit="com.apple.keylayout.ABC",
                 fixture_pid=45, before_exit=20, after_restore=21)
    client["roman_field_exit"] = roman
    origin = dict(active_context_source=source_id, client_source=source_id, holder_pid=44, fixture_pid=45,
                  before_initial_abc=1, same_field_abc_at=3, yield_observed_until=4.3,
                  outside_abc_at=5, before_return=6.5, after_restore=7)
    client["abc_origin_check"] = origin
    initial = dict(event="tis_select", osstatus=0, focus_pid=45, focus_token=1, requested_at=1.3)
    yielded = dict(event="same_field_yield", focus_pid=45, focus_token=1, uptime=3.1)
    returned = dict(initial, secure_test_owner_pid=44, requested_at=6.8)
    checks["matches_origin_yield_and_return_to_initial_selection"] = frontend.abc_origin_verified(origin, [initial, yielded, returned])
    for name, events in [
            ("no_yield", [initial, returned]), ("wrong_origin", [initial, dict(yielded, focus_token=2), returned]),
            ("system_only", [initial, yielded]), ("another_field", [initial, yielded, dict(returned, focus_token=2)]),
            ("outside_interval", [initial, yielded, dict(returned, requested_at=6)]),
            ("attempt_during_yield", [initial, yielded, dict(initial, requested_at=4), returned])]:
        checks["reject_origin_trace_" + name] = not frontend.abc_origin_verified(origin, events)
    for key, bad in [("after_restore", 16), ("outside_abc_at", 2), ("yield_observed_until", 3.5),
                     ("active_context_source", "abc"), ("holder_pid", 45)]:
        incomplete = dict(client, abc_origin_check=dict(origin, **{key: bad}))
        checks["reject_origin_sample_" + key] = not frontend.evidence_passed(preflight, runtime, incomplete, source_id, idle)
    secure = dict(active_context_source=source_id, client_source=source_id, holder_pid=44, fixture_pid=45, released=True, before_abc=18.5, after_restore=19)
    client["background_secure_input"] = secure
    select = dict(event="tis_select", osstatus=0, secure_test_owner_pid=44, focus_pid=45, requested_at=18.7)
    checks["background_holder_selected_in_same_field_interval"] = frontend.selection_verified(secure, [select], "before_abc")
    for key, bad in [("secure_test_owner_pid", 45), ("focus_pid", 44), ("requested_at", 18), ("osstatus", -1)]:
        checks["reject_background_selection_" + key] = not frontend.selection_verified(secure, [dict(select, **{key: bad})], "before_abc")
    for key, bad in [("client_source", "abc"), ("released", False), ("holder_pid", 45), ("active_context_source", "abc")]:
        incomplete = dict(client, background_secure_input=dict(secure, **{key: bad}))
        checks["reject_background_restore_" + key] = not frontend.evidence_passed(preflight, runtime, incomplete, source_id, idle)
    roman_select = dict(event="tis_select", osstatus=0, focus_pid=45, requested_at=20.2)
    checks["roman_exit_selection_required_in_its_own_interval"] = (
        frontend.selection_verified(roman, [roman_select], "before_exit") and
        not frontend.selection_verified(roman, [dict(roman_select, requested_at=19.9)], "before_exit"))
    for key, bad in [("source_before_exit", source_id), ("client_source", "abc"), ("active_context_source", "abc")]:
        incomplete = dict(client, roman_field_exit=dict(roman, **{key: bad}))
        checks["reject_roman_exit_" + key] = not frontend.evidence_passed(preflight, runtime, incomplete, source_id, idle)
    checks["complete_automatic_contract_accepted"] = frontend.evidence_passed(preflight, runtime, client, source_id, idle)
    checks["diagnostic_cannot_qualify"] = not frontend.evidence_passed(preflight, runtime, client, source_id, idle, diagnostic=True)
    for key in ["same_field_yielded", "excluded_abc_preserved", "return_same_field_yielded", "source_restored",
                "return_source_restored", "application_switch_verified", "roman_field_forced_abc", "roman_field_exit_restored",
                "restore_chinese_committed"]:
        checks[key + "_required"] = not frontend.evidence_passed(preflight, runtime, dict(client, **{key:False}), source_id, idle)
    for key, bad in [("actual_text", "meiguo "), ("actual_text", ""), ("marked_text", True), ("actual_text", "美国 "),
                     ("active_context_source", "com.apple.keylayout.ABC"), ("posted_key_pairs", 0), ("status", "interrupted_typing")]:
        checks["reject_" + key + "_" + str(bad)] = not frontend.evidence_passed(preflight, runtime, dict(client, **{key:bad}), source_id, idle)
    for bad_idle in [None, dict(idle, focus_queries=1), dict(idle, application_subscriptions=1)]:
        checks["reject_idle_" + str(bad_idle)] = not frontend.evidence_passed(preflight, runtime, client, source_id, bad_idle)
    session = Mock(app=Path("/synthetic/HaoGouInput.app"), data_root=Path("/synthetic/data"))
    runtime_sources = {"input_source_guard_mac.swift": "frozen"}
    initial = {"input_source_guard_frontend_probe.m": "old", **runtime_sources}
    updated = dict(initial, **{"input_source_guard_frontend_probe.m": "new"})
    manifest = {"source_hashes": runtime_sources, "tool_hashes": initial}
    with patch.object(frontend, "validate_tools", return_value=manifest), \
         patch.object(frontend, "source_hashes", return_value=runtime_sources), \
         patch.object(frontend, "tool_hashes", return_value=updated), \
         patch("test_input_source.registration_path", return_value=Path("/synthetic/absent-registration.app")), \
         patch.object(frontend, "inventory", return_value={"synthetic": "unchanged"}), \
         patch.object(frontend.subprocess, "run"), patch.object(frontend, "sign") as sign, \
         patch.object(frontend, "write_json"):
        refreshed = frontend.refresh_clients(session)
        checks["client_refresh_never_signs_authorized_helper"] = refreshed["authorized_helper_unchanged"] and [call.args[0] for call in sign.call_args_list] == [frontend.helper_app(session).parent / "GuardFixture.app", frontend.helper_app(session).parent / "GuardOutside.app", session.app]
    with patch.object(frontend, "validate_tools", return_value=manifest), \
         patch.object(frontend, "source_hashes", return_value={"input_source_guard_mac.swift": "changed"}), \
         patch.object(frontend.subprocess, "run") as command:
        checks["helper_source_change_rejects_client_refresh"] = False
        try:
            frontend.refresh_clients(session)
        except ValueError:
            checks["helper_source_change_rejects_client_refresh"] = not command.called
    with tempfile.TemporaryDirectory(prefix="guard-client-refresh-", dir=project.ROOT / "build") as temporary:
        root = Path(temporary)
        session = Mock(root=root, app=root / "HaoGouInput.app", data_root=root,
                       source_id="dev.ht999t.inputmethod.test.pinyin")
        helper = frontend.helper_app(session)
        helper.mkdir(parents=True)
        (helper / "authorized-helper").write_text("synthetic authorized program and signature")
        for name in ["GuardFixture.app", "GuardOutside.app"]:
            binary = helper.parent / name / "Contents/MacOS/GuardFrontendClient"
            binary.parent.mkdir(parents=True)
            binary.write_text("old synthetic client")
        registered = root / "registered.app"
        shutil.copytree(session.app, registered)
        before = inventory(helper)
        def compile_fixture(command, **kwargs):
            if "-o" in command:
                Path(command[command.index("-o") + 1]).write_text("new synthetic client")
        with patch.object(frontend, "validate_tools", return_value=manifest), \
             patch.object(frontend, "source_hashes", return_value=runtime_sources), \
             patch.object(frontend, "tool_hashes", return_value=updated), \
             patch.object(test_input_source, "registration_path", return_value=registered), \
             patch.object(test_input_source, "install_registration_copy", return_value=registered), \
             patch.object(test_input_source, "current_source", return_value="com.apple.keylayout.ABC") as current, \
             patch.object(frontend.subprocess, "check_output", return_value="") as processes, \
             patch.object(frontend.subprocess, "run", side_effect=compile_fixture) as command, \
             patch.object(frontend, "sign") as sign, patch.object(frontend, "write_json") as write:
            refreshed = frontend.refresh_clients(session)
            checks["registered_clients_match_refreshed_original"] = inventory(registered) == inventory(session.app) and refreshed["registration_clients_refreshed"]
            checks["registered_authorized_helper_preserved"] = inventory(registered / "Contents/Helpers/HaoGouGuardFrontend.app") == before and all(call.args[0].name != "HaoGouGuardFrontend.app" for call in sign.call_args_list)
            checks["registration_marker_tracks_verified_copy"] = write.call_args_list[0].args == (root / "registration-copy.json", {"path": str(registered), "hashes": inventory(registered)})
            current.return_value = session.source_id
            command.reset_mock()
            try:
                frontend.refresh_clients(session)
            except ValueError:
                checks["selected_registration_copy_cannot_be_refreshed"] = not command.called
            current.return_value = "com.apple.keylayout.ABC"
            processes.return_value = str(registered / "Contents/MacOS/HaoGouInput") + "\n"
            try:
                frontend.refresh_clients(session)
            except ValueError:
                checks["running_registration_copy_cannot_be_refreshed"] = not command.called
    with tempfile.TemporaryDirectory() as temporary:
        sessions = {}
        for n, trusted, owner, tool_version in [
                (1, True, -1, "current"), (2, False, -1, "current"),
                (3, True, os.getpid(), "current"), (4, True, -1, "old"),
                (5, True, -1, "current"), (6, True, -1, "current")]:
            namespace = f"HT{n:03}"
            root = Path(temporary).resolve() / namespace
            session = Mock(root=root, data_root=root, app=root / "fixture.app", foreground=True,
                           namespace=namespace, source_id=f"dev.{namespace.lower()}t.inputmethod.test.pinyin")
            sessions[root] = session
            contents = frontend.helper_app(session) / "Contents"
            contents.mkdir(parents=True)
            directory = frontend.data_directory(session)
            directory.mkdir()
            info = build_input_source_guard.frontend_helper_identity(namespace, directory, session.source_id)
            if n == 5:
                info["CFBundleIdentifier"] = "dev.ht005t.guardfrontend"
            if n == 6:
                info["HaoGouFrontendNamespace"] = "HT002"
            (contents / "Info.plist").write_bytes(plistlib.dumps(info))
            frontend.write_json(root / "session.json", {"owner_pid": owner})
            os.utime(root / "session.json", (n, n))
            frontend.write_json(directory / "tools.json", {"source_hashes": runtime_sources, "tool_hashes": tool_version})
            frontend.write_json(directory / "preflight.json", {"accessibility_trusted": trusted})
        with patch.object(frontend, "session_roots", return_value=sessions.keys()), \
             patch.object(frontend.TestSession, "load", side_effect=sessions.__getitem__), \
             patch.object(frontend, "tool_hashes", return_value="current"):
            selected = frontend.reusable_session(runtime_sources)
            checks["reuse_latest_matching_idle_session"] = selected is sessions[Path(temporary).resolve() / "HT002"]
            checks["never_reuse_stale_runtime"] = frontend.reusable_session({"changed": "source"}) is None
        helper_info = frontend.helper_app(selected) / "Contents/Info.plist"
        info = plistlib.loads(helper_info.read_bytes())
        for key in ["CFBundleIdentifier", "HaoGouFrontendNamespace", "HaoGouFrontendDirectory", "HaoGouGuardTargetSource"]:
            helper_info.write_bytes(plistlib.dumps(dict(info, **{key: "other"})))
            try:
                frontend.validate_tools(selected)
            except ValueError:
                checks["resume_rejects_mismatched_" + key] = True
            else:
                raise AssertionError("Accepted wrong frontend metadata: " + key)
        with patch.object(frontend.guard_build, "signing_identity", return_value="-"):
            try:
                frontend.prepare_tools(selected)
            except ValueError:
                checks["no_adhoc_frontend_helper"] = True
            else:
                raise AssertionError("Accepted ad-hoc signing for HT evidence")
        with patch.object(project, "ROOT", Path(temporary)), patch.object(sys, "argv", ["frontend"]), \
             patch.object(frontend, "execute", return_value=0) as execute:
            with frontend.cleanup_lock():
                try:
                    frontend.main()
                except SystemExit as error:
                    checks["busy_before_session_or_evidence_changes"] = error.code != 0 and not execute.called
                else:
                    raise AssertionError("Concurrent frontend run acquired the lock")
            checks["next_run_acquires_released_lock"] = frontend.main() == 0 and execute.call_count == 1
    if not all(checks.values()):
        raise RuntimeError("Frontend safety checks failed: " + json.dumps(checks))
    return {"passed": True, "checks": checks, "level": "L1", "scope": "synthetic safety paths; no windows, registration, input selection or keyboard events"}


if __name__ == "__main__":
    print(json.dumps(run(), ensure_ascii=False, indent=2))
