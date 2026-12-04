import hashlib
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import types
import unittest
from unittest.mock import call, patch

import build_input_source_guard
import development_hygiene as hygiene
import development_retention as retention


class DevelopmentRetentionTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="haogou-retention-tests-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.work = self.root / "work"
        self.private = self.work / "private"
        self.private.mkdir(parents=True)
        self.outputs = self.root / "outputs"
        self.outputs.mkdir()
        for mock in (patch.object(retention.project, "ROOT", self.work),
                     patch.object(retention.project, "CONFIG", {"version": "0.5.22", "bundle_identifier": "dev.haogou.inputmethod"})):
            mock.start()
            self.addCleanup(mock.stop)

    def program(self, path, identifier="dev.haogou.inputmethod"):
        (path / "Contents").mkdir(parents=True)
        (path / "Contents/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": identifier, "HaoGouProjectVersion": "0.5.21"}))
        (path / "Contents/program").write_bytes(b"synthetic program")
        return path

    def transaction(self, stamp, legacy=False, group=None):
        group = group or ("legacy-program-updates" if legacy else "program-updates")
        root = self.private / group / stamp
        transaction = root / "transaction" if legacy else root
        identifier = "dev.sgoff.inputmethod.sogou" if legacy else "dev.haogou.inputmethod"
        previous = self.program(transaction / "previous.app", identifier)
        (transaction / "result.json").write_text(json.dumps({
            "backup_verified": True, "data_modified": False,
            "previous_program_hashes": retention.inventory(previous)}))
        if legacy:
            (root / "stage.json").write_text(json.dumps({"consumed": True}))
        return previous

    def verify_synthetic(self, app, identifier):
        metadata = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        if metadata["CFBundleIdentifier"] != identifier:
            raise ValueError("identity differs")
        return retention.inventory(app)

    def test_keeps_latest_verified_rollback_for_each_installation(self):
        older = self.transaction("1000000000000000000")
        latest = self.transaction("2000000000000000000")
        legacy_old = self.transaction("1000000000000000000", True)
        legacy_latest = self.transaction("2000000000000000000", True)
        with patch.object(retention, "verify_program", side_effect=self.verify_synthetic):
            result = retention.plan()
        self.assertEqual({c["path"] for c in result["candidates"]}, {str(older), str(legacy_old)})
        self.assertEqual({c["path"] for c in result["retained"]}, {str(latest), str(legacy_latest)})

    def test_invalid_latest_snapshot_preserves_all_older_rollbacks(self):
        self.transaction("1000000000000000000")
        latest = self.transaction("2000000000000000000")
        (latest.parent / "result.json").write_text(json.dumps({"backup_verified": False}))
        with patch.object(retention, "verify_program", side_effect=self.verify_synthetic):
            result = retention.plan()
        self.assertFalse(result["candidates"])
        self.assertTrue(result["skipped"])

    def test_legacy_snapshot_hash_mismatch_preserves_group(self):
        self.transaction("1000000000000000000", True)
        latest = self.transaction("2000000000000000000", True)
        (latest / "Contents/program").write_bytes(b"changed")
        with patch.object(retention, "verify_program", side_effect=self.verify_synthetic):
            self.assertFalse(retention.plan()["candidates"])

    def test_does_not_follow_program_symlink(self):
        outside = self.program(self.root / "outside.app")
        (self.private / "review-baseline-0.5.18").mkdir()
        (self.private / "review-baseline-0.5.18/HaoGouInput.app").symlink_to(outside)
        with self.assertRaises(ValueError):
            retention.inventory(self.private / "review-baseline-0.5.18/HaoGouInput.app")
        self.assertTrue(outside.exists())

    def test_external_file_symlink_is_rejected(self):
        app = self.program(self.private / "program.app")
        outside = self.root / "outside"
        outside.write_bytes(b"outside")
        (app / "Contents/link").symlink_to(outside)
        with self.assertRaises(ValueError):
            retention.inventory(app)

    def test_installer_keeps_two_latest_delivered_versions(self):
        for version in ("0.5.9", "0.5.19", "0.5.20"):
            archive = self.outputs / ("HaoGouInput-" + version + "-arm64.zip")
            archive.write_bytes(version.encode())
            checksum = self.outputs / ("SHA256-HaoGouInput-" + version + ".txt")
            checksum.write_text(hashlib.sha256(archive.read_bytes()).hexdigest() + "  " + archive.name + "\n" + "0" * 64 + "  source.tar.gz\n")
        result = retention.plan()
        self.assertEqual([Path(c["path"]).name for c in result["candidates"]], ["HaoGouInput-0.5.9-arm64.zip"])
        self.assertEqual(len(result["retained"]), 2)

    def test_bad_installer_checksum_blocks_archive_cleanup(self):
        for version in ("0.5.1", "0.5.2", "0.5.3"):
            (self.outputs / ("HaoGouInput-" + version + "-arm64.zip")).write_bytes(b"archive")
        result = retention.plan()
        self.assertFalse(result["candidates"])
        self.assertTrue(result["skipped"])

    def clean_fixture(self):
        path = self.program(self.private / "obsolete.app")
        item = retention.candidate(path, "obsolete_rollback")
        return path, {"candidates": [item], "retained": [], "skipped": []}

    def test_open_file_prevents_trash(self):
        path, plan = self.clean_fixture()
        with patch.object(retention, "plan", return_value=plan), patch.object(retention, "unused", return_value=False), patch.object(retention, "move_to_trash") as trash:
            result = retention.clean()
        trash.assert_not_called()
        self.assertTrue(path.exists())
        self.assertEqual(result["allocated_bytes_moved_to_trash"], 0)

    def test_changed_candidate_prevents_trash(self):
        path, plan = self.clean_fixture()
        (path / "Contents/program").write_bytes(b"modified since plan")
        with patch.object(retention, "plan", return_value=plan), patch.object(retention, "unused", return_value=True), patch.object(retention, "move_to_trash") as trash:
            result = retention.clean()
        trash.assert_not_called()
        self.assertTrue(result["in_use_or_changed"])

    def test_changed_retained_snapshot_blocks_retirement(self):
        path, plan = self.clean_fixture()
        retained = self.program(self.private / "retained.app")
        plan["retained"] = [retention.candidate(retained, "retained_rollback")]
        (retained / "Contents/program").write_bytes(b"changed retained program")
        with patch.object(retention, "plan", return_value=plan), patch.object(retention, "unused", return_value=True), patch.object(retention, "move_to_trash") as trash:
            retention.clean()
        trash.assert_not_called()
        self.assertTrue(path.exists())

    def test_trash_failure_is_reported_without_success_count(self):
        path, plan = self.clean_fixture()
        with patch.object(retention, "plan", return_value=plan), patch.object(retention, "unused", return_value=True), patch.object(retention, "move_to_trash", side_effect=OSError("trash unavailable")):
            result = retention.clean()
        self.assertTrue(path.exists())
        self.assertFalse(result["trashed"])
        self.assertTrue(result["in_use_or_changed"])

    def test_successful_retirement_moves_only_selected_payload(self):
        path, plan = self.clean_fixture()
        report = path.parent / "verification.json"
        report.write_text("evidence")
        destination = self.root / "synthetic-trash.app"
        with patch.object(retention, "plan", return_value=plan), patch.object(retention, "unused", return_value=True), patch.object(retention, "move_to_trash", side_effect=lambda p:p.rename(destination)):
            result = retention.clean()
        self.assertFalse(path.exists())
        self.assertTrue(destination.exists())
        self.assertEqual(report.read_text(), "evidence")
        self.assertGreater(result["allocated_bytes_moved_to_trash"], 0)

    def test_open_file_check_timeout_preserves_payload(self):
        path = self.program(self.private / "program.app")
        with patch.object(retention.subprocess, "run", side_effect=subprocess.TimeoutExpired("lsof", 10)):
            self.assertFalse(retention.unused(path))

    def test_live_test_owner_is_protected(self):
        self.assertTrue(hygiene.owner_alive({"owner_pid": os.getpid()}))

    def test_failed_development_command_still_runs_cleanup(self):
        with patch.object(hygiene.subprocess, "run", return_value=types.SimpleNamespace(returncode=7)), patch.object(hygiene, "clean", return_value={"report":"synthetic.json", "allocated_bytes_moved_to_trash":0}) as clean:
            self.assertEqual(hygiene.run_and_clean(["synthetic-command"]), 7)
        clean.assert_called_once()

    def test_cleanup_failure_makes_successful_command_fail(self):
        with patch.object(hygiene.subprocess, "run", return_value=types.SimpleNamespace(returncode=0)), patch.object(hygiene, "clean", side_effect=RuntimeError("check failed")):
            self.assertEqual(hygiene.run_and_clean(["synthetic-command"]), 1)

    def sessions(self):
        home = self.root / "synthetic-home"
        rows = []
        for number in (700, 701, 702):
            namespace = "HT" + str(number)
            root = self.private / namespace
            app = self.program(root / "HaoGouInput.app", "dev." + namespace.lower() + "t.inputmethod")
            self.program(app / "Contents/HaoGouSettings.app", "dev." + namespace.lower() + "t.preferences")
            profile = home / "Library/Application Support" / namespace / "InputMethod" / (namespace + "PY")
            profile.mkdir(parents=True)
            (profile / "fixture").write_text("synthetic profile")
            (root / "evidence.json").write_text("retain evidence")
            marker = root / "session.json"
            marker.write_text(json.dumps({"namespace": namespace, "ready": True,
                "app": str(app), "profile": str(profile),
                "source_id": "dev." + namespace.lower() + "t.inputmethod.pinyin"}))
            os.utime(marker, (number, number))
            rows.append((root, app, profile))
        return home, rows

    def test_session_cleanup_preserves_two_recent_sessions_and_releases_archived_namespace(self):
        home, rows = self.sessions()
        for index in range(6):
            report = self.outputs / ("开发环境清理-0.5.22-" + str(index) + ".json")
            report.write_text("{}")
            os.utime(report, (index + 1, index + 1))
        moved = []
        def trash(path):
            destination = self.root / ("synthetic-trash-" + str(len(moved)))
            path.rename(destination)
            moved.append(destination)
        with patch.object(hygiene, "PRIVATE", self.private), patch.object(Path, "home", return_value=home), patch.object(hygiene, "sources", return_value={"current_source":"production", "test_sources":[]}), patch.object(hygiene, "processes", return_value=[]), patch.object(hygiene, "clean_agents", return_value=0), patch.object(hygiene.subprocess, "run", return_value=types.SimpleNamespace(returncode=0)), patch.object(retention, "clean", return_value={"allocated_bytes_moved_to_trash":0}), patch.object(retention, "unused", return_value=True), patch.object(retention, "allocated_bytes", return_value=4096), patch.object(retention, "move_to_trash", side_effect=trash):
            result = hygiene.clean()
        self.assertEqual(result["sessions_archived"], 1)
        # 归档会话的程序、资料各挪走一次；测试源不在系统列表，随后整个编号目录与资料父目录回收。
        # 另有 6 份旧清理报告加本次 1 份，只留最近 5 份。
        self.assertEqual(len(moved), 6)
        self.assertEqual(result["namespaces_released"], ["HT700"])
        self.assertEqual(len(list(self.outputs.glob("开发环境清理-*.json"))), 5)
        self.assertFalse(rows[0][1].exists())
        self.assertFalse(rows[0][2].exists())
        self.assertTrue(all(app.exists() and profile.exists() for _, app, profile in rows[1:]))
        self.assertFalse(rows[0][0].exists())
        self.assertTrue(all((root / "evidence.json").exists() for root, _, _ in rows[1:]))
        self.assertFalse(result["trash_emptied"])

    def test_unlisted_finished_namespaces_are_released(self):
        home = self.root / "synthetic-home"
        # 编号: (就绪, 已归档, 描述文件时间)
        cases = {"HT801": (False, True, 1000), "HT802": (False, True, None), "HT803": (True, False, 1000),
                 "HT804": (False, False, 1000), "HT805": (False, True, 1000), "HT806": (False, False, None)}
        for namespace, (ready, archived, stamp) in cases.items():
            root = self.private / namespace
            root.mkdir()
            (root / "session.json").write_text(json.dumps({"namespace": namespace, "ready": ready, "archived": archived}))
            if stamp: os.utime(root / "session.json", (stamp, stamp))
            (home / "Library/Application Support" / namespace).mkdir(parents=True)
        registered = home / "Library/Input Methods/HaoGouTestHT802.app"
        registered.mkdir(parents=True)
        moved = []
        listed = {"current_source": "production", "test_sources": [{"source_id": "dev.ht805t.inputmethod.test.pinyin"}]}
        with patch.object(hygiene, "PRIVATE", self.private), patch.object(Path, "home", return_value=home), \
             patch.object(hygiene, "sources", return_value=listed), \
             patch.object(retention, "move_to_trash", side_effect=moved.append):
            released = hygiene.release_namespaces()
        # HT802 登记副本还在，HT803 是就绪会话，HT805 测试源仍在系统列表，HT806 刚中断不到一小时。
        self.assertEqual(sorted(released), ["HT801", "HT804"])
        self.assertEqual(len(moved), 4)

    def test_never_registered_preflight_application_can_be_cleaned(self):
        app = self.program(self.root / "Preflight.app", "dev.ht999t.guardfrontend")
        with patch.object(hygiene.subprocess, "run", return_value=types.SimpleNamespace(returncode=1)), \
             patch.object(hygiene.subprocess, "check_output", return_value='{"registered_here":false,"query_status":-10814}'):
            hygiene.unregister_test_application(app)
        self.assertTrue(app.exists())

    def test_permission_reset_preserves_shared_frontend_identity(self):
        app = self.program(self.root / "HT999.app", "dev.ht999t.inputmethod.test")
        helpers = app / "Contents/Helpers"
        shared = self.program(helpers / "HaoGouGuardFrontend.app", "dev.haogou.ht.guardfrontend")
        legacy_id = "dev.ht999t.guardfrontend"
        legacy = self.program(self.root / "LegacyFrontend.app", legacy_id)
        with patch.object(hygiene.subprocess, "run") as command:
            hygiene.reset_test_permissions(shared)
            hygiene.reset_test_permissions(app)
            hygiene.reset_test_permissions(legacy)
        self.assertEqual(command.call_args_list, [
            call(["tccutil", "reset", "All", "dev.ht999t.inputmethod.test"], capture_output=True),
            call(["tccutil", "reset", "All", legacy_id], capture_output=True),
        ])

    def test_frontend_cleanup_checks_shared_helper_session_and_accepts_legacy_identity(self):
        app = self.root / "HT999/HaoGouInput.app"
        directory = self.root / "synthetic-home/Library/Application Support/HT999"
        source = "dev.ht999t.inputmethod.test.pinyin"
        session = {"namespace": "HT999", "source": source, "app": app,
                   "profile": directory / "InputMethod/HT999PY"}
        helper = self.program(app / "Contents/Helpers/HaoGouGuardFrontend.app", "dev.ht999t.guardfrontend")
        self.assertEqual(hygiene.frontend_cleanup_apps(session), [helper])

        path = helper / "Contents/Info.plist"
        info = build_input_source_guard.frontend_helper_identity("HT999", directory / "guard-frontend", source)
        path.write_bytes(plistlib.dumps(info))
        self.assertEqual(hygiene.frontend_cleanup_apps(session), [helper])
        with patch.object(hygiene.subprocess, "run", return_value=types.SimpleNamespace(returncode=0)) as command:
            for candidate in hygiene.frontend_cleanup_apps(session):
                hygiene.reset_test_permissions(candidate)
                hygiene.unregister_test_application(candidate)
        command.assert_called_once_with([str(hygiene.LSREGISTER), "-u", str(helper)], capture_output=True)

        for field in ("HaoGouFrontendNamespace", "HaoGouFrontendDirectory", "HaoGouGuardTargetSource"):
            with self.subTest(field=field):
                path.write_bytes(plistlib.dumps(dict(info, **{field: "wrong session"})))
                with self.assertRaisesRegex(RuntimeError, "cleanup identity differs"):
                    hygiene.frontend_cleanup_apps(session)

    def test_failed_unregister_retains_registered_application(self):
        app = self.program(self.root / "Preflight.app", "dev.ht999t.guardfrontend")
        for state in ['{"registered_here":true,"query_status":0}', '{"registered_here":false,"query_status":-1}']:
            with patch.object(hygiene.subprocess, "run", return_value=types.SimpleNamespace(returncode=1)), \
                 patch.object(hygiene.subprocess, "check_output", return_value=state):
                with self.assertRaises(RuntimeError):
                    hygiene.unregister_test_application(app)
            self.assertTrue(app.exists())

    def test_selected_old_test_source_is_not_a_cleanup_candidate(self):
        home, _ = self.sessions()
        with patch.object(hygiene, "PRIVATE", self.private), patch.object(Path, "home", return_value=home), patch.object(hygiene, "sources", return_value={"current_source":"dev.ht700t.inputmethod.pinyin", "test_sources":[]}), patch.object(hygiene, "processes", return_value=[]):
            self.assertFalse(hygiene.plan()[0])

    def test_live_owner_prevents_old_session_cleanup(self):
        home, rows = self.sessions()
        marker = rows[0][0] / "session.json"
        data = json.loads(marker.read_text())
        data["owner_pid"] = os.getpid()
        marker.write_text(json.dumps(data))
        os.utime(marker, (700, 700))
        with patch.object(hygiene, "PRIVATE", self.private), patch.object(Path, "home", return_value=home), patch.object(hygiene, "sources", return_value={"current_source":"production", "test_sources":[]}), patch.object(hygiene, "processes", return_value=[]):
            self.assertFalse(hygiene.plan()[0])

    def test_retired_group_without_rollback_still_tracks_parked_resources(self):
        import app_update
        old = self.transaction("1000000000000000000", True)
        parked = old.parent / "parked-Contents"
        (old / "Contents").rename(parked)
        old.rmdir()
        latest = self.transaction("2000000000000000000", True, "installation-updates")
        installed = self.program(self.root / "installed.app", "dev.sgoff.inputmethod.sogou")
        descriptor = latest.parent / "result.json"
        record = json.loads(descriptor.read_text())
        record["installed_program_hashes"] = retention.inventory(installed)
        descriptor.write_text(json.dumps(record))
        with patch.object(Path, "home", return_value=self.root / "empty-home"), patch.object(retention.project, "INSTALL", installed), patch.object(app_update, "verify_app"), patch.object(retention, "verify_program", side_effect=self.verify_synthetic):
            result = retention.plan()
        self.assertEqual([item["path"] for item in result["candidates"]], [str(parked)])
        self.assertEqual([item["path"] for item in result["retained"]], [str(latest)])


if __name__ == "__main__":
    unittest.main()
