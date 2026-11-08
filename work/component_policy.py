import argparse
import json
import plistlib
from pathlib import Path

import lief
import project


REMOVED_ROOT_COMPONENTS = {
    "SogouLauncher", "SogouTaskManager.app", "SGPicFaceTool.app", "SogouXdelta",
    "SogouHelper", "SGSkinManager.app", "SogouInstallerSelector",
    "SGEmojiPanelTool.app", "SGAssistPanel.app", "SGInputStatPanel.app",
    "SogouProcessInfo", "SogouTextRecognition.app", "SogouServices",
}
REMOVED_MAIN_RESOURCES = {
    "SGHandInputBundle.bundle", "SGSpeechBundle.bundle", "EmojiPanelBundle.bundle",
    "contacts.Layout", "contact.tiff",
}
REMOVED_SETTINGS_RESOURCES = {
    "SGLogoutWindowController.nib", "SGSyncRuleWindowController.nib",
    "networkFail.html", "offline.html",
}
RETAINED_SKINS = {"_common", "搜狗输入法默认皮肤"}
REMOVED_LIBRARY_MARKERS = {"BeaconAPI_Base", "SocketRocket", "CrashReporter", "libnetworkbase"}
COMPATIBILITY_RESOURCES = {
    "cloud_fail.tiff": "SGSkinDataSource.loadCandPictures still loads this image",
    **{"cloud_animate_to_right_" + str(i) + ".tiff": "SGSkinDataSource.loadCandPictures still loads this image" for i in range(1, 11)},
    "updatecontext.js": "JPEngine.startEngine still loads this bundled script",
    "jsbridgeLoadStart.js": "SGStatusBarNormalSkinView.webView still loads this bundled script",
    "jsbridgeLoadEnd.js": "paired local web-view bridge; dependency not fully separated",
}
CORE_RESOURCES = {
    "SogouImeKernelResources.bundle", "Skins", "ShuangPinSchemes", "FontStyle.plist",
    "autoEngUserSet.plist", "forbidEnHelper.plist", "hideInlineUserSet.plist",
    "puncMatchAppsSet.plist", "punctionMach.plist", "runtime.plist", "symbolset2.plist",
}


def remove_settings_resource(name):
    return name.startswith(("login_", "user_btn_")) or name in REMOVED_SETTINGS_RESOURCES


