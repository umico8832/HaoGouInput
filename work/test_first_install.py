import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET

import first_install
import project
import release


class FirstInstallTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.workspace = Path(tempfile.mkdtemp(prefix="haogou-installer-tests-")).resolve()
        cls.tool = cls.workspace / "tool"
        first_install.compile_tool(cls.tool)
        cls.uninstaller = project.ROOT.parent / "outputs/卸载好狗输入法.command"
        cls.package = project.ROOT.parent / "outputs" / ("HaoGouInput-" + project.CONFIG["version"] + "-arm64.pkg")
        cls.expanded = cls.workspace / "expanded"
        subprocess.run(["/usr/sbin/pkgutil", "--expand-full", str(cls.package), str(cls.expanded)], check=True)
        cls.component = next(cls.expanded.rglob("PackageInfo")).parent

    @classmethod
    def tearDownClass(cls):
        first_install.trash(cls.workspace)

    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="fixture 中文 '-", dir=self.workspace))
        (self.root / ".haogou-installer-test").touch()
        self.app = self.root / first_install.INSTALL_RELATIVE
        (self.app / "Contents").mkdir(parents=True)
        self.write_identity(project.CONFIG["bundle_identifier"])
        self.home = self.root / "home"
        self.data = self.home / "Library/Application Support/HaoGouInput"
        self.data.mkdir(parents=True)
        (self.data / "synthetic-dictionary.txt").write_text("synthetic fixture\n")
        self.alias = self.data.parent / "SGOff"
        self.alias.symlink_to("HaoGouInput")
        self.preference = self.home / "Library/Preferences/dev.sgoff.inputmethod.sogou.plist"
        self.preference.parent.mkdir(parents=True)
        self.preference.write_bytes(b"synthetic preferences")
        self.unrelated = self.data.parent / "Sogou"
        self.unrelated.mkdir()
        (self.unrelated / "keep").write_bytes(b"unrelated fixture")

    def write_identity(self, identity):
        (self.app / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": identity}))

    def invoke(self, *arguments, success=True):
        result = subprocess.run([str(self.tool), *map(str, arguments)], capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)
        return result

    def uninstall(self, *arguments, success=True):
        return self.invoke("uninstall", "--test-root", self.root, *arguments, success=success)

    def test_default_preserves_all_data_and_alias(self):
        original = release.build_inventory(self.data)
        self.uninstall()
        self.assertFalse(self.app.exists())
        self.assertEqual(release.build_inventory(self.data), original)
        self.assertEqual(os.readlink(self.alias), "HaoGouInput")
        self.assertEqual(self.preference.read_bytes(), b"synthetic preferences")
        self.assertEqual((self.unrelated / "keep").read_bytes(), b"unrelated fixture")
        self.assertEqual(len(list((self.home / ".Trash").iterdir())), 1)
        self.uninstall()
        self.assertEqual(release.build_inventory(self.data), original)

    def test_opt_in_moves_data_to_trash(self):
        self.uninstall("--trash-data")
        self.assertFalse(self.app.exists())
        self.assertFalse(self.data.exists())
        self.assertFalse(self.alias.is_symlink())
        self.assertFalse(self.preference.exists())
        trashed = list((self.home / ".Trash").iterdir())
        self.assertEqual(len(trashed), 4)
        directory = next(path for path in trashed if path.name.endswith("-HaoGouInput"))
        self.assertEqual((directory / "synthetic-dictionary.txt").read_text(), "synthetic fixture\n")
        self.assertEqual((self.unrelated / "keep").read_bytes(), b"unrelated fixture")
        self.uninstall("--trash-data")

    def test_foreign_app_refused_before_changes(self):
        self.write_identity("example.unrelated")
        self.uninstall("--trash-data", success=False)
        self.assertTrue(self.app.exists())
        self.assertTrue(self.data.exists())
        self.assertFalse((self.home / ".Trash").exists())

    def test_redirected_app_parent_refused(self):
        library = self.root / "Library"
        parked = self.root / "parked-library"
        library.rename(parked)
        library.symlink_to(parked)
        self.uninstall(success=False)
        self.assertTrue(self.app.exists())
        self.assertTrue(self.data.exists())

    def test_foreign_compatibility_alias_refused_on_purge(self):
        self.alias.rename(self.alias.with_name("saved-alias"))
        self.alias.symlink_to("Sogou")
        self.uninstall("--trash-data", success=False)
        self.assertTrue(self.app.exists())
        self.assertTrue(self.data.exists())
        self.assertTrue(self.unrelated.exists())

    def test_redirected_data_parent_refused_on_purge(self):
        support = self.data.parent
        parked = self.home / "parked-support"
        support.rename(parked)
        support.symlink_to(parked)
        self.uninstall("--trash-data", success=False)
        self.assertTrue(self.app.exists())
        self.assertTrue(self.data.exists())

    def test_invalid_arguments_and_missing_marker_refused(self):
        self.uninstall("--unknown", success=False)
        (self.root / ".haogou-installer-test").rename(self.root / "saved-marker")
        self.uninstall(success=False)
        self.assertTrue(self.app.exists())
        self.invoke("uninstall", "--test-root", "/", success=False)

    def test_standalone_script_on_synthetic_root(self):
        result = subprocess.run([str(self.uninstaller), "--test-root", str(self.root)], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(self.app.exists())
        self.assertTrue(self.data.exists())
        self.assertTrue(self.alias.is_symlink())
        self.assertNotIn("临时工具保留", result.stderr)

    def test_standalone_script_forwards_opt_in(self):
        result = subprocess.run([str(self.uninstaller), "--test-root", str(self.root), "--trash-data"], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(self.data.exists())
        self.assertFalse(self.alias.is_symlink())
        self.assertEqual((self.unrelated / "keep").read_bytes(), b"unrelated fixture")

    def test_packaged_preinstall_refuses_existing_and_accepts_absent(self):
        script = self.component / "Scripts/preinstall"
        rejected = subprocess.run([str(script), "package.pkg", "/", str(self.root)], capture_output=True)
        self.assertNotEqual(rejected.returncode, 0)
        self.app.rename(self.app.with_name("parked.app"))
        accepted = subprocess.run([str(script), "package.pkg", "/", str(self.root)], capture_output=True)
        self.assertEqual(accepted.returncode, 0, accepted.stderr)
        self.assertFalse(self.app.exists())
        self.assertTrue(self.data.exists())

    def test_packaged_postinstall_only_checks_synthetic_payload(self):
        script = self.component / "Scripts/postinstall"
        accepted = subprocess.run([str(script), "package.pkg", "/", str(self.root)], capture_output=True, text=True)
        self.assertEqual(accepted.returncode, 0, accepted.stderr)
        self.assertIn("跳过系统登记", accepted.stdout)
        self.write_identity("example.unrelated")
        rejected = subprocess.run([str(script), "package.pkg", "/", str(self.root)], capture_output=True)
        self.assertNotEqual(rejected.returncode, 0)

    def test_package_payload_scripts_permissions_and_relocation(self):
        expected_hashes, expected_metadata = release.build_inventory(project.APP)
        for item in expected_metadata.values():
            if item["kind"] != "symlink":
                item["mode"] = 0o755 if item["kind"] == "directory" or item["mode"] & 0o111 else 0o644
        inspection = self.root / "inspection"
        inspection.mkdir()
        packaged_tool = self.component / "Scripts/installer-tool"
        result = first_install.inspect_package(self.package, inspection, (expected_hashes, expected_metadata), packaged_tool)
        self.assertTrue(result["root_wheel_ownership"])
        info = ET.parse(self.component / "PackageInfo").getroot()
        self.assertEqual(info.get("relocatable"), "false")
        self.assertEqual(len(info.findall("relocate/*")), 0)
        dist = ET.parse(self.expanded / "Distribution").getroot()
        self.assertEqual(dist.find("options").get("hostArchitectures"), "arm64")
        self.assertEqual(dist.find("domains").get("enable_currentUserHome"), "false")
        self.assertEqual(dist.find("volume-check/allowed-os-versions/os-version").get("min"), project.CONFIG["minimum_macos"])
        report_path = self.package.with_name(self.package.stem + "-首次安装检查.json")
        report = json.loads(report_path.read_text())
        self.assertEqual(report["package_sha256"], release.digest(self.package))
        self.assertEqual(report["level"], "L1")
        self.assertEqual(report["uninstaller_sha256"], release.digest(self.uninstaller))
        self.assertEqual(report["installer_sources"], {name: release.digest(project.ROOT / name) for name in ("first_install.py", "first_install_tool.swift")})


if __name__ == "__main__":
    unittest.main()
