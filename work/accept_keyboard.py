import json
import plistlib
import subprocess
import time

import deploy
import project


def main():
    installed=deploy.INSTALL
    query='import Carbon; import Foundation; let f=[kTISPropertyBundleID as String:"dev.haogou.inputmethod"] as CFDictionary; let a=TISCreateInputSourceList(f,true)?.takeRetainedValue() as? [TISInputSource] ?? []; func id(_ s:TISInputSource)->String { guard let p=TISGetInputSourceProperty(s,kTISPropertyInputSourceID) else { return "" }; return Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String }; for name in ["dev.haogou.inputmethod","dev.haogou.inputmethod.pinyin"] { if let s=a.first(where:{id($0)==name}) { TISEnableInputSource(s) } }; let ready=a.contains { s in guard id(s)=="dev.haogou.inputmethod.pinyin",let p=TISGetInputSourceProperty(s,kTISPropertyInputSourceIsEnabled) else { return false }; return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(p).takeUnretainedValue()) }; print(ready ? "available" : "missing")'
    if deploy.swift(query)!="available":
        raise SystemExit("New input source is not available in this login session; log in again before keyboard acceptance")
    selected=deploy.current_source()
    was_legacy=selected.startswith("dev.sgoff.")
    if was_legacy:
        deploy.swift('import Carbon; guard let s=TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() else { exit(3) }; exit(TISSelectInputSource(s)==0 ? 0 : 4)')
        time.sleep(1.5)
    stop='import AppKit; for id in ["dev.sgoff.inputmethod.sogou","dev.sgoff.SGOffPreference"] { for app in NSRunningApplication.runningApplications(withBundleIdentifier:id) { app.terminate() } }'
    deploy.swift(stop)
    disable='import Carbon; import Foundation; let f=[kTISPropertyBundleID as String:"dev.sgoff.inputmethod.sogou"] as CFDictionary; let a=TISCreateInputSourceList(f,true)?.takeRetainedValue() as? [TISInputSource] ?? []; for s in a { TISDisableInputSource(s) }'
    deploy.swift(disable)
    legacy_executables={'/Library/Input Methods/SGOffInput.app/Contents/MacOS/SGOffInput','/Library/Input Methods/SGOffInput.app/Contents/SGOffPreference.app/Contents/MacOS/SGOffPreference'}
    deadline=time.monotonic()+5
    while time.monotonic()<deadline:
        running=set(subprocess.check_output(['ps','-axo','comm='],text=True).splitlines())
        if not running & legacy_executables: break
        time.sleep(0.2)
    else: raise SystemExit('Legacy offline processes did not stop; keyboard test not started')
    if was_legacy: deploy.select_source(project.CONFIG['input_source_identifier'])
    root=project.ROOT
    executable=root/'build/ime_frontend_probe'
    subprocess.run(['xcrun','clang','-arch','arm64','-fobjc-arc','-framework','AppKit','-framework','Carbon',str(root/'ime_frontend_probe.m'),'-o',str(executable)],check=True)
    snapshot=project.PROFILE/'LocalInputStatistics.plist'
    before=plistlib.loads(snapshot.read_bytes()) if snapshot.exists() else {}
    path=root/'private'/('keyboard-v'+project.CONFIG['version']+'-'+str(time.time_ns())+'.json')
    subprocess.run([str(executable),str(installed),str(path)],check=True,timeout=30)
    result=json.loads(path.read_text())
    time.sleep(2)
    after=plistlib.loads(snapshot.read_bytes()) if snapshot.exists() else {}
    if before and after:
        total=after['total']-before['total']
        today=after['today']-(before['today'] if before['day']==after['day'] else 0)
        result['statistics_total_delta']=total
        result['statistics_today_delta']=today
        result['statistics_passed']=total==2 and today==2
    else:
        result['statistics_passed']=False
    result['passed']=result.get('passed',False) and result['statistics_passed']
    path.write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n')
    print(json.dumps({'keyboard_passed':result['passed'],'statistics_passed':result['statistics_passed'],'report':str(path)},ensure_ascii=False))
    if not result['passed']: raise SystemExit(1)


if __name__=='__main__': main()
