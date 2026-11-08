#!/usr/bin/env python3
"""Exercise delivery failures using synthetic files and mocked signing only."""

import copy
import hashlib
import json
import shutil
import subprocess
import sys
import tarfile
import tempfile
import types
import unittest
from pathlib import Path
from unittest.mock import patch

import import_base_program
import release
import source_bundle


class DeliveryRegressions(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="haogou-delivery-tests-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        self.work = self.root / "work"
        self.app = self.work / "build/HaoGouInput.app"
        self.app.mkdir(parents=True)
        (self.app / "program").write_bytes(b"synthetic executable")
        (self.app / "program").chmod(0o755)
        self.sources = {"source.mm": "source digest"}
        self.tools = {"tool.py": "tool digest"}
        self.config = {"version": "test", "name": "HaoGouInput"}
        for mock in (
            patch.object(release, "ROOT", self.work),
            patch.object(release.project, "APP", self.app),
            patch.object(release.project, "CONFIG", self.config),
            patch.object(release.project, "source_hashes", return_value=self.sources),
            patch.object(release, "verification_tool_hashes", return_value=self.tools),
        ):
            mock.start()
            self.addCleanup(mock.stop)
        hashes, metadata = release.build_inventory()
        self.report = {"schema": release.VERIFICATION_SCHEMA, "status": "backend_verified",
                       "project": self.config, "build_sources": self.sources,
                       "build_hashes": hashes, "build_metadata": metadata,
                       "verification_tools": self.tools, "keyboard_frontend": "pending"}
        self.report_path = self.work / "build/verification.json"
        self.report_path.write_text(json.dumps(self.report))

    def source_tree(self):
        root = self.root / "source"
        root.mkdir()
        (root / "example.py").write_text("value = 1\n")
        for mock in (patch.object(source_bundle, "ROOT", root),
                     patch.object(source_bundle, "ALLOWLIST", frozenset({"example.py"})),
                     patch.object(source_bundle, "CONDITIONAL_FILES", frozenset())):
            mock.start()
            self.addCleanup(mock.stop)
        return root

    def original_program(self):
        app = self.root / "SogouInput.app"
        app.mkdir()
        (app / "program").write_bytes(b"original synthetic executable")
        baseline = self.root / "baseline.json"
        baseline.write_text(json.dumps({"version": "test", "files": {
            "program": hashlib.sha256((app / "program").read_bytes()).hexdigest()}}))
        destination = self.work / "private/original"
        for mock in (patch.object(import_base_program, "BASELINE", baseline),
                     patch.object(import_base_program, "DESTINATION", destination)):
            mock.start()
            self.addCleanup(mock.stop)
        return app, destination

    def fake_package_command(self, command, **kwargs):
        if command[0] == "codesign":
            return subprocess.CompletedProcess(command, 0)
        if "-c" in command:
            with tarfile.open(command[-1], "w") as archive:
                archive.add(command[-2], arcname=self.app.name)
        elif "-x" in command:
            with tarfile.open(command[-2]) as archive:
                archive.extractall(command[-1])
        else:
            self.fail("Unexpected command: " + repr(command))
        return subprocess.CompletedProcess(command, 0)

    def test_valid_backend_report_accepts_pending_keyboard(self):
        self.assertIs(release.validate_verification_report(self.report), self.report)

    def test_rejects_incomplete_and_old_report(self):
        for key, value in (("status", "failed"), ("schema", 1), ("project", {}),
                           ("build_sources", {}), ("verification_tools", {}), ("build_metadata", {})):
            report = copy.deepcopy(self.report)
            report[key] = value
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                release.validate_verification_report(report)

    def test_symlink_change_invalidates_report(self):
        (self.app / "alias").symlink_to("program")
        with self.assertRaises(RuntimeError):
            release.validate_verification_report(self.report)
        self.assertEqual(release.build_hashes()["alias"], "symlink:program")

    def test_permissions_change_invalidates_report(self):
        (self.app / "program").chmod(0o644)
        with self.assertRaises(RuntimeError):
            release.validate_verification_report(self.report)

    def test_external_symlink_is_rejected_without_hashing_target(self):
        outside = self.root / "outside"
        outside.write_bytes(b"outside bundle")
        (self.app / "alias").symlink_to(outside)
        with self.assertRaises(RuntimeError):
            release.build_hashes()

    def test_empty_build_is_rejected(self):
        (self.app / "program").unlink()
        with self.assertRaises(RuntimeError):
            release.build_hashes()

    def test_build_changes_during_verification_are_rejected(self):
        inventory = release.build_inventory()
        (self.app / "program").write_bytes(b"replacement program")
        with self.assertRaises(RuntimeError):
            release.ensure_unchanged(self.sources, inventory, self.tools)

    def test_interrupted_verification_blocks_prior_success(self):
        before = self.report_path.read_bytes()
        with patch.object(release, "_verify", side_effect=KeyboardInterrupt):
            with self.assertRaises(KeyboardInterrupt):
                release.verify()
        self.assertEqual(self.report_path.read_bytes(), before)
        with self.assertRaises(RuntimeError):
            release.validate_verification_report(self.report)

    def test_successful_verification_clears_failure_marker(self):
        marker = self.work / "build/verification-in-progress.json"
        marker.write_text("previous failure")
        with patch.object(release, "_verify"):
            release.verify()
        self.assertFalse(marker.exists())

    def test_release_operations_are_exclusive(self):
        with release.release_lock():
            with self.assertRaises(RuntimeError):
                with release.release_lock():
                    self.fail("Concurrent operation entered")

    def test_package_roundtrip_and_no_overwrite(self):
        with patch.object(release.subprocess, "run", side_effect=self.fake_package_command):
            release.package()
            with self.assertRaises(RuntimeError):
                release.package()
        outputs = self.root / "outputs"
        self.assertEqual(len(list(outputs.iterdir())), 3)
        result = json.loads((outputs / "HaoGouInput-test-验证.json").read_text())
        self.assertTrue(result["archive"]["extraction_verified"])

    def test_package_failure_leaves_no_final_archive(self):
        def fail_extraction(command, **kwargs):
            if "-x" in command:
                raise subprocess.CalledProcessError(1, command)
            return self.fake_package_command(command, **kwargs)
        with patch.object(release.subprocess, "run", side_effect=fail_extraction):
            with self.assertRaises(subprocess.CalledProcessError):
                release.package()
        self.assertEqual(list((self.root / "outputs").iterdir()), [])

    def test_package_rejects_changed_extracted_permissions(self):
        def change_extracted(command, **kwargs):
            result = self.fake_package_command(command, **kwargs)
            if "-x" in command:
                (Path(command[-1]) / self.app.name / "program").chmod(0o644)
            return result
        with patch.object(release.subprocess, "run", side_effect=change_extracted):
            with self.assertRaises(RuntimeError):
                release.package()
        self.assertEqual(list((self.root / "outputs").iterdir()), [])

    def test_package_interruption_leaves_no_final_archive(self):
        def interrupt(command, **kwargs):
            if "-x" in command:
                raise KeyboardInterrupt()
            return self.fake_package_command(command, **kwargs)
        with patch.object(release.subprocess, "run", side_effect=interrupt):
            with self.assertRaises(KeyboardInterrupt):
                release.package()
        self.assertEqual(list((self.root / "outputs").iterdir()), [])

    def test_package_preserves_competing_output(self):
        original_link = release.os.link
        competitor = self.root / "outputs/HaoGouInput-test-arm64.zip"
        def create_competitor(source, destination):
            competitor.write_bytes(b"competing output")
            return original_link(source, destination)
        with patch.object(release.subprocess, "run", side_effect=self.fake_package_command), \
                patch.object(release.os, "link", side_effect=create_competitor):
            with self.assertRaises(FileExistsError):
                release.package()
        self.assertEqual(competitor.read_bytes(), b"competing output")
        self.assertEqual(len(list(competitor.parent.iterdir())), 1)

    def test_source_archive_roundtrip(self):
        self.source_tree()
        output = self.root / "source.tar.gz"
        source_bundle.create(output)
        with tarfile.open(output) as archive:
            manifest = json.load(archive.extractfile("SOURCE-MANIFEST.json"))
            self.assertEqual(manifest["files"][0]["path"], "example.py")
            self.assertEqual(archive.extractfile("example.py").read(), b"value = 1\n")

    def test_source_archive_preserves_competing_output(self):
        self.source_tree()
        output = self.root / "source.tar.gz"
        original_link = source_bundle.os.link
        def create_competitor(source, destination):
            output.write_bytes(b"competing output")
            return original_link(source, destination)
        with patch.object(source_bundle.os, "link", side_effect=create_competitor):
            with self.assertRaises(FileExistsError):
                source_bundle.create(output)
        self.assertEqual(output.read_bytes(), b"competing output")

    def test_source_symlink_rejected_before_content_read(self):
        root = self.source_tree()
        (root / "example.py").unlink()
        (root / "example.py").symlink_to(self.app / "program")
        with patch.object(source_bundle, "dependency_gaps") as inspect:
            with self.assertRaises(RuntimeError):
                source_bundle.checked_files()
            inspect.assert_not_called()

    def test_source_interruption_leaves_no_final_archive(self):
        self.source_tree()
        output = self.root / "source.tar.gz"
        with patch.object(source_bundle.tarfile.TarFile, "add", side_effect=KeyboardInterrupt):
            with self.assertRaises(KeyboardInterrupt):
                source_bundle.create(output)
        self.assertFalse(output.exists())
        self.assertFalse(list(self.root.glob(".haogou-source-*")))

    def test_dictionary_report_requires_current_complete_run(self):
        fake = types.SimpleNamespace(SCENARIOS=("scenario",), TOOL_FILES=("probe.mm",))
        (self.work / "probe.mm").write_text("synthetic probe")
        report = {"schema": 2, "passed": True, "version": self.config["version"],
                  "program_file_or_link_differences": {}, "sources_unchanged": True,
                  "tools_unchanged": True, "build_unchanged": True,
                  "build_sources": self.sources, "build_hashes": release.build_hashes(),
                  "unit_probe": {"passed": True}, "scenarios": {"scenario": {}},
                  "tool_hashes": {"probe.mm": release.digest(self.work / "probe.mm")}}
        path = self.root / "dictionary-report.json"
        path.write_text(json.dumps(report))
        with patch.dict(sys.modules, {"run_dictionary_save_guard_tests": fake}):
            self.assertEqual(release.dictionary_save_verification(path), report)
            for name, value in (("post_run_attestation", {}), ("tool_hashes", {}),
                                ("schema", 1), ("scenarios", {}), ("unit_probe", {}),
                                ("tools_unchanged", False), ("program_file_or_link_differences", None)):
                invalid = copy.deepcopy(report)
                invalid[name] = value
                path.write_text(json.dumps(invalid))
                with self.subTest(name=name), self.assertRaises(RuntimeError):
                    release.dictionary_save_verification(path)

    def test_import_interruption_cleans_only_new_destination(self):
        source, destination = self.original_program()
        with patch.object(import_base_program.subprocess, "run", side_effect=KeyboardInterrupt):
            with self.assertRaises(KeyboardInterrupt):
                import_base_program.import_program(source)
        self.assertFalse(destination.exists())
        self.assertTrue((source / "program").exists())

    def test_import_never_replaces_existing_backup(self):
        source, destination = self.original_program()
        destination.mkdir(parents=True)
        (destination / "preserved").write_bytes(b"prior backup")
        with patch.object(import_base_program.subprocess, "run") as run:
            with self.assertRaises(RuntimeError):
                import_base_program.import_program(source)
            run.assert_not_called()
        self.assertEqual((destination / "preserved").read_bytes(), b"prior backup")

    def test_import_rejects_special_file_before_hashing(self):
        import os
        source, _ = self.original_program()
        os.mkfifo(source / "pipe")
        with patch.object(import_base_program, "digest") as digest:
            with self.assertRaises(RuntimeError):
                import_base_program.verify(source)
            digest.assert_not_called()

    def test_import_rejects_external_symlink(self):
        source, _ = self.original_program()
        (source / "alias").symlink_to(self.app / "program")
        with self.assertRaises(RuntimeError):
            import_base_program.verify(source)

    def test_import_success_verifies_copied_program(self):
        source, destination = self.original_program()
        def copy_program(command, **kwargs):
            shutil.copytree(command[-2], command[-1], symlinks=True)
        with patch.object(import_base_program.subprocess, "run", side_effect=copy_program):
            result = import_base_program.import_program(source)
        self.assertTrue(result["program_verified"])
        self.assertEqual((destination / "SogouInput.app/program").read_bytes(), (source / "program").read_bytes())


if __name__ == "__main__":
    unittest.main(verbosity=2)
