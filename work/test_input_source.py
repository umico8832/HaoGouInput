import json
from contextlib import contextmanager
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import time

from app_update import inventory
from deploy import current_source


LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
SYSTEM_RESOURCE_READERS = {"CursorUIViewService", "TextInputMenuAgent"}


@contextmanager
def running_input_method(session, trace=False):
    from test_session import stop_process
    if not session.foreground or not re.fullmatch(r"dev\.ht[0-9]{3}t\.inputmethod\.test", session.bundle_id):
        raise ValueError("Input-method startup is restricted to foreground HT identities")
    installed = install_registration_copy(session)
    executable = installed / "Contents/MacOS/HaoGouInput"
    environment = dict(os.environ, HAOGOU_TEST_QUIET_STARTUP="1")
    if trace:
        environment.update(DYLD_INSERT_LIBRARIES=str(session.compile_probe("keyboard-trace.dylib", ["frontend_trace.mm"])),
                           SGOFF_FRONTEND_REPORT=str(session.root / "keyboard-input-method.json"))
    with (session.root / "frontend-input-method.log").open("wb") as log:
        process = subprocess.Popen([str(executable)], env=environment, cwd=executable.parent,
                                   stdout=log, stderr=log, start_new_session=True)
    try:
        code = '''import AppKit
let pid=pid_t(CommandLine.arguments[1])!,path=CommandLine.arguments[2],bundle=CommandLine.arguments[3]
let deadline=Date().addingTimeInterval(5)
var ready=false
while Date()<deadline {
 if let app=NSRunningApplication(processIdentifier:pid),!app.isTerminated,
    app.executableURL?.path==path,app.bundleIdentifier==bundle,app.isFinishedLaunching {ready=true;break}
 RunLoop.current.run(until:Date().addingTimeInterval(0.05))
}
print(ready ? "true":"false")'''
        ready = subprocess.check_output(["xcrun", "swift", "-e", code, str(process.pid), str(executable), session.bundle_id], text=True).strip() == "true"
        if not ready or process.poll() is not None:
            raise RuntimeError("Isolated input method did not finish launching")
        startup = {"pid": process.pid, "finished_launching": ready, "executable": str(executable),
                   "started_by_controller": True, "diagnostic_trace": trace}
        yield startup
        startup["alive_through_test"] = process.poll() is None
    finally:
        stop_process(process)


