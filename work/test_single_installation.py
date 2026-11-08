import contextlib
import copy
import json
import os
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch

import app_update
import project


class SingleInstallationTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="haogou-single-install-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.work = self.root / "work"
        self.snapshots = self.work / "private/installation-updates"
        self.snapshots.mkdir(parents=True)
        self.build = self.root / "build/SGOffInput.app"
        self.installed = self.root / "installed/SGOffInput.app"
        self.config = copy.deepcopy(project.CONFIG)
        for name, value in (("ROOT", self.work), ("APP", self.build), ("CONFIG", self.config)):
            mock = patch.object(project, name, value)
            mock.start(); self.addCleanup(mock.stop)
        for name, value in (("INSTALL", self.installed), ("SNAPSHOTS", self.snapshots)):
            mock = patch.object(app_update, name, value)
            mock.start(); self.addCleanup(mock.stop)

    def program(self, path, content):
        (path / "Contents/MacOS").mkdir(parents=True)
        metadata = {"CFBundleIdentifier": self.config["bundle_identifier"],
                    "CFBundleExecutable": self.config["name"], "CFBundleVersion": "11973",
                    "CFBundleShortVersionString": "6.25.1", "HaoGouProjectVersion": self.config["version"],
                    "InputMethodConnectionName": self.config["connection_name"],
                    "ComponentInputModeDict": {"tsInputModeListKey": {
                        self.config["mode_identifier"]: {"TISInputSourceID": self.config["input_source_identifier"]}}}}
        (path / "Contents/Info.plist").write_bytes(plistlib.dumps(metadata))
        (path / "Contents/MacOS" / self.config["name"]).write_text(content)
        settings = path / "Contents" / (self.config["settings_name"] + ".app")
        (settings / "Contents/MacOS").mkdir(parents=True)
        (settings / "Contents/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": self.config["settings_identifier"],
            "CFBundleExecutable": self.config["settings_name"]}))
        (settings / "Contents/MacOS" / self.config["settings_name"]).write_text(content)
        return path

    def test_registered_identity_is_the_only_production_target(self):
        self.assertEqual(self.config["bundle_identifier"], "dev.sgoff.inputmethod.sogou")
        self.assertEqual(self.config["input_source_identifier"], "dev.sgoff.inputmethod.sogou.pinyin")
        self.assertEqual(self.config["connection_name"], "SGOff_InputMethod_Connection")
        self.assertEqual(self.config["settings_identifier"], "dev.sgoff.SGOffPreference")
        self.assertEqual(self.config["name"], "SGOffInput")

    def test_wrong_settings_or_connection_identity_is_rejected(self):
        app = self.program(self.build, "synthetic")
        path = app / "Contents/Info.plist"
        original = plistlib.loads(path.read_bytes())
        with patch.object(app_update.subprocess, "run"):
            app_update.verify_app(app)
            for key in ("CFBundleIdentifier", "CFBundleExecutable", "InputMethodConnectionName"):
                changed = dict(original); changed[key] = "wrong"
                path.write_bytes(plistlib.dumps(changed))
                with self.subTest(key=key), self.assertRaises(RuntimeError):
                    app_update.verify_app(app)
            path.write_bytes(plistlib.dumps(original))
            settings = project.settings_bundle(app) / "Contents/Info.plist"
            values = plistlib.loads(settings.read_bytes()); values["CFBundleIdentifier"] = "dev.haogou.preferences"
            settings.write_bytes(plistlib.dumps(values))
            with self.assertRaises(RuntimeError): app_update.verify_app(app)

    def test_redirected_stage_directory_is_rejected(self):
        outside = self.root / "outside"
        outside.mkdir()
        link = self.snapshots / "1000000000000000000"
        link.symlink_to(outside)
        with self.assertRaises(ValueError): app_update.managed_root(link)

    def test_historical_unused_install_backups_are_not_valid_rollbacks(self):
        root = self.work / "private/program-updates/1000000000000000000"
        root.mkdir(parents=True)
        with self.assertRaises(ValueError): app_update.managed_root(root, historical=True)

    def test_changed_or_consumed_stage_never_stops_live_input(self):
        root = self.snapshots / "1000000000000000000"
        source = self.program(root / "staged/SGOffInput.app", "synthetic")
        descriptor = {"kind":"update", "stage":str(source), "consumed":False,
                      "source_id":self.config["input_source_identifier"],
                      "stage_hashes":app_update.inventory(source), "verification":{}}
        (project.executable(source)).write_text("changed")
        for consumed in (False, True):
            descriptor["consumed"] = consumed
            (root / "stage.json").write_text(json.dumps(descriptor))
            with patch.object(app_update, "verify_app"), patch.object(app_update.release, "validate_verification_report"), patch.object(app_update, "suspend_input") as suspend:
                with self.assertRaises(ValueError): app_update.apply_staged(root)
            suspend.assert_not_called()

    def test_input_source_restored_after_failure(self):
        source = self.config["input_source_identifier"]
        calls = []
        def control(action, *arguments):
            calls.append((action, arguments))
            if action == "query":
                return json.dumps({"current":source if len(calls) == 1 else "ABC"})
            return "ABC"
        with patch.object(app_update, "prepare_control"), patch.object(app_update, "running_pids", return_value=[]), patch.object(app_update, "control", side_effect=control):
            with self.assertRaises(RuntimeError):
                with app_update.suspend_input(): raise RuntimeError("injected failure")
        self.assertIn(("select", (source,)), calls)

    def test_user_source_change_is_preserved(self):
        calls = []
        def control(action, *arguments):
            calls.append((action, arguments))
            if action == "query":
                return json.dumps({"current":self.config["input_source_identifier"] if len(calls) == 1 else "user-choice"})
            return "ABC"
        with patch.object(app_update, "prepare_control"), patch.object(app_update, "running_pids", return_value=[]), patch.object(app_update, "control", side_effect=control):
            with app_update.suspend_input(): pass
        self.assertFalse(any(action == "select" for action, _ in calls))

    def test_retirement_requires_matching_installed_build(self):
        with patch.object(app_update, "plan", return_value={"update_needed":True}):
            with self.assertRaises(RuntimeError): app_update.retire_unused_install()

    def test_repeated_update_keeps_previous_rollback_and_does_not_stop_input(self):
        with patch.object(app_update, "plan", return_value={"update_needed":False}), patch.object(app_update, "stage") as stage, patch.object(app_update, "apply_staged") as apply:
            self.assertEqual(app_update.update()["status"], "already_current")
        stage.assert_not_called()
        apply.assert_not_called()

    def test_current_install_cannot_create_a_duplicate_stage(self):
        with patch.object(app_update, "plan", return_value={"update_needed":False}):
            with self.assertRaises(RuntimeError): app_update.stage()
        self.assertFalse(list(self.snapshots.iterdir()))


if __name__ == "__main__":
    unittest.main()
