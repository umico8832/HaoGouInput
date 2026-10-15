import json
import subprocess


def restore_source(session,original_source):
    code='import Carbon; import Foundation; let current=TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(); let raw=current.flatMap{TISGetInputSourceProperty($0,kTISPropertyInputSourceID)}; let active=raw.map{Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String} ?? ""; if active==CommandLine.arguments[1] { let f=[kTISPropertyInputSourceID as String:CommandLine.arguments[2]] as CFDictionary; if let list=TISCreateInputSourceList(f,true)?.takeRetainedValue() as? [TISInputSource],let source=list.first {TISSelectInputSource(source)} }'
    subprocess.run(["xcrun","swift","-e",code,session.source_id,original_source],check=True)


def register(session):
    if not session.foreground:
        raise ValueError("Input-source registration is restricted to foreground test sessions")
    session.validate()
    session.lease()
    code = '''import Carbon; import Foundation
let path=CommandLine.arguments[1], id=CommandLine.arguments[2]
let status=TISRegisterInputSource(URL(fileURLWithPath:path) as CFURL)
let current=TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
let raw=current.flatMap{TISGetInputSourceProperty($0,kTISPropertyInputSourceID)}
let original=raw.map{Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String} ?? ""
let filter=[kTISPropertyInputSourceID as String:id] as CFDictionary
let sources=TISCreateInputSourceList(filter,true)?.takeRetainedValue() as? [TISInputSource] ?? []
print(String(data:try! JSONSerialization.data(withJSONObject:["registration_status":status,"available":!sources.isEmpty,"current_source":original]),encoding:.utf8)!)'''
    result=json.loads(subprocess.check_output(["xcrun", "swift", "-e", code, str(session.app), session.source_id], text=True))
    if result["current_source"]!=session.source_id:
        path=session.root/"session.json";data=json.loads(path.read_text());data["restore_source_id"]=result["current_source"]
        path.write_text(json.dumps(data,ensure_ascii=False,indent=2)+"\n")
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
