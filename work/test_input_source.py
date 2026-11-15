import json
from pathlib import Path
import plistlib
import subprocess

from app_update import inventory
from deploy import current_source


LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"


def registration_path(session):
    return Path.home() / "Library/Input Methods" / ("HaoGouTest" + session.namespace + ".app")


def install_registration_copy(session):
    session.validate()
    target = registration_path(session)
    if target.parent.resolve() != target.parent:
        raise ValueError("Test input method installation directory redirects through a link")
    marker = session.root / "registration-copy.json"
    if marker.is_symlink(): raise ValueError("Test registration marker redirects through a link")
    expected = inventory(session.app)
    if target.exists() or target.is_symlink():
        record = json.loads(marker.read_text()) if marker.is_file() else {}
        if target.is_symlink() or record.get("path") != str(target) or record.get("hashes") != expected or inventory(target) != expected:
            raise ValueError("Test installation path is occupied; refusing to replace it")
    else:
        marker.write_text(json.dumps({"path": str(target), "hashes": expected}, indent=2) + "\n")
        subprocess.run(["ditto", str(session.app), str(target)], check=True)
    if inventory(target) != expected: raise RuntimeError("Test registration copy differs from its isolated source")
    info = plistlib.loads((target / "Contents/Info.plist").read_bytes())
    if info.get("CFBundleIdentifier") != session.bundle_id: raise ValueError("Test registration identity mismatch")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(target)], check=True, capture_output=True)
    return target


def remove_registration_copy(session):
    target, marker = registration_path(session), session.root / "registration-copy.json"
    if not target.exists() and not target.is_symlink(): return {"removed": True, "reason": "absent"}
    if current_source() == session.source_id: return {"removed": False, "reason": "selected_test_source"}
    if target.is_symlink() or target.parent.resolve() != target.parent or marker.is_symlink():
        return {"removed": False, "reason": "redirected_path"}
    record = json.loads(marker.read_text()) if marker.is_file() else {}
    if record.get("path") != str(target) or record.get("hashes") != inventory(target):
        return {"removed": False, "reason": "ownership_or_hash_mismatch"}
    try:
        opened = subprocess.run(["/usr/sbin/lsof", "-nP", "-Fn", "+D", str(target)], capture_output=True, text=True, timeout=5)
    except subprocess.TimeoutExpired:
        return {"removed": False, "reason": "open_file_check_timed_out"}
    if opened.returncode not in (0, 1) or any(line.startswith("n" + str(target) + "/") for line in opened.stdout.splitlines()):
        return {"removed": False, "reason": "in_use_or_check_failed"}
    subprocess.run([LSREGISTER, "-u", str(target)], capture_output=True, check=True)
    subprocess.run(["/usr/bin/trash", str(target)], check=True)
    return {"removed": True, "reason": "verified_isolated_copy"}


def restore_source(session,original_source):
    code='import Carbon; import Foundation; let current=TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(); let raw=current.flatMap{TISGetInputSourceProperty($0,kTISPropertyInputSourceID)}; let active=raw.map{Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String} ?? ""; if active==CommandLine.arguments[1] { let f=[kTISPropertyInputSourceID as String:CommandLine.arguments[2]] as CFDictionary; if let list=TISCreateInputSourceList(f,true)?.takeRetainedValue() as? [TISInputSource],let source=list.first {TISSelectInputSource(source)} }'
    subprocess.run(["xcrun","swift","-e",code,session.source_id,original_source],check=True)


