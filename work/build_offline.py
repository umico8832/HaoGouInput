import hashlib
import json
import os
import pathlib
import plistlib
import re
import shutil
import struct
import subprocess

import candidate_skin
import lief
import project
import core_integrity
import device_grade_policy
import network_policy
import native_network_policy
import component_policy

ROOT = pathlib.Path(__file__).resolve().parent
BACKUP = ROOT / "private/backup-6.25.1.11973"
SOURCE = BACKUP / "SogouInput.app"
DEST = project.APP
IDENTIFIER = project.CONFIG["bundle_identifier"]

RET = bytes.fromhex("c0035fd6")
FALSE = bytes.fromhex("000080d2c0035fd6")
DEFAULT = bytes.fromhex("e00303aac0035fd6")

CONTACT_NIL_METHODS = {
    "+[SGContactManager sharedInstance]",
    "-[SGContactManager getPhoneHistoryByName:]",
    "-[SGContactManager lastShowContact]",
    "-[SGContactManager contactsLayout]",
    "-[SGContactManager getContactInfoByName:]",
    "-[SGContactManager showDetailInfo]",
    "-[SGContactManager formatContactName:]",
    "-[SGContactManager personDictFromABPerson:]",
}
CONTACT_METHODS = CONTACT_NIL_METHODS | {
    "-[SGPyConversionEngine searchPhoneCandidate]",
    "-[SGPyConversionEngine enableContactAllFunction]",
    "-[SGPyConversionEngine setEnableContactAllFunction:isSettingDefault:]",
    "-[SGPyConversionEngine syncContacts:showNotify:]",
    "-[SGNotificationListenerManager authContacts:]",
    "-[SGContactManager synchronizeContact:showNotify:]",
    "-[SGContactManager syncContancAction:showNotify:]",
    "-[SGContactManager hasAuthorization]",
    "-[SGContactManager setPhoneHistory:phoneList:]",
    "-[SGContactManager setLastShowContact:]",
    "-[SGContactManager loadShowDetailInfoForCandidate:]",
    "-[SGContactManager syncContactsWithNotify:]",
    "-[SGContactManager addPersonInfo:byName:toContactDict:]",
    "-[SGContactManager contactsChange:]",
    "-[SGContactManager addOneAddress:]",
    "-[SGContactManager delOneAddress:]",
    "-[SGContactManager delAllAddress]",
    "-[SGContactManager visibleRow:]",
    "-[SGContactManager disableContactInfo]",
    "-[SGContactManager notifyPreferenceContactAuthrization]",
    "-[SGContactsViewController setup]",
    "-[SGContactsViewController phoneCandidateSwitch:]",
    "-[SGContactsViewController mouseDownOnContactField:]",
}

