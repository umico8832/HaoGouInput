import json
from contextlib import nullcontext
from pathlib import Path
import subprocess
import tempfile
import uuid
from types import SimpleNamespace
from unittest.mock import Mock, patch

import project
import accept_keyboard
import test_input_source
from app_update import inventory


def keyboard_tooling_checks():
    checks = {}
    with tempfile.TemporaryDirectory(prefix="keyboard-tool-tests-", dir=project.ROOT / "build") as temporary:
        root = Path(temporary)
        profile = root / "profile"
        profile.mkdir()
        session = SimpleNamespace(root=root, profile=profile, app=root / "HaoGouInput.app", foreground=True,
                                  bundle_id="dev.ht999t.inputmethod.test", source_id="dev.ht999t.inputmethod.test.pinyin",
                                  check_isolation=Mock(return_value={"passed": True}))
        with patch("sys.argv", ["accept_keyboard.py", "--session", str(root)]), \
             patch.object(accept_keyboard.TestSession, "load", return_value=session), \
             patch.object(accept_keyboard.deploy, "current_source", return_value="com.apple.keylayout.ABC"), \
             patch.object(accept_keyboard.test_input_source, "register", return_value={"available": False}) as register, \
             patch.object(accept_keyboard.test_input_source, "enable", return_value={"ready": False}) as enable, \
             patch.object(accept_keyboard.test_input_source, "restore_source") as restore, \
             patch.object(accept_keyboard.test_input_source, "stop", return_value={"removed": True}) as stop, \
             patch.object(accept_keyboard.test_input_source, "running_input_method") as start, \
             patch.object(accept_keyboard.subprocess, "run") as command:
            accept_keyboard.main()
            result = json.loads((root / "keyboard.json").read_text())
            checks["missing_source_stays_pending_without_launch_or_keys"] = result["passed"] is None and result["status"] == "pending_system_registration" and not any(mock.called for mock in [enable, start, command])
            checks["pending_registration_is_cleaned_up"] = restore.called and stop.called
            register.return_value = {"available": True}
            accept_keyboard.main()
            result = json.loads((root / "keyboard.json").read_text())
            checks["unready_mode_never_opens_window_or_sends_keys"] = result["status"] == "pending_system_enablement" and not result["window_opened"] and not result["key_events_posted"] and not start.called and not command.called
            enable.return_value = {"ready": True}
            command.side_effect = subprocess.CalledProcessError(1, ["synthetic compiler"])
            restore.reset_mock()
            stop.reset_mock()
            try:
                accept_keyboard.main()
            except SystemExit as error:
                checks["compiler_failure_is_reported_and_cleaned_up"] = error.code == 1 and restore.called and stop.called and not start.called
            result = json.loads((root / "keyboard.json").read_text())
            checks["compiler_failure_cannot_reuse_previous_pass"] = result["passed"] is False and result["status"] == "failed" and result["level"] == "L1"
            def unavailable_client(arguments, **kwargs):
                if arguments[0] != "xcrun":
                    (root / "keyboard.json").write_text(json.dumps({"status": "isolated input source unavailable", "passed": False, "window_opened": False}))
            command.side_effect = unavailable_client
            start.return_value = nullcontext({"alive_through_test": True})
            accept_keyboard.main()
            result = json.loads((root / "keyboard.json").read_text())
            checks["client_discovery_failure_remains_pending_without_l2_pass"] = result["status"] == "pending_system_enablement" and result["passed"] is None and result["level"] == "L1" and not result["window_opened"] and not result["key_events_posted"]
            def crashed_client(arguments, **kwargs):
                if arguments[0] != "xcrun":
                    raise subprocess.CalledProcessError(-5, arguments)
            command.side_effect = crashed_client
            start.return_value = nullcontext({"alive_through_test": True})
            try:
                accept_keyboard.main()
            except SystemExit:
                pass
            result = json.loads((root / "keyboard.json").read_text())
            checks["client_crash_preserves_unknown_window_and_event_state"] = result["passed"] is False and result["probe_started"] and result["window_opened"] is None and result["key_events_posted"] is None
    return checks


