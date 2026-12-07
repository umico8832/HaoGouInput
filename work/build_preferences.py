import argparse
import hashlib
import json
import pathlib
import plistlib
import re
import shutil
import struct
import subprocess
import os
import signal
import time

import lief
import build_offline
import project
import core_integrity
import component_policy
import device_grade_policy
import native_network_policy
import build_settings_ui

ROOT = pathlib.Path(__file__).resolve().parent
SOURCE = ROOT / "private/backup-6.25.1.11973/SogouInput.app/Contents/SogouPreference.app"
RET = bytes.fromhex("c0035fd6")
FALSE = bytes.fromhex("000080d2c0035fd6")

EXTRA_DISABLE = {
    "-[SGAuthentication authToken]",
    "-[SGBaseWebWindowController loadURL:]",
    "-[SGAccountWebWindowController loadURL:]",
    "-[SGUserLoginWindowController backHomePageAction]",
    "-[SGUserLoginWindowController showThirdLoginViewWithType:]",
    "-[SGUserViewController loadUserHeadImage]",
    "+[SGPreferenceDataManager downloadSkinFileWithWithUrl:progress:complete:]",
    "+[SGPreferenceDataManager sendPingbackOfSkinChangeWithNewSkinId:newSkinName:newSkinType:newSkinCreateTime:newAddedType:newSkinChannel:oldSkinId:]",
    "+[SGPreferenceDataManager sendPingbackOfDownloadSkinId:skinName:createTime:status:]",
    "+[SGPreferenceDataManager loadAggressiveImagesDataForKeyword:type:page:success:failure:]",
    "+[SGPreferenceDataManager downloadImageWithUrl:complete:]",
    "+[SGPreferenceDataManager uploadFeedbackFileWithPath:complete:]",
    "-[SGPreferenceController openDeviceWebController:]",
    "-[SogouPreferenceAppDelegate loadLogoutXib:]",
    "-[SogouPreferenceAppDelegate switchUser]",
    "-[SGAdvanceSet setCloudStatusState:]",
    "-[SGAdvanceSet setVersionUpdateNotice:]",
    "-[SGAdvanceSet skinRecommendNotice:]",
    "-[SGAdvanceSet setContactAllFunction:]",
    "-[SGAdvanceSet setEnableContactPhone:]",
    "-[SGAdvanceSet enableContanctPhone:]",
    "-[SGAdvanceSet setContactAuthorization:]",
    "-[SGAdvanceSet accessContanceHelpInfo:]",
    "-[SGFacadeSet moreSkin:]",
    "-[SGFacadeSet addSkin]",
    "-[SGFacadeSet randomSkinChangeAction:]",
    "-[SGFacadeSet sendChangeSkinPingBack:toSkinPath:skinId:skinType:]",
    "-[SGUserViewController loginBtnClick:]",
    "-[SGUserViewController syncBtnClick:]",
    "-[SGUserViewController inputLoginBtnClick:]",
    "-[SGUserViewController accountManageViewClicked:]",
    "-[SGUserViewController startSyncAllUserData]",
    "-[SGUserViewController synchronizeUserName]",
}

def method_types():
    name, typ, result = "", "", {}
    for line in (ROOT / "preferences-objc.txt").read_text().splitlines():
        m = re.match(r"\s+name\s+0x[0-9a-f]+(?:\s+\(0x[0-9a-f]+\))?\s+(.*)", line)
        if m: name = m[1]
        m = re.match(r"\s+types\s+0x[0-9a-f]+(?:\s+\(0x[0-9a-f]+\))?\s+(.*)", line)
        if m: typ = m[1]
        m = re.match(r"\s+imp\s+(0x[0-9a-f]+)(?:\s+\((0x[0-9a-f]+)\))?", line)
        if m: result[int(m[2] or m[1], 16)] = {"selector": name, "type": typ}
    return result

