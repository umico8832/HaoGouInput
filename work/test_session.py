import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import subprocess
import time

import lief
import project
import build_settings_ui


def sign(path):
    subprocess.run(["codesign", "--force", "--sign", "-", "--options", "0", "--timestamp=none", str(path)], check=True, capture_output=True)


def stop_process(process):
    if process.poll() is None:
        try:os.killpg(process.pid,signal.SIGTERM)
        except ProcessLookupError:pass
    try:process.wait(5)
    except subprocess.TimeoutExpired:
        try:os.killpg(process.pid,signal.SIGKILL)
        except ProcessLookupError:pass
        process.wait()


class TestSession:
    def __init__(self, foreground=False):
        home = Path.home() / "Library/Application Support"
        self.namespace = next("HT" + str(i).zfill(3) for i in range(1, 1000)
                              if not (home / ("HT" + str(i).zfill(3))).exists()
                              and not (project.ROOT / "private" / ("HT" + str(i).zfill(3))).exists())
        # The native engine returned no candidates from deeply nested test bundles.
        self.root = project.ROOT / "private" / self.namespace
        self.prefix = "dev." + self.namespace.lower() + "t"
        self.legacy_prefix = "dev." + self.namespace.lower()
        # 冻结对接库仍使用旧测试标识；只有系统前台登记需要新的完整输入法标识。
        self.bundle_id = self.prefix + (".inputmethod.test" if foreground else ".inputmethod")
        self.source_id = self.bundle_id + ".pinyin"
        self.settings_id = self.prefix + ".preferences"
        self.connection = self.namespace + "_IME_Connection"
        self.profile = home / self.namespace / "InputMethod" / (self.namespace + "PY")
        self.app = self.root / "HaoGouInput.app"
        self.settings = self.app / "Contents/HaoGouSettings.app"
        self.foreground = foreground

    @classmethod
    def load(cls, directory):
        if Path(directory).is_symlink():raise ValueError("Test session root must not redirect through a link")
        root = Path(directory).resolve()
        if root.parent != (project.ROOT / "private").resolve():
            raise ValueError("Test session must be inside the project private directory")
        if (root/"session.json").is_symlink():raise ValueError("Test descriptor must not redirect through a link")
        descriptor = json.loads((root / "session.json").read_text())
        if descriptor.get("archived"):raise ValueError("Test payload was archived; prepare a new session. Verification reports remain available.")
        if not descriptor.get("ready"): raise ValueError("Test session preparation was not completed")
        namespace = descriptor["namespace"]
        if not re.fullmatch(r"HT\d{3}", namespace): raise ValueError("Invalid test namespace")
        session = object.__new__(cls)
        session.root, session.namespace = root, namespace
        session.prefix, session.legacy_prefix = "dev." + namespace.lower() + "t", "dev." + namespace.lower()
        suffix = ".inputmethod.test" if descriptor.get("identity_schema") == 2 else ".inputmethod"
        session.bundle_id, session.settings_id = session.prefix + suffix, session.prefix + ".preferences"
        session.source_id, session.connection = session.bundle_id + ".pinyin", namespace + "_IME_Connection"
        session.profile = Path.home() / "Library/Application Support" / namespace / "InputMethod" / (namespace + "PY")
        session.app, session.settings = root / "HaoGouInput.app", root / "HaoGouInput.app/Contents/HaoGouSettings.app"
        session.foreground = bool(descriptor["foreground"])
        if descriptor["app"] != str(session.app) or descriptor["profile"] != str(session.profile) or descriptor["source_id"] != session.source_id or descriptor["connection"] != session.connection:
            raise ValueError("Test session identity differs from its declared paths")
        if session.profile.resolve() != session.profile or session.app.resolve() != session.app:
            raise ValueError("Test session paths must not redirect through compatibility links")
        session.validate()
        return session

    def validate(self):
        info=plistlib.loads((self.app/"Contents/Info.plist").read_bytes())
        settings=plistlib.loads((self.settings/"Contents/Info.plist").read_bytes())
        modes=info.get("ComponentInputModeDict",{}).get("tsInputModeListKey",{})
        if info.get("CFBundleIdentifier")!=self.bundle_id or settings.get("CFBundleIdentifier")!=self.settings_id or info.get("InputMethodConnectionName")!=self.connection or set(modes)!={self.source_id}:
            raise ValueError("Test bundle contains a non-isolated registration identity")
        helper=self.app/"Contents/Helpers/HaoGouInputGuard.app/Contents/Info.plist"
        if helper.is_file():
            metadata=plistlib.loads(helper.read_bytes())
            if metadata.get("CFBundleIdentifier")!=self.prefix+".inputguard" or metadata.get("HaoGouGuardTargetSource")!=self.source_id:
                raise ValueError("Test helper contains a non-isolated identity")
        backup=self.app/"Contents/Helpers/HaoGouBackup.app/Contents/Info.plist"
        if backup.is_file():
            metadata=plistlib.loads(backup.read_bytes())
            if metadata.get("CFBundleIdentifier")!=self.prefix+".backup" or metadata.get("HaoGouBackupSource")!=self.source_id:
                raise ValueError("Test backup helper contains a non-isolated identity")
        if self.profile.resolve()!=self.profile or self.app.resolve()!=self.app:
            raise ValueError("Test bundle or profile redirects outside its declared paths")

    def lease(self):
        path=self.root/"session.json"
        if path.is_symlink():raise ValueError("Test descriptor must not redirect through a link")
        data=json.loads(path.read_text())
        if data.get("isolation_schema",0)<2 or data.get("native_temp_home")!=str(self.root/"native-home"):
            raise ValueError("Prepare a new test session with native temporary storage isolation before launching")
        data["owner_pid"]=os.getpid()
        path.write_text(json.dumps(data,ensure_ascii=False,indent=2)+"\n")
        # 系统单独启动的测试辅助程序读不了文稿里的会话目录，在会话数据根目录放一份描述副本。
        mirror=self.data_root/"test-session.json"
        if self.data_root.is_symlink() or mirror.is_symlink():raise ValueError("Test data root must not redirect through a link")
        if self.data_root.is_dir():mirror.write_text(json.dumps(data,ensure_ascii=False,indent=2)+"\n")

    @property
    def data_root(self):
        return self.profile.parent.parent

    def patch(self, path):
        owner = lief.MachO.parse(str(path))
        binary = next(b for b in owner if str(b.header.cpu_type).endswith("ARM64"))
        section = binary.get_section("__cstring")
        original_strings = bytes(section.content)
        native = bytearray(path.read_bytes())
        cursor = 0
        for value in original_strings.split(b"\0"):
            new = value.replace(b"dev.sgoff", self.legacy_prefix.encode()).replace(b"dev.haogou", self.prefix.encode())
            new = new.replace(b"/SGOff/", b"/" + self.namespace.encode() + b"/").replace(b"/SGOffPY", b"/" + self.namespace.encode() + b"PY")
            new = new.replace(b"gSGOffNotify", b"g" + self.namespace.encode() + b"Notify").replace(b"kSGOffNotify", b"k" + self.namespace.encode() + b"Notify")
            if value == b"SGOff": new = self.namespace.encode()
            if value == b"SGOffPY": new = self.namespace.encode() + b"PY"
            if value == project.CONFIG["connection_name"].encode(): new = self.connection.encode()
            if value == b"dev.sgoff.inputmethod.sogou": new = self.bundle_id.encode()
            if value == b"dev.sgoff.inputmethod.sogou.pinyin": new = self.source_id.encode()
            if new != value:
                project.rewrite_short_cstring(native, binary, section.offset + cursor, value, new)
            cursor += len(value) + 1
        path.write_bytes(native)

    def compile_shim(self, destination, preferences=False):
        sources = ["offline_compatibility.mm", "statistics_storage.mm", "offline_network.mm", "dictionary_save_guard.mm", "dictionary_import.mm", "local_settings.mm", "input_source_guard_client.mm" if preferences else "input_source_guard_input.mm", "test_isolation.mm"]
        if preferences: sources += ["ui_helpers.mm", "preferences_customization.mm", "statistics_heatmap.mm", "settings_ui_bridge.mm"]
        command = ["xcrun", "clang++", "-arch", "arm64", "-mmacosx-version-min=" + project.CONFIG["minimum_macos"], "-std=c++17", "-fobjc-arc", "-dynamiclib", "-DHAOGOU_TEST_SANDBOX=1", "-DHAOGOU_SAVE_GUARD_TEST=1", "-include", str(self.root / "runtime.h")]
        if preferences: command.append("-DSG_OFF_PREFERENCES=1")
        if not preferences:
            command += ["-Wl,-needed_library," + str(self.app / "Contents/Frameworks/HaoGouCoreBridge.dylib"), "-Wl,-rpath,@loader_path"]
        command += ["-framework", "Foundation", "-framework", "AppKit", "-framework", "Carbon", "-install_name", "@rpath/" + destination.name]
        command += [str(project.ROOT / name) for name in sources] + ["-o", str(destination)]
        result=subprocess.run(command,capture_output=True,text=True)
        if result.returncode:
            (self.root/"build-errors.txt").write_text(result.stderr)
            raise RuntimeError("Test compatibility library compilation failed; diagnostic saved in its private session")
        self.patch(destination)
        sign(destination)
        if preferences:
            build_settings_ui.build(destination.parent)

    def prepare(self, source=None, bridge=None):
        source = Path(source) if source is not None else project.APP
        if source != project.APP:
            if source.name not in {project.APP.name, "HaoGouInput.app"} or (project.ROOT / "private").resolve() not in source.resolve().parents:
                raise ValueError("Comparison source must be a private HaoGou program snapshot")
            info = plistlib.loads((source / "Contents/Info.plist").read_bytes())
            if info.get("CFBundleIdentifier") not in {project.CONFIG["bundle_identifier"], "dev.haogou.inputmethod"}:
                raise ValueError("Comparison source has an unexpected application identity")
        if self.root.exists() or self.profile.parent.parent.exists():
            raise RuntimeError("Test session target already exists")
        self.root.mkdir(parents=True, mode=0o700)
        native_temp_home = self.root / "native-home"
        native_temp_home.mkdir(mode=0o700)
        self.profile.parent.parent.mkdir(mode=0o700)
        self.profile.mkdir(parents=True)
        if self.profile.resolve() != self.profile:
            raise RuntimeError("Test profile must not use a compatibility symlink")
        subprocess.run(["codesign", "--verify", "--deep", "--strict", str(source)], check=True)
        subprocess.run(["ditto", str(source), str(self.app)], check=True)
        source_settings = project.settings_bundle(self.app)
        if source_settings != self.settings:
            source_settings.rename(self.settings)
        for bundle, name in [(self.app, "HaoGouInput"), (self.settings, "HaoGouSettings")]:
            current_executable = project.executable(bundle)
            expected_executable = bundle / "Contents/MacOS" / name
            if current_executable != expected_executable:
                current_executable.rename(expected_executable)
            metadata_path = bundle / "Contents/Info.plist"
            metadata = plistlib.loads(metadata_path.read_bytes())
            metadata["CFBundleExecutable"] = name
            metadata_path.write_bytes(plistlib.dumps(metadata, sort_keys=False))
        fixture = self.root / "protected-fixture"
        fixture.mkdir()
        canary = fixture / "permission-canary"
        canary.write_text("isolation fixture\n")
        home = Path.home()
        production_apps = [Path("/Library/Input Methods/SogouInput.app"), Path("/Library/Input Methods/SGOffInput.app"), home / "Library/Input Methods/HaoGouInput.app"]
        production_data = [home / "Library/Application Support" / name for name in ["Sogou", "SGOff", "HaoGouInput", "com.sogou.inputmethod.sogou"]]
        probes = [canary]
        production_preferences = home / "Library/Application Support/HaoGouInput/InputMethod/HaoGouPY/UserPreferences.plist"
        if production_preferences.is_file(): probes.append(production_preferences)
        descriptor = {
            "identity_schema": 2 if self.foreground else 1,
            "namespace": self.namespace, "bundle_identifiers": [self.bundle_id, self.settings_id],
            "source_id": self.source_id, "connection": self.connection, "profile": str(self.profile),
            "app": str(self.app), "foreground": self.foreground,"ready":False,
            "owner_pid":os.getpid(),
            "native_temp_home":str(native_temp_home),
            "isolation_schema":2,
            "protected_paths": list(map(str, production_apps + production_data + [fixture])),
            "production_apps": list(map(str, production_apps)), "probe_paths": list(map(str, probes)),
        }
        (self.root / "session.json").write_text(json.dumps(descriptor, ensure_ascii=False, indent=2) + "\n")
        fields = {
            "HAOGOU_INPUT_SOURCE": self.source_id, "HAOGOU_SETTINGS_BUNDLE": "HaoGouSettings.app",
            "HAOGOU_SETTINGS_IDENTIFIER": self.settings_id, "HAOGOU_DISPLAY_NAME": "好狗开发测试",
        }
        header = ["#define " + k + " @" + json.dumps(v, ensure_ascii=False) for k, v in fields.items()]
        header += ["#define HAOGOU_TEST_ROOT " + json.dumps(str(self.root)), "#define HAOGOU_TEST_NAMESPACE " + json.dumps(self.namespace)]
        (self.root / "runtime.h").write_text("\n".join(header) + "\n")
        for bundle, identifier in [(self.app, self.bundle_id), (self.settings, self.settings_id)]:
            info = bundle / "Contents/Info.plist"
            data = plistlib.loads(info.read_bytes())
            data["CFBundleIdentifier"] = identifier
            data["CFBundleDisplayName"] = "好狗开发测试 " + self.namespace
            data["CFBundleName"] = "好狗开发测试 " + self.namespace
            if bundle == self.app:
                modes = data["ComponentInputModeDict"]["tsInputModeListKey"]
                if len(modes) != 1: raise ValueError("Expected one source mode before test isolation")
                mode = next(iter(modes.values()))
                mode["TISInputSourceID"] = self.source_id
                data["ComponentInputModeDict"]["tsInputModeListKey"] = {self.source_id: mode}
                data["ComponentInputModeDict"]["tsVisibleInputModeOrderedArrayKey"] = [self.source_id]
                data["InputMethodConnectionName"] = self.connection
            info.write_bytes(plistlib.dumps(data, sort_keys=False))
            for strings in (bundle/"Contents/Resources").glob("*.lproj/InfoPlist.strings"):
                localized=json.loads(subprocess.check_output(["plutil","-convert","json","-o","-",str(strings)],text=True))
                localized.update(CFBundleName=data["CFBundleName"],CFBundleDisplayName=data["CFBundleDisplayName"])
                strings.write_bytes(plistlib.dumps(localized))
        self.patch(self.app / "Contents/MacOS/HaoGouInput")
        self.patch(self.settings / "Contents/MacOS/HaoGouSettings")
        helper=self.app/"Contents/Helpers/HaoGouInputGuard.app"
        if helper.is_dir():
            info=helper/"Contents/Info.plist"
            data=plistlib.loads(info.read_bytes())
            data.update(CFBundleIdentifier=self.prefix+".inputguard",HaoGouDevelopmentWorkDirectory=str(project.ROOT),HaoGouGuardTargetSource=self.source_id,HaoGouGuardValidated=False)
            info.write_bytes(plistlib.dumps(data))
            sign(helper)
        backup=self.app/"Contents/Helpers/HaoGouBackup.app"
        if backup.is_dir():
            import build_backup
            build_backup.compile_app(backup,self.source_id,session=self)
        from run_core_adapter_tests import build_bridge
        target_bridge=self.app / "Contents/Frameworks/HaoGouCoreBridge.dylib"
        if bridge is None:
            build_bridge(target_bridge)
        else:
            shutil.copy2(bridge,target_bridge)
            sign(target_bridge)
        self.compile_shim(self.app / "Contents/Frameworks/HaoGou.dylib")
        self.compile_shim(self.settings / "Contents/Frameworks/HaoGouPrefs.dylib", preferences=True)
        sign(self.settings)
        sign(self.app)
        subprocess.run(["codesign", "--verify", "--deep", "--strict", str(self.app)], check=True)
        values = {"keyEnableContactFunction": "1", "keyEnablePhoneCandidate": "1", "keyHasContactAuthorization": "1"}
        (self.profile / "UserPreferences.plist").write_bytes(plistlib.dumps(values))
        self.validate()
        descriptor["ready"]=True
        (self.root/"session.json").write_text(json.dumps(descriptor,ensure_ascii=False,indent=2)+"\n")
        return self

    def compile_probe(self, name, sources, preferences=False, libraries=()):
        shim = (self.settings if preferences else self.app) / "Contents/Frameworks" / ("HaoGouPrefs.dylib" if preferences else "HaoGou.dylib")
        output = self.root / name
        extra = [flag for library in libraries for flag in ["-Wl,-needed_library," + str(library), "-Wl,-rpath," + str(Path(library).parent)]]
        subprocess.run(["xcrun", "clang++", "-arch", "arm64", "-std=c++17", "-fobjc-arc", "-dynamiclib", "-framework", "Foundation", "-framework", "AppKit", "-framework", "AddressBook", "-Wl,-needed_library," + str(shim), "-Wl,-rpath," + str(shim.parent), *extra, *[str(project.ROOT / s) for s in sources], "-o", str(output)], check=True, capture_output=True)
        sign(output)
        return output

    def launch(self, reports, probe=None, preferences=False, environment=None, ready=None, arguments=None, timeout=25):
        self.lease()
        executable = (self.settings if preferences else self.app) / "Contents/MacOS" / ("HaoGouSettings" if preferences else "HaoGouInput")
        env = os.environ.copy()
        if probe: env["DYLD_INSERT_LIBRARIES"] = str(probe)
        env.update(environment or {})
        args = [str(executable)] + (arguments if arguments is not None else (["-SGPreferences", "-1"] if preferences else []))
        with (self.root / ("runtime-" + str(time.time_ns()) + ".log")).open("wb") as log:
            process = subprocess.Popen(args, env=env, cwd=executable.parent, stdout=log, stderr=log, start_new_session=True)
            try:
                deadline = time.monotonic() + timeout
                while time.monotonic() < deadline:
                    if process.poll() is not None:
                        raise RuntimeError("Test process exited before reports: " + str(process.returncode))
                    if all(Path(p).exists() for p in reports):
                        values = [json.loads(Path(p).read_text()) for p in reports]
                        if ready is None or ready(values): return values
                    time.sleep(0.2)
                raise RuntimeError("Test process timed out")
            finally:
                stop_process(process)

    def check_isolation(self):
        probe = self.compile_probe("guard-probe.dylib", ["test_guard_probe.mm"])
        report = self.root / "isolation.json"
        result = self.launch([report], probe=probe, environment={"HAOGOU_GUARD_REPORT": str(report)})[0]
        if not result.get("passed"): raise RuntimeError("Test isolation checks failed")
        return result