def run():
    checks = keyboard_tooling_checks()
    session = SimpleNamespace(foreground=True, bundle_id="dev.ht999t.inputmethod.test",
                              source_id="dev.ht999t.inputmethod.test.pinyin", validate=lambda: None)
    missing = {"ready": False, "properties_before": [], "properties_after": []}
    ready = {"ready": True, "mode_enabled": True, "select_capable": True, "parent_enabled": False}
    with patch.object(test_input_source.subprocess, "check_output", side_effect=list(map(json.dumps, [ready, missing, ready, ready]))) as query, \
         patch.object(test_input_source, "install_registration_copy", return_value=Path("/synthetic/owned-registration.app")) as install, \
         patch.object(test_input_source.time, "monotonic", side_effect=[0, 1]), \
         patch.object(test_input_source.time, "sleep"):
        result = test_input_source.enable(session)
        checks["transient_ready_mode_reconfirmed_after_registration"] = result["ready"] and result["discovery_attempts"] == [ready, missing, ready, ready]
        checks["missing_sources_register_in_the_consuming_process"] = (
            [call.args[0][-2] for call in query.call_args_list] == ["observe", "observe", "register", "observe"]
            and query.call_args_list[2].args[0][-1] == "/synthetic/owned-registration.app" and install.call_args.args == (session,))
    with patch.object(test_input_source.subprocess, "check_output", return_value=json.dumps(missing)) as query, \
         patch.object(test_input_source.time, "monotonic", side_effect=[0, 11]), \
         patch.object(test_input_source.time, "sleep") as sleep:
        result = test_input_source.enable(session)
        checks["discovery_deadline_stops_without_keys_or_selection"] = not result["ready"] and query.call_count == 1 and not sleep.called
    session.lease = Mock()
    missing_mode = {"registration_status": 0, "current_source": session.source_id, "available": False}
    with patch.object(test_input_source, "install_registration_copy", return_value=Path("/synthetic/HT.app")), \
         patch.object(test_input_source, "third_party_registration", return_value={}), \
         patch.object(test_input_source, "remove_registration_copy") as cleanup, \
         patch.object(test_input_source.subprocess, "run"), \
         patch.object(test_input_source.subprocess, "check_output") as probe:
        found = dict(missing_mode, available=True)
        probe.side_effect = [json.dumps(missing_mode), json.dumps(found)]
        result = test_input_source.register(session)
        checks["fresh_process_can_discover_mode_before_cleanup"] = (
            result["available"] and result["discovery_attempts"] == [missing_mode, found]
            and [call.args[0][-1] for call in probe.call_args_list] == ["register", "rediscover"]
            and not cleanup.called)
        probe.side_effect = [json.dumps(missing_mode)] * 2
        result = test_input_source.register(session)
        checks["undiscovered_mode_is_cleaned_after_bounded_retry"] = not result["available"] and cleanup.call_count == 1
    with tempfile.TemporaryDirectory(prefix="input-guard-tooling-", dir=project.ROOT / "private") as temporary:
        root = Path(temporary)
        startup_session = SimpleNamespace(foreground=True, bundle_id="dev.ht999t.inputmethod.test", root=root)
        process = Mock(pid=12345)
        process.poll.return_value = None
        with patch.object(test_input_source, "install_registration_copy", return_value=root / "registered.app"), \
             patch.object(test_input_source.subprocess, "Popen", return_value=process), \
             patch.object(test_input_source.subprocess, "check_output", return_value="false\n"), \
             patch("test_session.stop_process") as stop:
            try:
                with test_input_source.running_input_method(startup_session):
                    raise AssertionError("unready input method was yielded")
            except RuntimeError:
                checks["unready_input_method_is_stopped_before_frontend"] = stop.call_args.args == (process,)
        with patch.object(test_input_source, "install_registration_copy", return_value=root / "registered.app"), \
             patch.object(test_input_source.subprocess, "Popen", return_value=process), \
             patch.object(test_input_source.subprocess, "check_output", return_value="true\n"), \
             patch("test_session.stop_process") as stop:
            try:
                with test_input_source.running_input_method(startup_session) as startup:
                    checks["startup_evidence_requires_finished_launching"] = startup["finished_launching"] and startup["started_by_controller"]
                    raise RuntimeError("synthetic client failure")
            except RuntimeError:
                checks["client_failure_stops_owned_input_process"] = stop.call_args.args == (process,)
        app = root / "HaoGouTestHT999.app"
        session = SimpleNamespace(root=root, source_id="dev.ht999t.inputmethod.test.pinyin")
        marker = root / "registration-copy.json"
        def fixture():
            (app / "Contents").mkdir(parents=True, exist_ok=True)
            (app / "Contents/program").write_text("synthetic program fixture")
            marker.write_text(json.dumps({"path": str(app), "hashes": inventory(app)}))
        with patch.object(test_input_source, "registration_path", return_value=app), \
             patch.object(test_input_source, "current_source", return_value="com.apple.keylayout.ABC") as current, \
             patch.object(test_input_source.subprocess, "run", return_value=SimpleNamespace(returncode=1, stdout="")) as command:
            fixture()
            marker.unlink()
            result = test_input_source.remove_registration_copy(session)
            checks["unowned_bundle_retained"] = not result["removed"] and app.is_dir()
            fixture()
            (app / "Contents/program").write_text("modified fixture")
            result = test_input_source.remove_registration_copy(session)
            checks["modified_bundle_retained"] = not result["removed"] and app.is_dir()
            fixture()
            current.return_value = session.source_id
            result = test_input_source.remove_registration_copy(session)
            checks["selected_bundle_retained"] = not result["removed"] and app.is_dir()
            current.return_value = "com.apple.keylayout.ABC"
            command.return_value = SimpleNamespace(returncode=0, stdout="n" + str(app / "Contents/program") + "\n")
            result = test_input_source.remove_registration_copy(session)
            checks["open_bundle_retained"] = not result["removed"] and app.is_dir()
            command.return_value = SimpleNamespace(returncode=0, stdout="p1\ncPython\nn" + str(app / "Contents/program") + "\n")
            result = test_input_source.remove_registration_copy(session)
            checks["open_bundle_with_named_holder_retained"] = not result["removed"] and app.is_dir()
            command.side_effect = subprocess.TimeoutExpired("lsof", 5)
            result = test_input_source.remove_registration_copy(session)
            checks["timed_out_check_retains_bundle"] = not result["removed"] and app.is_dir()
            trash = root / "synthetic-trash"
            trash.mkdir()
            opened = SimpleNamespace(returncode=1, stdout="")
            def retire(arguments, **kwargs):
                if arguments[0] == "/usr/bin/trash":
                    folder = Path(arguments[1])
                    if folder.suffix == ".app" or not (folder / app.stem / "Contents/program").is_file():
                        raise AssertionError("Expected an intact bundle inside a plain folder")
                    folder.rename(trash / folder.name)
                return opened
            command.side_effect = retire
            result = test_input_source.remove_registration_copy(session)
            checks["verified_copy_trashed_inside_directory"] = (
                result["removed"] and not app.exists() and len(list(trash.glob("*/" + app.stem))) == 1 and marker.exists())
            fixture()
            opened = SimpleNamespace(returncode=0, stdout="p1\ncCursorUIViewService\nn" + str(app / "Contents/program") + "\n")
            result = test_input_source.remove_registration_copy(session)
            checks["system_icon_reader_does_not_block_trash"] = result["removed"] and not app.exists()
            fixture()
            def fail_trash(arguments, **kwargs):
                if arguments[0] == "/usr/bin/trash":
                    raise subprocess.CalledProcessError(1, arguments)
                return opened
            command.side_effect = fail_trash
            try:
                test_input_source.remove_registration_copy(session)
            except subprocess.CalledProcessError:
                checks["trash_failure_restores_owned_copy_for_retry"] = (
                    app.is_dir() and not list(root.glob(app.stem + "-retired-*")))
            app.rename(root / "restored-fixture")
            other = root / "unrelated"
            other.mkdir()
            app.symlink_to(other, target_is_directory=True)
            result = test_input_source.remove_registration_copy(session)
            checks["redirected_bundle_retained"] = not result["removed"] and app.is_symlink() and other.is_dir()
        session = SimpleNamespace(root=root, foreground=True, bundle_id="dev.sgoff.inputmethod.sogou", validate=lambda: None)
        with patch.object(test_input_source.subprocess, "check_output") as command:
            checks["formal_identity_rejected_before_preferences"] = False
            try:
                test_input_source.third_party_registration(session, "prepare")
            except ValueError:
                checks["formal_identity_rejected_before_preferences"] = not command.called
        domain = "dev.haogou.preference-tests." + uuid.uuid4().hex
        binary = root / "preferences-test"
        subprocess.run(["xcrun", "swiftc", "-D", "HAOGOU_PREFERENCE_TEST",
                        str(project.ROOT / "test_input_source_preferences.swift"), "-o", str(binary)],
                       check=True, capture_output=True)
        bundle = "dev.ht999t.inputmethod.test"
        transaction = root / "preferences-transaction.json"
        key = "AppleEnabledThirdPartyInputSources"
        code = '''import Foundation
let key=CommandLine.arguments[2] as CFString,domain=CommandLine.arguments[1] as CFString
let value=try JSONSerialization.jsonObject(with:Data(CommandLine.arguments[3].utf8),options:.fragmentsAllowed)
CFPreferencesSetValue(key,value is NSNull ? nil:value as CFPropertyList,domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost)
guard CFPreferencesSynchronize(domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost) else {exit(74)}'''
        def seed(rows):
            subprocess.run(["xcrun", "swift", "-e", code, domain, key, json.dumps(rows)], check=True, capture_output=True)
        def action(name):
            return json.loads(subprocess.check_output([str(binary), name, bundle, bundle + ".pinyin", str(transaction), domain], text=True))
        other = {"Bundle ID": "synthetic.unrelated", "InputSourceKind": "Keyboard Input Method"}
        existing = {"Bundle ID": bundle, "InputSourceKind": "Keyboard Input Method"}
        try:
            seed([other, existing])
            prepared = action("prepare")
            checks["prepare_preserves_unrelated_and_existing_entries"] = prepared["other_input_sources_unchanged"] and len(prepared["entries_after"]) == 2
            action("prepare")
            added_other = {"Bundle ID": "synthetic.concurrent", "InputSourceKind": "Keyboard Input Method"}
            seed([other, added_other] + prepared["entries_after"])
            restored = action("restore")
            checks["restore_preserves_concurrent_entries_and_original_ht_entry"] = restored["other_input_sources_unchanged"] and restored["entries_after"] == [existing] and not transaction.exists()
            seed(None)
            action("prepare")
            restored = action("restore")
            checks["missing_preference_round_trip"] = restored["entries_after"] == [] and not transaction.exists()
            action("prepare")
            data = json.loads(transaction.read_text())
            data["bundle_id"] = "synthetic.other"
            transaction.write_text(json.dumps(data))
            rejected = subprocess.run([str(binary), "restore", bundle, bundle + ".pinyin", str(transaction), domain], capture_output=True)
            checks["mismatched_transaction_rejected"] = rejected.returncode == 78
        finally:
            seed(None)
            (Path.home() / "Library/Preferences" / (domain + ".plist")).unlink(missing_ok=True)
    if not all(checks.values()): raise RuntimeError("Input source cleanup safety checks failed: " + json.dumps(checks))
    return {"passed": True, "checks": checks, "real_input_sources_modified": False}


if __name__ == "__main__": print(json.dumps(run(), indent=2))