def build(destination, namespace):
    core_integrity.verify_baseline()
    for row in subprocess.check_output(["ps","-axo","pid=,comm="],text=True).splitlines():
        columns=row.strip().split(None,1)
        if len(columns)==2 and columns[1].startswith(str(destination/"Contents/MacOS")):
            os.kill(int(columns[0]),signal.SIGTERM)
    time.sleep(0.2)
    if destination.exists(): shutil.rmtree(destination)
    destination.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["ditto", str(SOURCE), str(destination)], check=True)
    binary_path = SOURCE / "Contents/MacOS/SogouPreference"
    fat = lief.MachO.parse(str(binary_path))
    binary = next(b for b in fat if str(b.header.cpu_type).endswith("ARM64"))
    original = binary_path.read_bytes()
    magic, count = struct.unpack_from(">II", original)
    if magic != 0xCAFEBABE: raise RuntimeError("Expected universal preference binary.")
    native = None
    for i in range(count):
        cpu, _, offset, size, _ = struct.unpack_from(">5I", original, 8+i*20)
        if cpu == 0x100000C: native = bytearray(original[offset:offset+size])
    if native is None: raise RuntimeError("ARM64 preference slice missing.")
    symbols = {}
    for line in (ROOT / "preferences-symbols.txt").read_text().splitlines():
        m = re.match(r"([0-9a-f]+) [tT] (.*)", line)
        if m: symbols[m[2]] = int(m[1], 16)
    types = method_types()
    patches = []
    selected = {n: purpose for n, purpose in build_offline.DISABLE.items() if n in symbols}
    selected.update({n: "remove noncore preference action" for n in EXTRA_DISABLE})
    for name, purpose in selected.items():
        if name not in symbols: raise RuntimeError("Missing preference method: " + name)
        address = symbols[name]
        typ = types.get(address, {}).get("type", "")
        if typ.startswith("v"): payload = RET
        elif typ.startswith(("B", "c")): payload = FALSE
        elif typ.startswith("@") and (name == "-[SGUserViewController synchronizeUserName]" or name in build_offline.network_policy.NIL_ENTRY_GUARDS): payload = FALSE
        else: raise RuntimeError("Unverified method return type: " + name + " " + typ)
        offset = binary.virtual_address_to_offset(address)
        before = bytes(native[offset:offset+len(payload)])
        native[offset:offset+len(payload)] = payload
        patches.append({"method": name, "type": typ, "offset": offset, "before": before.hex(), "after": payload.hex(), "purpose": purpose})
    for patch in device_grade_policy.patches(binary,native,symbols):
        patch["method"] = patch.pop("symbol")
        patches.append(patch)
    for patch in native_network_policy.patches(binary,native,symbols,"settings"):
        patch["method"] = patch.pop("symbol")
        patches.append(patch)
    section = binary.get_section("__cstring")
    cursor = 0
    namespace_patches = 0
    for value in bytes(section.content).split(b"\0"):
        new = value.replace(b"/Sogou/", b"/"+namespace.encode()+b"/")
        new = new.replace(b"/SogouPY", b"/"+namespace.encode()+b"PY")
        new = new.replace(b"SogouInput.app", b"SGOffInput.app")
        if namespace=="SGOff": new=new.replace(b"SogouPreference",project.CONFIG["settings_name"].encode())
        prefix=b"dev.sgoff." if namespace=="SGOff" else b"dev.sgtry."
        new = new.replace(b"com.sogou.", prefix)
        new = new.replace(b"gSogouNotify", b"g"+namespace.encode()+b"Notify")
        new = new.replace(b"kSogouNotify", b"k"+namespace.encode()+b"Notify")
        if value == b"Sogou": new = namespace.encode()
        if value == b"SogouPY": new = namespace.encode()+b"PY"
        if len(new) > len(value): raise RuntimeError("Preference namespace exceeds string storage.")
        if new != value:
            project.rewrite_short_cstring(native,binary,section.offset+cursor,value,new)
            namespace_patches += 1
        cursor += len(value)+1
    position = 32
    build_version_patched = False
    for _ in range(struct.unpack_from("<I", native, 16)[0]):
        command, size = struct.unpack_from("<II", native, position)
        if command == 0xC:
            offset = struct.unpack_from("<I", native, position+8)[0]
            old = bytes(native[position+offset:position+size]).split(b"\0")[0]
            if b"BeaconAPI_Base" in old:
                new = b"@executable_path/../Frameworks/HaoGouPrefs.dylib\0"
                if len(new) > size-offset: raise RuntimeError("Preference load command too small.")
                native[position+offset:position+size] = new+b"\0"*(size-offset-len(new))
        elif command == 0x32:
            # LC_BUILD_VERSION：系统按主程序标记的 SDK 决定给不给新外观（D7）。
            for field, version in [(12, build_settings_ui.MINIMUM_MACOS), (16, build_settings_ui.SDK_VERSION)]:
                parts = [int(part) for part in version.split(".")] + [0]
                struct.pack_into("<I", native, position+field, parts[0] << 16 | parts[1] << 8 | parts[2])
            build_version_patched = True
        position += size
    if not build_version_patched: raise RuntimeError("Preference build version command missing.")
    executable=project.CONFIG["settings_name"] if namespace=="SGOff" else "SGOffPrefs"
    core = destination / "Contents/MacOS" / executable
    core.write_bytes(native); core.chmod(0o755)
    (destination / "Contents/MacOS/SogouPreference").unlink()
    for name in ["_CodeSignature", "CodeResources"]:
        p = destination / "Contents" / name
        if p.is_dir(): shutil.rmtree(p)
        elif p.exists(): p.unlink()
    frameworks = destination / "Contents/Frameworks"
    frameworks.mkdir(exist_ok=True)
    subprocess.run(["xcrun", "clang++", "-arch", "arm64", "-mmacosx-version-min="+project.CONFIG["minimum_macos"], "-std=c++17", "-fobjc-arc", "-dynamiclib", "-include",str(project.write_runtime_header()), "-DSG_OFF_PREFERENCES=1", "-framework", "Foundation", "-framework", "AppKit", "-framework", "Carbon", "-install_name", "@rpath/HaoGouPrefs.dylib", str(ROOT/"offline_compatibility.mm"), str(ROOT/"statistics_storage.mm"), str(ROOT/"offline_network.mm"),str(ROOT/"dictionary_save_guard.mm"),str(ROOT/"dictionary_import.mm"), str(ROOT/"local_settings.mm"), str(ROOT/"ui_helpers.mm"), str(ROOT/"preferences_customization.mm"), str(ROOT/"settings_ui_bridge.mm"),str(ROOT/"statistics_heatmap.mm"), str(ROOT/"input_source_guard_client.mm"), "-o", str(frameworks/"HaoGouPrefs.dylib")], check=True)
    build_settings_ui.build(frameworks)
    build_settings_ui.build_uninstaller(destination / "Contents")
    info = destination / "Contents/Info.plist"
    d = plistlib.loads(info.read_bytes())
    identifier=project.CONFIG["settings_identifier"] if namespace=="SGOff" else "dev.sgtry.SogouPreference"
    d.update(CFBundleIdentifier=identifier, CFBundleExecutable=executable, CFBundleName=executable, CFBundleDisplayName="好狗输入法设置",HaoGouProjectVersion=project.CONFIG["version"],HaoGouProjectBuild=project.CONFIG["build_number"],LSMinimumSystemVersion=build_settings_ui.MINIMUM_MACOS,CFBundleIconFile="HaoGou.icns")
    d["HaoGouSettingsUIProtocol"] = 1
    for key in ["NSContactsUsageDescription","NSMicrophoneUsageDescription","NSAppleEventsUsageDescription"]: d.pop(key,None)
    info.write_bytes(plistlib.dumps(d, sort_keys=False))
    resources = destination / "Contents/Resources"
    shutil.copy2(ROOT/"build/assets/HaoGouSettings.icns",resources/"HaoGou.icns")
    shutil.copy2(ROOT/"build/assets/HaoGouSettings.icns",resources/"sogou.icns")
    for filename,size in [("statusIconSogouApp.png",16),("statusIconSogouApp@2x.png",32)]:
        shutil.copy2(ROOT/("build/assets/HaoGouMark"+str(size)+".png"),resources/filename)
    for filename in ["alert_logo.png","alert_logo@2x.png"]:
        shutil.copy2(ROOT/"build/assets"/filename,resources/filename)
    for p in list(resources.iterdir()):
        if component_policy.remove_settings_resource(p.name):
            if p.is_dir(): shutil.rmtree(p)
            else: p.unlink()
    for p in resources.glob("*.lproj/InfoPlist.strings"):
        d = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(p)], text=True))
        d.update(CFBundleName="好狗输入法设置", CFBundleDisplayName="好狗输入法设置")
        for key in ["NSContactsUsageDescription","NSMicrophoneUsageDescription","NSAppleEventsUsageDescription"]: d.pop(key,None)
        p.write_bytes(plistlib.dumps(d))
    subprocess.run(["codesign", "--force", "--sign", "-", "--options", "0", "--timestamp=none", str(frameworks/"HaoGouPrefs.dylib")], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", "--options", "0", "--timestamp=none", str(destination)], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(destination)], check=True)
    report = {"base_version": "6.25.1.11973", "patches": patches, "namespace_patches": namespace_patches, "profile_namespace": namespace, "original_sha256": hashlib.sha256(original).hexdigest(), "status": "unvalidated settings prototype"}
    report_directory=ROOT/("build" if namespace=="SGOff" else "preferences-build")
    report_directory.mkdir(exist_ok=True)
    (report_directory/"settings-patch-manifest.json").write_text(json.dumps(report, ensure_ascii=False, indent=2))
    print(json.dumps({"settings_app": str(destination), "method_patches": len(patches), "status": report["status"]}))

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--namespace", choices=["SGOff", "SGTry"], default="SGTry")
    parser.add_argument("--destination", type=pathlib.Path, default=ROOT/"preferences-build/SGOffPrefs.app")
    args = parser.parse_args()
    build(args.destination, args.namespace)