def third_party_registration(session, action):
    session.validate()
    if not session.foreground or not re.fullmatch(r"dev\.ht[0-9]{3}t\.inputmethod\.test", session.bundle_id):
        raise ValueError("Third-party registration is restricted to foreground HT identities")
    marker = session.root / "third-party-registration.json"
    if marker.is_symlink():
        raise ValueError("Third-party registration marker must not redirect")
    return json.loads(subprocess.check_output([
        "xcrun", "swift", str(Path(__file__).with_name("test_input_source_preferences.swift")),
        action, session.bundle_id, session.source_id, str(marker)], text=True))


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
        opened = subprocess.run(["/usr/sbin/lsof", "-nP", "+c", "0", "-Fcn", "+D", str(target)], capture_output=True, text=True, timeout=5)
    except subprocess.TimeoutExpired:
        return {"removed": False, "reason": "open_file_check_timed_out"}
    # 系统光标与输入法菜单服务只读图标资源，要到注销才放手；挪进废纸篓不影响它们已打开的句柄，不算占用。
    holders = {line[1:] for line in opened.stdout.splitlines() if line.startswith("c")}
    if opened.returncode not in (0, 1) or (opened.returncode == 0 and not holders) or holders - SYSTEM_RESOURCE_READERS:
        return {"removed": False, "reason": "in_use_or_check_failed"}
    subprocess.run([LSREGISTER, "-u", str(target)], capture_output=True, check=True)
    # 废纸篓会重新登记 .app，连子目录里的也会。回收时只去掉包名后缀，保留签名内容。
    folder = Path(tempfile.mkdtemp(prefix=target.stem + "-retired-", dir=target.parent))
    retired = folder / target.stem
    try:
        target.rename(retired)
        subprocess.run(["/usr/bin/trash", str(folder)], check=True)
    except (OSError, subprocess.CalledProcessError):
        if retired.exists() and not os.path.lexists(target):
            retired.rename(target)
        if folder.is_dir() and not any(folder.iterdir()):
            folder.rmdir()
        raise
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
    third_party = third_party_registration(session, "prepare")
    subprocess.run([LSREGISTER, "-f", str(installed)], check=True, capture_output=True)
    probe = ["xcrun", "swift", str(Path(__file__).with_name("test_input_source_registration.swift")),
             str(installed), session.source_id]
    first = json.loads(subprocess.check_output([*probe, "register"], text=True))
    attempts = [first]
    if first["registration_status"] == 0 and not first["available"]:
        attempts.append(json.loads(subprocess.check_output([*probe, "rediscover"], text=True)))
    result = dict(first, available=attempts[-1]["available"], discovery_attempts=attempts)
    result["standard_directory_used"] = True
    result["third_party_registration"] = third_party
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
func value(_ s:TISInputSource,_ key:CFString)->AnyObject?{guard let p=TISGetInputSourceProperty(s,key) else{return nil};return Unmanaged<AnyObject>.fromOpaque(p).takeUnretainedValue()}
func list()->[TISInputSource]{
 var rows=[TISInputSource](),seen=Set<String>()
 let filters=[[kTISPropertyBundleID as String:bundle],[kTISPropertyInputSourceID as String:bundle],[kTISPropertyInputSourceID as String:id]]
 for filter in filters {
  for s in TISCreateInputSourceList(filter as CFDictionary,true)?.takeRetainedValue() as? [TISInputSource] ?? [] {
   guard let identity=value(s,kTISPropertyInputSourceID) as? String,[bundle,id].contains(identity),seen.insert(identity).inserted else {continue}
   rows.append(s)
  }
 }
 return rows
}
func snapshot()->[[String:Any]] {list().map{s in
 var row=[String:Any]()
 let keys:[(String,CFString)]=[("id",kTISPropertyInputSourceID),("bundle_id",kTISPropertyBundleID),("type",kTISPropertyInputSourceType),("mode_id",kTISPropertyInputModeID),("enabled",kTISPropertyInputSourceIsEnabled),("enable_capable",kTISPropertyInputSourceIsEnableCapable),("select_capable",kTISPropertyInputSourceIsSelectCapable),("selected",kTISPropertyInputSourceIsSelected)]
 for (name,key) in keys {row[name]=value(s,key) ?? NSNull()}
 return row
}}
let before=snapshot()
var statuses=[Int32]()
var registrationStatus:Int32?
if CommandLine.arguments[3] == "register" {
 registrationStatus=TISRegisterInputSource(URL(fileURLWithPath:CommandLine.arguments[4]) as CFURL)
 RunLoop.current.run(until:Date().addingTimeInterval(0.2))
}
if CommandLine.arguments[3] != "observe" {
for source in list() where value(source,kTISPropertyInputSourceID) as? String == bundle {statuses.append(TISEnableInputSource(source))}
RunLoop.current.run(until:Date().addingTimeInterval(0.2))
for source in list() where value(source,kTISPropertyInputSourceID) as? String == id {statuses.append(TISEnableInputSource(source))}
RunLoop.current.run(until:Date().addingTimeInterval(0.2))
}
let all=list(),parent=all.first{value($0,kTISPropertyInputSourceID) as? String == bundle},mode=all.first{value($0,kTISPropertyInputSourceID) as? String == id}
let parentEnabled=parent.flatMap{value($0,kTISPropertyInputSourceIsEnabled) as? Bool} ?? false
let modeEnabled=mode.flatMap{value($0,kTISPropertyInputSourceIsEnabled) as? Bool} ?? false
let selectable=mode.flatMap{value($0,kTISPropertyInputSourceIsSelectCapable) as? Bool} ?? false
print(String(data:try JSONSerialization.data(withJSONObject:["ready":modeEnabled && selectable,"parent_enabled":parentEnabled,"mode_enabled":modeEnabled,"select_capable":selectable,"enable_statuses":statuses,"registration_status":registrationStatus.map{$0 as Any} ?? NSNull(),"properties_before":before,"properties_after":snapshot()]),encoding:.utf8)!)'''
    def query(action):
        path = str(install_registration_copy(session)) if action == "register" else ""
        return json.loads(subprocess.check_output(["xcrun", "swift", "-e", code, session.bundle_id, session.source_id, action, path], text=True))
    deadline = time.monotonic() + 10
    attempts = []
    re_registered = False
    result = query("observe")
    while True:
        attempts.append(dict(result))
        if result["ready"]:
            # 刚登记的模式可能从后启动进程的 TIS 列表消失；在启动输入法前复查。
            time.sleep(2)
            result = query("observe")
            attempts.append(dict(result))
            if result["ready"]:
                break
        if time.monotonic() >= deadline:
            break
        time.sleep(0.2)
        action = "register" if not re_registered and not result["properties_after"] else "enable"
        re_registered |= action == "register"
        result = query(action)
    result["discovery_attempts"] = attempts
    return result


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
    result = {}
    try:
        result.update(remove_registration_copy(session))
    finally:
        if current_source() != session.source_id and (session.root / "third-party-registration.json").is_file():
            result["third_party_registration"] = third_party_registration(session, "restore")
    return result