def register(session):
    if not session.foreground:
        raise ValueError("Input-source registration is restricted to foreground test sessions")
    session.validate()
    session.lease()
    installed = install_registration_copy(session)
    subprocess.run([LSREGISTER, "-f", str(installed)], check=True, capture_output=True)
    code = '''import Carbon; import Foundation
let path=CommandLine.arguments[1], id=CommandLine.arguments[2]
let status=TISRegisterInputSource(URL(fileURLWithPath:path) as CFURL)
RunLoop.current.run(until:Date().addingTimeInterval(1))
let current=TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
let raw=current.flatMap{TISGetInputSourceProperty($0,kTISPropertyInputSourceID)}
let original=raw.map{Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String} ?? ""
let filter=[kTISPropertyInputSourceID as String:id] as CFDictionary
let sources=TISCreateInputSourceList(filter,true)?.takeRetainedValue() as? [TISInputSource] ?? []
print(String(data:try! JSONSerialization.data(withJSONObject:["registration_status":status,"available":!sources.isEmpty,"current_source":original]),encoding:.utf8)!)'''
    result=json.loads(subprocess.check_output(["xcrun", "swift", "-e", code, str(installed), session.source_id], text=True))
    result["standard_directory_used"] = True
    if not result["available"]: result["registration_cleanup"] = remove_registration_copy(session)
    if result["current_source"]!=session.source_id:
        path=session.root/"session.json";data=json.loads(path.read_text());data["restore_source_id"]=result["current_source"]
        path.write_text(json.dumps(data,ensure_ascii=False,indent=2)+"\n")
    return result


def enable(session):
    if not session.foreground: raise ValueError("Only foreground test sessions may enable an input source")
    session.validate()
    code = '''import Carbon;import Foundation
let bundle=CommandLine.arguments[1],id=CommandLine.arguments[2]
func list()->[TISInputSource]{TISCreateInputSourceList([kTISPropertyBundleID as String:bundle] as CFDictionary,true)?.takeRetainedValue() as? [TISInputSource] ?? []}
func value(_ s:TISInputSource,_ key:CFString)->AnyObject?{guard let p=TISGetInputSourceProperty(s,key) else{return nil};return Unmanaged<AnyObject>.fromOpaque(p).takeUnretainedValue()}
var statuses=[Int32]()
for source in list() where value(source,kTISPropertyInputSourceID) as? String == bundle {statuses.append(TISEnableInputSource(source))}
RunLoop.current.run(until:Date().addingTimeInterval(0.2))
for source in list() where value(source,kTISPropertyInputSourceID) as? String == id {statuses.append(TISEnableInputSource(source))}
RunLoop.current.run(until:Date().addingTimeInterval(0.2))
let all=list(),parent=all.first{value($0,kTISPropertyInputSourceID) as? String == bundle},mode=all.first{value($0,kTISPropertyInputSourceID) as? String == id}
let parentEnabled=parent.flatMap{value($0,kTISPropertyInputSourceIsEnabled) as? Bool} ?? false
let modeEnabled=mode.flatMap{value($0,kTISPropertyInputSourceIsEnabled) as? Bool} ?? false
let selectable=mode.flatMap{value($0,kTISPropertyInputSourceIsSelectCapable) as? Bool} ?? false
print(String(data:try JSONSerialization.data(withJSONObject:["ready":modeEnabled && selectable,"parent_enabled":parentEnabled,"mode_enabled":modeEnabled,"select_capable":selectable,"enable_statuses":statuses]),encoding:.utf8)!)'''
    return json.loads(subprocess.check_output(["xcrun", "swift", "-e", code, session.bundle_id, session.source_id], text=True))


def stop(session):
    code = '''import AppKit; import Carbon; import Foundation
let id=CommandLine.arguments[1]
let current=TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
let raw=current.flatMap{TISGetInputSourceProperty($0,kTISPropertyInputSourceID)}
let active=raw.map{Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String} ?? ""
if active != id {
 for identifier in [CommandLine.arguments[2],CommandLine.arguments[3]] {for app in NSRunningApplication.runningApplications(withBundleIdentifier:identifier){app.terminate()}}
 let filter=[kTISPropertyBundleID as String:CommandLine.arguments[2]] as CFDictionary
 if let sources=TISCreateInputSourceList(filter,true)?.takeRetainedValue() as? [TISInputSource] {for source in sources {TISDisableInputSource(source)}}
}'''
    subprocess.run(["xcrun", "swift", "-e", code, session.source_id, session.bundle_id, session.settings_id], check=True)
    return remove_registration_copy(session)
