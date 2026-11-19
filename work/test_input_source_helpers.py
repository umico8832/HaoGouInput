import json
from pathlib import Path
import subprocess
import tempfile
import uuid
from types import SimpleNamespace
from unittest.mock import patch

import project
import test_input_source
from app_update import inventory


def run():
    checks = {}
    with tempfile.TemporaryDirectory(prefix="input-guard-tooling-", dir=project.ROOT / "private") as temporary:
        root = Path(temporary)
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
            command.side_effect = subprocess.TimeoutExpired("lsof", 5)
            result = test_input_source.remove_registration_copy(session)
            checks["timed_out_check_retains_bundle"] = not result["removed"] and app.is_dir()
            command.side_effect = None
            command.return_value = SimpleNamespace(returncode=1, stdout="")
            result = test_input_source.remove_registration_copy(session)
            checks["verified_closed_fixture_trashed"] = result["removed"] and command.call_args.args[0] == ["/usr/bin/trash", str(app)] and marker.exists()
            app.rename(root / "trashed-fixture")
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