def verify(app=project.APP):
    import network_policy
    app = Path(app)
    settings = project.settings_bundle(app)
    contents, resources = app / "Contents", app / "Contents/Resources"
    if any((contents / name).exists() for name in REMOVED_ROOT_COMPONENTS):
        raise RuntimeError("A removed auxiliary program is bundled again")
    if {p.name for p in contents.glob("*.app")} != {settings.name}:
        raise RuntimeError("Unexpected nested application in the offline bundle")
    metadata=plistlib.loads((contents/"Info.plist").read_bytes())
    if tuple(map(int,metadata["HaoGouProjectVersion"].split('.'))) >= (0,5,26):
        if {p.name for p in (contents/"Helpers").iterdir()} != {"HaoGouInputGuard.app","HaoGouBackup.app"}:
            raise RuntimeError("Unexpected helper in the offline bundle")
        backup=plistlib.loads((contents/"Helpers/HaoGouBackup.app/Contents/Info.plist").read_bytes())
        if metadata.get("HaoGouDataBackupProtocol") != 1 or backup.get("HaoGouBackupSource") != project.CONFIG["input_source_identifier"]:
            raise RuntimeError("Backup helper identity or data protocol does not match the host")
    if any((resources / name).exists() for name in REMOVED_MAIN_RESOURCES | network_policy.REMOVED_RESOURCES):
        raise RuntimeError("A removed resource is bundled again")
    if {p.name for p in (resources / "Skins").iterdir()} != RETAINED_SKINS:
        raise RuntimeError("Offline bundle contains unexpected skins")
    for variant in ["Skin", "SkinDark"]:
        if not (resources / "Skins/搜狗输入法默认皮肤" / variant / "skin.plist").is_file():
            raise RuntimeError("A retained local theme variant is missing")
    if any(remove_settings_resource(p.name) for p in (settings / "Contents/Resources").iterdir()):
        raise RuntimeError("An account or sync resource is bundled again")
    for bundle, executable, library in [(app, project.executable(app).name, "HaoGou.dylib"),
                                      (settings, project.executable(settings).name, "HaoGouPrefs.dylib")]:
        required={library}
        if bundle==settings and plistlib.loads((settings/"Contents/Info.plist").read_bytes()).get("HaoGouSettingsUIProtocol")==1:
            required.add("HaoGouSettingsUI.dylib")
        version=plistlib.loads((app/"Contents/Info.plist").read_bytes())["HaoGouProjectVersion"]
        if bundle==app and tuple(map(int,version.split('.'))) >= (0,5,4): required.add("HaoGouCoreBridge.dylib")
        if {p.name for p in (bundle / "Contents/Frameworks").iterdir()} != required:
            raise RuntimeError("Unexpected framework in the offline bundle")
        owner = lief.MachO.parse(str(bundle / "Contents/MacOS" / executable))
        native = next(b for b in owner if str(b.header.cpu_type).endswith("ARM64"))
        if any(marker in dependency.name for dependency in native.libraries for marker in REMOVED_LIBRARY_MARKERS):
            raise RuntimeError("Native program still links a removed network framework")
    for name in CORE_RESOURCES | set(COMPATIBILITY_RESOURCES):
        if not (resources / name).exists():
            raise RuntimeError("A required core or compatibility resource is missing: " + name)
    return {"passed": True, "auxiliary_programs_absent": len(REMOVED_ROOT_COMPONENTS),
            "required_resource_groups_present": len(CORE_RESOURCES | set(COMPATIBILITY_RESOURCES)),
            "default_skin_variants": ["Skin", "SkinDark"], "personal_data_read": False}


def inventory(app=project.APP):
    app = Path(app)
    rows = []
    for scope, root in [("input", app / "Contents/Resources"),
                        ("settings", app / "Contents" / (project.CONFIG["settings_name"] + ".app") / "Contents/Resources")]:
        for path in sorted(root.iterdir()):
            disposition, reason = "pending", "Native references or initialization dependencies require further evidence before deletion"
            if scope == "input" and path.name in CORE_RESOURCES:
                disposition, reason = "keep", "Local engine, candidate display or input configuration"
            elif scope == "input" and path.name in COMPATIBILITY_RESOURCES:
                disposition, reason = "keep_compatibility", COMPATIBILITY_RESOURCES[path.name]
            elif path.name.endswith((".lproj", ".icns")) or path.name in {"HaoGouMenu.pdf", "menubarpinyin.pdf"}:
                disposition, reason = "keep", "Registration, localization or retained branding"
            elif scope == "settings" and (path.name.endswith(".nib") or path.name.startswith(("sp", "common", "keypress", "advanced", "all_input", "today_input"))):
                disposition, reason = "keep", "Existing settings initialization or local input controls"
            files = [path] if path.is_file() else [p for p in path.rglob("*") if p.is_file()]
            rows.append({"path": str(path.relative_to(app)), "disposition": disposition, "reason": reason,
                         "files": len(files), "bytes": sum(p.stat().st_size for p in files)})
    import network_policy
    removed = ["Contents/" + name for name in sorted(REMOVED_ROOT_COMPONENTS)]
    removed += ["Contents/Resources/" + name for name in sorted(REMOVED_MAIN_RESOURCES | network_policy.REMOVED_RESOURCES)]
    return {"project_version": project.CONFIG["version"], "validation": verify(app),
            "scope": "bundled programs and resources only; remaining native code is not classified byte by byte",
            "removed": removed, "resources": rows,
            "summary": {key: sum(r["disposition"] == key for r in rows) for key in ["keep", "keep_compatibility", "pending"]}}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Inspect the built offline bundle without reading personal data.")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    result = inventory()
    if args.output:
        args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
        print(json.dumps({"report": str(args.output), **result["summary"]}))
    else:
        print(json.dumps(result, ensure_ascii=False, indent=2))
