import hashlib
import json
import pathlib
import plistlib
import shutil

ROOT = pathlib.Path(__file__).resolve().parent
SOURCE = ROOT / "private/backup-6.25.1.11973/user-data/SogouPY"
DEST = ROOT / "private/core-migration-staging/SGOffPY"
CORE_SETTINGS = {
    "fuzzyCode", "keyAddressInBrower", "keyAppearanceMode", "keyCnUseCnSymbol",
    "keyEnCnSwitch", "keyEnableShowTouchBar", "keyEnableSmartFuzzy",
    "keyEnableSymbolSubsitute", "keyEnableSystemUserPhrase", "keyEnableUserPhrase",
    "keyEnableVMode", "keyEnglishInputSwitch", "keyJianFanSwitch", "keyPressValue",
    "keyQuickCandiSwitch", "keySmartChangePunctuation", "keyStatusBarShow",
    "keyStatusItem", "keyTempCnEnSymbolSwitch"
}
DISABLED_SETTINGS = {
    "keyEnableCloudRequest", "keyEmojiSwitch", "keyEnableEmoji", "keyEnableTextFace",
    "keyEnableEventMonitor", "keyNotiSwitch", "keyOCRSwitch", "keyPicFaceSwitch",
    "keyScreenshotSwitch", "keySpeechSwitch", "keyTranslateInEIM",
    "keyHandWritingSwitch", "keyShopStatusItem", "keyPicFaceStatusItem",
    "keyInputStatStatusItem", "keySpeechStatusItem", "skinRecommendMode",
    "keyEnableSyncUserDictWithOtherDevice", "keyEnableSyncUserMobileDict",
    "keyEnableSyncUserConfigWithOtherMac", "keyEnableSyncInputStatisticsWithOtherMac"
}
DEST.mkdir(parents=True, exist_ok=True)
copied = []
for source in SOURCE.iterdir():
    allowed = ((source.name.startswith("sgim_") and source.suffix == ".bin") or
               source.name in {"Fuzzy.dat", "UsrZone.dat", "symbolSubsitute.plist", "scdInfo.plist", "scd", "newExtDict"})
    if not allowed or source.is_symlink(): continue
    target = DEST / source.name
    if source.is_dir():
        if target.exists(): shutil.rmtree(target)
        shutil.copytree(source, target)
    else:
        shutil.copy2(source, target)
    copied.append(source.name)
previous = plistlib.loads((SOURCE / "UserPreferences.plist").read_bytes())
settings = {key: previous[key] for key in CORE_SETTINGS if key in previous}
settings.update({key: "0" for key in DISABLED_SETTINGS})
(DEST / "UserPreferences.plist").write_bytes(plistlib.dumps(settings))
verified = True
for name in copied:
    source = SOURCE / name
    files = list(source.rglob("*")) if source.is_dir() else [source]
    for file in files:
        if file.is_file():
            target = DEST / file.relative_to(SOURCE)
            verified &= hashlib.sha256(file.read_bytes()).digest() == hashlib.sha256(target.read_bytes()).digest()
report = {"raw_core_data_copy_verified": verified, "copied_components": len(copied), "core_settings_preserved": len(settings.keys() & CORE_SETTINGS), "personal_data_exported": False, "installed_into_test_profile": False}
(ROOT / "private/core-migration-staging/report.json").write_text(json.dumps(report, indent=2))
print(json.dumps(report))
if not verified: raise SystemExit(74)