DISABLE = {
    "+[SGAuthUtility ensureLaunchAgentsRegistered]": "auxiliary service registration",
    "-[SGPerfMonitor beginMonitor]": "performance monitor",
    "-[SGAPMManager startBlockPlugin]": "application monitoring",
    "+[SGCrashReporter enableCrashReport]": "crash reporting",
    "+[SGCrashReporter checkUploadCrashReport]": "crash upload scheduling",
    "-[SGCrashReporter startUploadCrashReport]": "crash upload",
    "-[SGCrashReporter uploadCrashReport]": "crash transport",
    "-[SogouInputDelegate sendInstallPingback]": "installation telemetry",
    "-[SogouInputDelegate notificationUserUpdateInfo]": "update notifications",
    "-[SogouInputDelegate notificationUserTitleMessage:]": "promotional notifications",
    "-[SGInputJsPatchUpdater runUpdate]": "online JavaScript update",
    "-[SGBeaconReportTool initBeaconSDK]": "telemetry initialization",
    "-[SGBeaconReportTool refreshOStarFromProvidersIfStarted]": "device identifier refresh",
    "-[SGBeaconReportTool reportRealTimeWithEventCode:params:]": "telemetry",
    "-[SGBeaconReportTool reportRealTimeWithAppKey:eventCode:params:]": "telemetry",
    "-[SGBeaconReportTool reportRealTimeWithEventCode:params:sampleRate:]": "telemetry",
    "-[SGBeaconReportTool reportNormalWithEventCode:params:]": "telemetry",
    "-[SGBeaconReportTool reportDataWithEventCode:params:]": "telemetry",
    "-[SGBeaconReportManager checkReportEventsCondition]": "telemetry scheduling",
    "-[SGBeaconReportManager addEventParamKeyCount:code:paramKey:]": "telemetry counters",
    "-[SGBeaconReportManager addEventParamKeyCountWithCode:paramKey:]": "telemetry counters",
    "-[SGBeaconReportManager reportInstantlyRecordDataWithEventCode:extraDict:]": "telemetry",
    "-[SGBeaconReportManager reportInstantlyWithCode:params:]": "telemetry",
    "-[SGStatisticsAdapter reportEvent:]": "telemetry adapter",
    "-[SGStatisticsAdapter reportCounterWithName:delta:]": "telemetry adapter",
    "-[SGStatisticsAdapter reportBeaconEvent:params:]": "telemetry adapter",
    "-[SGQimeiProvider start]": "device identifier collection",
    "-[SGRDeliveryManager setupWithProfiles:]": "remote configuration initialization",
    "-[SGRDeliveryManager setupWithAppId:appKey:guid:profiles:]": "remote configuration initialization",
    "-[SGRDeliveryManager updateConfigWithCompletion:]": "remote configuration refresh",
    "-[SGRDeliveryManager updateConfigForKey:completion:]": "remote configuration refresh",
    "-[SGWebSocketClient connectWithConfig:]": "websocket connection",
    "-[SGWebSocketClient connectWithURL:]": "websocket connection",
    "-[SGWebSocketClient internalConnect]": "websocket connection",
    "-[SGWebSocketClient startHeartbeat]": "websocket heartbeat",
    "-[SGWebSocketClient attemptReconnect]": "websocket retry",
    "-[SGWebSocketClient reconnectTimerFired]": "websocket retry",
    "-[SGCrossDeviceCopyManager startService]": "cross-device clipboard service",
    "-[SGCrossDeviceCopyManager connectWithCurrentUser]": "cross-device connection",
    "-[SGCrossDeviceCopyManager startPasteboardMonitoring]": "clipboard monitoring",
    "-[SGCrossDeviceCopyManager scheduleReconnect]": "cross-device retry",
    "-[SGCrossDeviceCopyManager connectWithURL:authToken:sgid:aesKeyHex:]": "cross-device connection",
    "-[SGCrossDeviceCopyManager connectWithURL:authToken:sgid:aesKeyHex:cookies:]": "cross-device connection",
    "+[SGCursorApplyManager loadCurrentCursor]": "mouse decorations",
    "+[SGCursorApplyManager triggerCursorActionWithStr:filePath:]": "mouse decorations",
    "+[SGCursorApplyManager startCursorDectionWitPath:]": "mouse decorations",
    "-[SGCursorApplyManager startTimerAction]": "decoration timer",
    "-[SGCursorApplyManager showNormalCursorWindowWithDict:]": "mouse decoration window",
    "-[SGCursorApplyManager showParticleCursorWindowWithDict:]": "particle decoration window",
    "-[SGSpeechAssistantManager launchSpeechAssistantWithAnchorView:sourceType:]": "speech assistant",
    "-[SGSpeechAssistantManager checkUpdateInBackground]": "speech update",
    "-[SGSpeechAssistantManager forceCheckUpdate]": "speech update",
    "-[SGSpeechAssistantManager checkAndUpdateIfNeededWithAnchorView:]": "speech update",
    "-[SGSpeechAssistantManager checkUpdateAndLaunch]": "speech launch",
    "-[SGSpeechAssistantManager launchApp]": "speech launch",
    "-[BLYSDKManager start]": "crash analytics SDK",
    "-[BLYSDKManager startWithAppId:developmentDevice:config:]": "crash analytics SDK",
    "-[BLYMainRunloopMonitorManager start]": "crash runloop monitoring",
    "-[BLYMainRunloopMonitorManager startMonitorThread]": "crash runloop thread",
    "-[BLYHttpRequest start]": "crash analytics transport",
    "-[SGLogManager recordRunLog:]": "diagnostic logging",
    "-[SGLogManager recordRunLogToConsole:]": "diagnostic logging",
    "-[SGLogManager recordRunLogP4WithFunc:withLine:withLogContent:withLogType:]": "diagnostic logging",
    "-[SGLogManager recordRunLogP5WithFunc:withLine:withLogKey:withLogVal:withLogType:]": "diagnostic logging",
    "-[SGLogManager recordRunLogP6WithFunc:withLine:withLogContent:withLogType:]": "diagnostic logging",
    "-[SGLogManager recordRunLogP7WithFunc:withLine:withLogKey:withLogVal:withLogType:]": "diagnostic logging",
    "-[SGLogManager recordPerfRunLog:]": "performance logging",
    "-[TDOSLogger initxlog:]": "diagnostic log storage initialization",
    "-[TDLogSDK startWithConfig:]": "diagnostic SDK initialization",
    "-[TDLogSDK requestLogConfigFromServer]": "diagnostic remote configuration",
    "+[Bugly startWithAppId:]": "crash analytics initialization",
    "+[Bugly startWithAppId:config:]": "crash analytics initialization",
    "+[Bugly startWithAppId:developmentDevice:config:]": "crash analytics initialization",
    "-[SGUserNotificationCenter startNotification]": "promotional notification scheduling",
    "-[SGUserNotificationCenter deliverNotification:]": "promotional notifications",
    "-[SGPyConversionEngine searchEmojiForCandidate:]": "emoji search",
    "-[SGPyConversionEngine searchPhoneCandidate]": "contact candidate access",
    "-[SGPyConversionEngine searchExpressionCandidate]": "online expression search",
}
DISABLE.update({name: "disable contacts access, authorization and contact candidates" for name in CONTACT_METHODS})
DISABLE.update(network_policy.ENTRY_GUARDS)
DISABLE.update(network_policy.NIL_ENTRY_GUARDS)

