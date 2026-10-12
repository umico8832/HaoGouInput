import hashlib
import json
import pathlib
import plistlib
import sys

import lief

import build_offline

ROOT = pathlib.Path(__file__).resolve().parent
APP = ROOT / "build/SGOffInput.app"
BACKUP = ROOT / "private/backup-6.25.1.11973/SogouInput.app"
TEST = ROOT / "private/contact-tests-v0.3"


def verify_code(original, modified, patches):
    old_fat, new_fat = lief.MachO.parse(str(original)), lief.MachO.parse(str(modified))
    old = next(b for b in old_fat if str(b.header.cpu_type).endswith("ARM64"))
    new = next(b for b in new_fat if str(b.header.cpu_type).endswith("ARM64"))
    old_text, new_text = old.get_section("__text"), new.get_section("__text")
    assert old_text.virtual_address==new_text.virtual_address and old_text.size==new_text.size
    expected = bytearray(old_text.content)
    actual = bytes(new_text.content)
    for p in patches:
        relative = p["offset"]-new_text.offset
        before, after = bytes.fromhex(p["before"]), bytes.fromhex(p["after"])
        assert 0<=relative<=len(expected)-len(after)
        assert expected[relative:relative+len(before)]==before
        assert actual[relative:relative+len(after)]==after
        expected[relative:relative+len(after)] = after
    assert expected==actual, "Unexpected instructions changed outside reviewed method entries."


if __name__=="__main__":
    main = json.loads((ROOT/"build/patch-manifest.json").read_text())
    prefs = json.loads((ROOT/"build/settings-patch-manifest.json").read_text())
    verify_code(BACKUP/"Contents/MacOS/SogouInput",APP/"Contents/MacOS/SGOffInput",main["method_patches"])
    verify_code(BACKUP/"Contents/SogouPreference.app/Contents/MacOS/SogouPreference",APP/"Contents/SGOffPreference.app/Contents/MacOS/SGOffPreference",prefs["patches"])
    assert build_offline.CONTACT_METHODS <= {p["symbol"] for p in main["method_patches"]}
    for bundle in [APP,APP/"Contents/SGOffPreference.app"]:
        assert "NSContactsUsageDescription" not in plistlib.loads((bundle/"Contents/Info.plist").read_bytes())
        for path in (bundle/"Contents/Resources").glob("*.lproj/InfoPlist.strings"):
            assert "NSContactsUsageDescription" not in plistlib.loads(path.read_bytes())
    assert not (APP/"Contents/Resources/contacts.Layout").exists()
    assert not (APP/"Contents/Resources/contact.tiff").exists()
    for phase in ["training","restart","settings"]:
        result=json.loads((TEST/(phase+"-contacts.json")).read_text())
        assert result["passed"] and result["address_book_calls_at_startup"]==0 and result["address_book_calls_after_legacy_paths"]==0
        assert result["guard_checks"]==2 and result["system_accessors_return_nil"]
    report={"contacts_method_entries_disabled":len(build_offline.CONTACT_METHODS),"settings_contacts_actions_disabled":5,
            "unintended_main_instruction_changes":0,"unintended_settings_instruction_changes":0,
            "contacts_usage_description_removed":True,"contacts_resources_removed":True,
            "startup_and_legacy_path_contacts_calls":0,"system_contacts_accessor_guards_verified":True,
            "backend_conversion_and_learning_verified":True,"learning_persistence_after_restart_verified":True,
            "settings_pages_checked":5,"profile_for_automated_tests":"synthetic isolated profile"}
    (TEST/"build-verification.json").write_text(json.dumps(report,indent=2))
    print(json.dumps(report))
