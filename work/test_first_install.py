import json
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
        scratch = tempfile.TemporaryDirectory(prefix="haogou-installer-tests-")
        cls.addClassCleanup(scratch.cleanup)
        cls.workspace = Path(scratch.name).resolve()
        cls.tool = cls.workspace / "tool"
        first_install.compile_tool(cls.tool)
        cls.package = project.ROOT.parent / "outputs" / ("HaoGouInput-" + project.CONFIG["version"] + "-arm64.pkg")
        cls.expanded = cls.workspace / "expanded"
        subprocess.run(["/usr/sbin/pkgutil", "--expand-full", str(cls.package), str(cls.expanded)], check=True)
        cls.component = next(cls.expanded.rglob("PackageInfo")).parent

    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="fixture 中文 '-", dir=self.workspace))
        (self.root / ".haogou-installer-test").touch()
        self.system_version = self.root / "System/Library/CoreServices/SystemVersion.plist"
        self.system_version.parent.mkdir(parents=True)
        self.write_system_version("27.0")
        self.app = self.root / first_install.INSTALL_RELATIVE
        (self.app / "Contents").mkdir(parents=True)
        self.write_identity(project.CONFIG["bundle_identifier"])
        self.home = self.root / "home"
        self.data = self.home / "Library/Application Support/HaoGouInput"
        self.data.mkdir(parents=True)
        (self.data / "synthetic-dictionary.txt").write_text("synthetic fixture\n")

    def write_identity(self, identity):
        (self.app / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": identity}))

    def write_system_version(self, version):
        self.system_version.write_bytes(plistlib.dumps({"ProductVersion": version}))

    def invoke(self, *arguments, success=True):
        result = subprocess.run([str(self.tool), *map(str, arguments)], capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)
        return result

    def test_preflight_refuses_existing_app_with_manual_steps(self):
        result = self.invoke("preflight", self.root, success=False)
        self.assertIn("SGOffInput.app 移到废纸篓", result.stderr)
        self.app.rename(self.app.with_name("parked.app"))
        self.invoke("preflight", self.root)

    def test_preflight_refuses_redirected_app_parent(self):
        self.app.rename(self.app.with_name("parked.app"))
        library = self.root / "Library"
        parked = self.root / "parked-library"
        library.rename(parked)
        library.symlink_to(parked)
        self.invoke("preflight", self.root, success=False)

    def test_invalid_arguments_refused(self):
        self.invoke("uninstall", "--test-root", self.root, success=False)
        self.invoke("preflight", success=False)
        self.invoke("unknown", success=False)

    def test_packaged_preinstall_refuses_existing_and_accepts_absent(self):
        script = self.component / "Scripts/preinstall"
        rejected = subprocess.run([str(script), "package.pkg", "/", str(self.root)], capture_output=True)
        self.assertNotEqual(rejected.returncode, 0)
        self.app.rename(self.app.with_name("parked.app"))
        accepted = subprocess.run([str(script), "package.pkg", "/", str(self.root)], capture_output=True)
        self.assertEqual(accepted.returncode, 0, accepted.stderr)
        self.assertFalse(self.app.exists())
        self.assertTrue(self.data.exists())

    def test_packaged_preinstall_rejects_macos_below_27(self):
        script = self.component / "Scripts/preinstall"
        self.app.rename(self.app.with_name("parked.app"))
        for version in ("13.7", "26.99.99", "27.0", "27.2.1", "28.0"):
            with self.subTest(version=version):
                self.write_system_version(version)
                result = subprocess.run([str(script), "package.pkg", "/", str(self.root)], capture_output=True, text=True)
                supported = int(version.split(".")[0]) >= 27
                self.assertEqual(result.returncode == 0, supported, result.stdout + result.stderr)
                if not supported:
                    self.assertIn("需要 macOS 27.0", result.stderr)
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
        versions = dist.findall("volume-check/allowed-os-versions/os-version")
        self.assertEqual([version.attrib for version in versions], [{"min": "27.0"}])
        welcome = next(self.expanded.rglob(dist.find("welcome").get("file")))
        self.assertIn("macOS 27 或更新版本", welcome.read_text())
        app = self.component / "Payload" / first_install.INSTALL_RELATIVE
        for bundle in (app, project.settings_bundle(app)):
            info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
            self.assertEqual(info["LSMinimumSystemVersion"], "27.0")
        report_path = self.package.with_name(self.package.stem + "-首次安装检查.json")
        report = json.loads(report_path.read_text())
        self.assertEqual(report["package_sha256"], release.digest(self.package))
        self.assertEqual(report["level"], "L1")
        self.assertEqual(report["installer_sources"], {name: release.digest(project.ROOT / name)
                                                       for name in ("first_install.py", "first_install_tool.swift")})


if __name__ == "__main__":
    unittest.main()