DEFAULTS = [
    "-[SGRDeliveryManager stringForKey:defaultValue:]",
    "-[SGRDeliveryManager isSwitchOn:defaultValue:]",
    "-[SGRDeliveryManager intForKey:defaultValue:]",
    "-[SGRDeliveryManager mapForKey:defaultValue:]",
    "-[SGRDeliveryManager arrayForKey:defaultValue:]",
]


def method_types():
    name = ""
    typ = ""
    result = {}
    for line in (ROOT / "objc_original.txt").read_text().splitlines():
        match = re.match(r"\s+name\s+0x[0-9a-f]+(?:\s+\(0x[0-9a-f]+\))?\s+(.*)", line)
        if match: name = match[1]
        match = re.match(r"\s+types\s+0x[0-9a-f]+(?:\s+\(0x[0-9a-f]+\))?\s+(.*)", line)
        if match: typ = match[1]
        match = re.match(r"\s+imp\s+(0x[0-9a-f]+)(?:\s+\((0x[0-9a-f]+)\))?", line)
        if match:
            address = int(match[2] or match[1], 16)
            if address: result[address] = {"selector": name, "type": typ}
    return result


def main():
    build_sources=project.source_hashes()
    core_integrity.verify_baseline()
    if not json.loads((BACKUP / "verified.json").read_text())["program_verified"]:
        raise SystemExit("Verified original backup is required.")
    header = project.write_runtime_header()
    assets = ROOT / "build/assets"
    assets.mkdir(exist_ok=True)
    subprocess.run(["xcrun", "swift", str(ROOT/"build_assets.swift"), str(assets)], check=True)
    subprocess.run(["iconutil", "-c", "icns", str(assets/"HaoGou.iconset"), "-o", str(assets/"HaoGou.icns")], check=True)
    subprocess.run(["iconutil", "-c", "icns", str(assets/"HaoGouSettings.iconset"), "-o", str(assets/"HaoGouSettings.icns")], check=True)
    if DEST.exists(): shutil.rmtree(DEST)
    DEST.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["ditto", str(SOURCE), str(DEST)], check=True)
    binary_path = SOURCE / "Contents/MacOS/SogouInput"
    output = subprocess.check_output(["nm", "-arch", "arm64", "-n", str(binary_path)], text=True)
    symbols = {}
    for line in output.splitlines():
        match = re.match(r"([0-9a-f]+) [tT] (.*)", line)
        if match: symbols[match[2]] = int(match[1], 16)
    fat = lief.MachO.parse(str(binary_path))
    binary = next(b for b in fat if str(b.header.cpu_type).endswith("ARM64"))
    original = binary_path.read_bytes()
    magic, arch_count = struct.unpack_from(">II", original)
    if magic != 0xCAFEBABE: raise SystemExit("Unexpected universal binary format.")
    native = None
    for i in range(arch_count):
        cpu, subtype, offset, size, align = struct.unpack_from(">5I", original, 8+i*20)
        if cpu == 0x100000C: native = bytearray(original[offset:offset+size])
    if native is None: raise SystemExit("ARM64 slice not found.")
    types = method_types()
    changes = []

    def patch(name, payload, reason):
        address = symbols[name]
        offset = binary.virtual_address_to_offset(address)
        before = bytes(native[offset:offset+len(payload)])
        native[offset:offset+len(payload)] = payload
        changes.append({"symbol":name,"type":types.get(address,{}).get("type"),"address":hex(address),"offset":offset,"before":before.hex(),"after":payload.hex(),"purpose":reason})

    for name, reason in DISABLE.items():
        if name not in symbols: raise SystemExit("Required method not found: "+name)
        typ = types.get(symbols[name],{}).get("type","")
        if typ.startswith("v"): payload = RET
        elif typ.startswith("B") or typ.startswith("c"): payload = FALSE
        elif typ.startswith("@") and name in CONTACT_NIL_METHODS | network_policy.NIL_ENTRY_GUARDS.keys(): payload = FALSE
        elif typ.startswith("q") and name == "-[SGContactManager visibleRow:]": payload = FALSE
        else: raise SystemExit("Unverified disabled-method return type: "+name+" "+typ)
        patch(name,payload,reason)
    for name in DEFAULTS:
        patch(name,DEFAULT,"retain caller-specified offline configuration default")
    for name in ["-[SGRDeliveryManager isInitialized]","+[SGBeaconReportTool shouldReportWithSampleRate:]","-[SGWebSocketClient isConnected]","-[SGSwitchConfig canStartFileUploadTimer]","-[SGSwitchConfig canBeginPerfMonitor]"]:
        patch(name,FALSE,"feature disabled")
    changes.extend(device_grade_policy.patches(binary,native,symbols))
    changes.extend(native_network_policy.patches(binary,native,symbols,"main"))

    string_changes = []
    section = binary.get_section("__cstring")
    offset = section.offset
    original_strings = bytes(section.content)
    cursor = 0
    for value in original_strings.split(b"\0"):
        new = value
        if b"/Sogou/" in new: new = new.replace(b"/Sogou/",b"/SGOff/")
        if b"/SogouPY" in new: new = new.replace(b"/SogouPY",b"/SGOffPY")
        if b"SogouInput.app" in new: new = new.replace(b"SogouInput.app",b"SGOffInput.app")
        if b"com.sogou." in new: new = new.replace(b"com.sogou.",b"dev.sgoff.")
        if b"gSogouNotify" in new: new = new.replace(b"gSogouNotify",b"gSGOffNotify")
        if b"kSogouNotify" in new: new = new.replace(b"kSogouNotify",b"kSGOffNotify")
        if value == b"Sogou_InputMethod_Connection": new = project.CONFIG["connection_name"].encode()
        if value == b"Sogou": new = b"SGOff"
        if value == b"SogouPY": new = b"SGOffPY"
        if len(new) > len(value): raise SystemExit("Namespace patch exceeds string storage.")
        if new != value:
            constant_lengths = project.rewrite_short_cstring(native,binary,offset+cursor,value,new)
            string_changes.append({"offset":offset+cursor,"before":value.decode("utf8","replace"),"after":new.decode("utf8","replace"),"constant_lengths_updated":constant_lengths})
        cursor += len(value)+1

    magic, cpu, subtype, kind, ncmds, sizeofcmds, flags, reserved = struct.unpack_from("<8I",native)
    position = 32
    libraries = []
    for i in range(ncmds):
        cmd, size = struct.unpack_from("<II",native,position)
        if cmd in (0xC,0x80000018):
            name_offset = struct.unpack_from("<I",native,position+8)[0]
            old = bytes(native[position+name_offset:position+size]).split(b"\0")[0]
            if any(x in old for x in [b"BeaconAPI_Base",b"SocketRocket",b"CrashReporter",b"libnetworkbase"]):
                new = b"@rpath/HaoGou.dylib\0"
                room = size-name_offset
                if len(new)>room: raise SystemExit("Dylib load command has insufficient space.")
                native[position+name_offset:position+size] = new+b"\0"*(room-len(new))
                libraries.append(old.decode())
        position += size
    if len(libraries)!=4: raise SystemExit("Unexpected third-party dependency count.")

    core = DEST / "Contents/MacOS" / project.CONFIG["name"]
    core.write_bytes(native)
    core.chmod(0o755)
    (DEST / "Contents/MacOS/SogouInput").unlink()
    frameworks = DEST / "Contents/Frameworks"
    shutil.rmtree(frameworks)
    frameworks.mkdir()
    from run_core_adapter_tests import build_bridge
    bridge=build_bridge(frameworks/"HaoGouCoreBridge.dylib")
    subprocess.run(["xcrun","clang++","-arch","arm64","-mmacosx-version-min="+project.CONFIG["minimum_macos"],"-std=c++17","-fobjc-arc","-dynamiclib","-include",str(header),"-framework","Foundation","-framework","AppKit","-framework","Carbon","-install_name","@rpath/HaoGou.dylib","-Wl,-needed_library,"+str(bridge),"-Wl,-rpath,@loader_path",str(ROOT/"offline_compatibility.mm"),str(ROOT/"statistics_storage.mm"),str(ROOT/"offline_network.mm"),str(ROOT/"dictionary_save_guard.mm"),str(ROOT/"dictionary_import.mm"),str(ROOT/"local_settings.mm"),str(ROOT/"input_source_guard_input.mm"),"-o",str(frameworks/"HaoGou.dylib")],check=True)
    removed = []
    for p in list((DEST / "Contents").iterdir()):
        if p.suffix==".app" or p.name in component_policy.REMOVED_ROOT_COMPONENTS | {"CodeResources", "_CodeSignature"}:
            removed.append(p.name)
            if p.is_dir(): shutil.rmtree(p)
            else: p.unlink()
    resources = DEST / "Contents/Resources"
    for name in sorted(network_policy.REMOVED_RESOURCES):
        resource = resources / name
        if resource.is_file():
            resource.unlink()
            removed.append("Resources/" + name)
    for name in sorted(component_policy.REMOVED_MAIN_RESOURCES):
        p = resources/name
        if p.exists():
            if p.is_dir(): shutil.rmtree(p)
            else: p.unlink()
            removed.append("Resources/"+name)
    skins = resources/"Skins"
    for p in skins.iterdir():
        if p.name not in component_policy.RETAINED_SKINS:
            if p.is_dir(): shutil.rmtree(p)
            else: p.unlink()
            removed.append("Resources/Skins/"+p.name)
    candidate_skin.install(DEST, ROOT)
    info = DEST / "Contents/Info.plist"
    data = plistlib.loads(info.read_bytes())
    data["CFBundleIdentifier"] = IDENTIFIER
    data["CFBundleExecutable"] = project.CONFIG["name"]
    data["CFBundleName"] = project.CONFIG["name"]
    data["CFBundleDisplayName"] = project.CONFIG["display_name"]
    # Preserve native version metadata while versioning the wrapper separately.
    data["HaoGouProjectVersion"] = project.CONFIG["version"]
    data["HaoGouProjectBuild"] = project.CONFIG["build_number"]
    data["HaoGouDataBackupProtocol"] = 1
    data["LSMinimumSystemVersion"] = project.CONFIG["minimum_macos"]
    data["CFBundleIconFile"] = "HaoGou.icns"
    data["InputMethodConnectionName"] = project.CONFIG["connection_name"]
    modes = data["ComponentInputModeDict"]
    old_mode = modes["tsInputModeListKey"].pop("com.sogou.inputmethod.pinyin")
    old_mode["TISInputSourceID"] = project.CONFIG["input_source_identifier"]
    for key in ["tsInputModeAlternateMenuIconFileKey","tsInputModeMenuIconFileKey","tsInputModePaletteIconFileKey"]:
        old_mode[key] = "HaoGouMenu.pdf"
    modes["tsInputModeListKey"][project.CONFIG["mode_identifier"]] = old_mode
    modes["tsVisibleInputModeOrderedArrayKey"] = [project.CONFIG["mode_identifier"]]
    for k in ["CFBundleURLTypes","SUFeedURL","SUEnableAutomaticChecks","NSContactsUsageDescription","NSMicrophoneUsageDescription","NSAppleEventsUsageDescription"]: data.pop(k,None)
    info.write_bytes(plistlib.dumps(data,sort_keys=False))
    for p in resources.glob("*.lproj/InfoPlist.strings"):
        strings = json.loads(subprocess.check_output(["plutil","-convert","json","-o","-",str(p)],text=True))
        strings["CFBundleName"] = project.CONFIG["display_name"]
        strings["CFBundleDisplayName"] = project.CONFIG["display_name"]
        for key in ["NSContactsUsageDescription","NSMicrophoneUsageDescription","NSAppleEventsUsageDescription"]: strings.pop(key,None)
        for k in list(strings):
            if k.endswith(".pinyin"): strings.pop(k)
        strings[project.CONFIG["mode_identifier"]] = project.CONFIG["display_name"]
        p.write_bytes(plistlib.dumps(strings,sort_keys=False))
    for name in ["HaoGou.icns","HaoGouMenu.pdf"]: shutil.copy2(assets/name, resources/name)
    shutil.copy2(assets/"HaoGou.icns",resources/"sogou.icns")
    shutil.copy2(assets/"HaoGouMenu.pdf",resources/"menubarpinyin.pdf")
    import build_preferences
    build_preferences.build(project.SETTINGS,"SGOff")
    import build_input_source_guard
    guard=build_input_source_guard.compile_app(DEST/"Contents/Helpers/HaoGouInputGuard.app",project.CONFIG["input_source_identifier"])
    import build_backup
    build_backup.compile_app(DEST/"Contents/Helpers/HaoGouBackup.app",project.CONFIG["input_source_identifier"])
    data=plistlib.loads(info.read_bytes());data["HaoGouGuardValidated"]=guard["validated"]
    info.write_bytes(plistlib.dumps(data,sort_keys=False))
    component_policy.verify(DEST)
    if "SogouPreference.app" in removed: removed.remove("SogouPreference.app")
    subprocess.run(["codesign","--force","--sign","-","--options","0","--timestamp=none",str(frameworks/"HaoGou.dylib")],check=True)
    subprocess.run(["codesign","--force","--sign","-","--options","0","--timestamp=none",str(DEST)],check=True)
    subprocess.run(["codesign","--verify","--deep","--strict",str(DEST)],check=True)
    hooks = [
        {"method":"-[SGInputConfig objectForKey:]","purpose":"force noncore feature switches off"},
        {"method":"-[SogouInputController menu]","purpose":"retain core input commands and local settings/statistics"},
        {"method":"-[SogouInputController deactivateServer:]","purpose":"persist local word counts when switching input sources"},
        {"method":"local statistics timer and request observer","purpose":"queue coalesced word-count snapshots without forcing native dictionary saves"},
        {"method":"-[SGInputSourceSwitch getCurrentInputSourceName]","purpose":"identify the isolated input source by ID while preserving the private checker's marker"}
    ]
    hooks.append({"method":"+[ABAddressBook sharedAddressBook] / +[ABAddressBook addressBook]","purpose":"return nil without invoking system contacts APIs"})
    hooks.append({"method":"SogouNetworking (12 methods), SGCloudInputManager and SGSkinCheckManager","purpose":"complete disabled requests with typed offline errors without creating network tasks"})
    report = {"base_version":"6.25.1.11973","architecture":"arm64","identifier":IDENTIFIER,"method_patches":changes,"namespace_patches":string_changes,"runtime_hooks":hooks,"original_libraries_removed":libraries,"components_removed":removed,"original_sha256":hashlib.sha256(original).hexdigest(),"modified_core_sha256":hashlib.sha256(core.read_bytes()).hexdigest(),"status":"unvalidated prototype"}
    report["local_settings_restored"]=True
    report["local_statistics_restored"]=True
    report["contacts_disabled"]=True
    report["trial_version"]="v"+project.CONFIG["version"]
    report["project"] = project.CONFIG
    report["compatibility_namespace"] = "SGOff"
    if project.source_hashes()!=build_sources:raise RuntimeError("Build sources changed while compiling; rebuild before verification")
    report["build_sources"]=build_sources
    (ROOT/"build/patch-manifest.json").write_text(json.dumps(report,ensure_ascii=False,indent=2))
    print(json.dumps({"app":str(DEST),"method_patches":len(changes),"namespace_patches":len(string_changes),"removed_components":len(removed),"original_network_libraries_removed":len(libraries),"status":"unvalidated prototype"},ensure_ascii=False))


if __name__ == "__main__":
    main()
