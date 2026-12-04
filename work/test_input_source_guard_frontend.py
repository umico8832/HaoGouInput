import json
from pathlib import Path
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
            checks["exact_authorization_identity"] = saved["authorization"]["path"] == str(frontend.helper_app(session)) and "HT999" in saved["authorization"]["name"]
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
                (3, True, frontend.os.getpid(), "current"), (4, True, -1, "old")]:
            root = Path(temporary).resolve() / str(n)
            session = Mock(root=root, data_root=root, app=root / "fixture.app", foreground=True)
            sessions[root] = session
            frontend.helper_app(session).mkdir(parents=True)
            directory = frontend.data_directory(session)
            directory.mkdir()
            frontend.write_json(root / "session.json", {"owner_pid": owner})
            frontend.write_json(directory / "tools.json", {"source_hashes": runtime_sources, "tool_hashes": tool_version})
            frontend.write_json(directory / "preflight.json", {"accessibility_trusted": trusted})
        with patch("development_hygiene.session_roots", return_value=sessions.keys()), \
             patch.object(frontend.TestSession, "load", side_effect=sessions.__getitem__), \
             patch.object(frontend, "tool_hashes", return_value="current"):
            selected = frontend.reusable_session(runtime_sources)
            checks["prefer_trusted_current_inactive_session"] = selected is sessions[Path(temporary).resolve() / "1"]
            checks["never_reuse_stale_runtime"] = frontend.reusable_session({"changed": "source"}) is None
    if not all(checks.values()):
        raise RuntimeError("Frontend safety checks failed: " + json.dumps(checks))
    return {"passed": True, "checks": checks, "level": "L1", "scope": "synthetic safety paths; no windows, registration, input selection or keyboard events"}


if __name__ == "__main__":
    print(json.dumps(run(), ensure_ascii=False, indent=2))
