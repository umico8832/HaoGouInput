import argparse
import contextlib
import datetime
import fcntl
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import time

import build_input_source_guard as guard_build
import project
import development_retention as retention

PRIVATE=project.ROOT / "private"
SOURCE_TOOL=project.ROOT / "build/test-sources"
REPORTS_KEPT=5
LSREGISTER=Path("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")


def sources(action="audit", identifiers=()):
    source=project.ROOT / "test_sources.swift"
    if not SOURCE_TOOL.exists() or SOURCE_TOOL.stat().st_mtime < source.stat().st_mtime:
        return json.loads(subprocess.check_output(["xcrun","swift",str(source),action,*identifiers],text=True))
    return json.loads(subprocess.check_output([str(SOURCE_TOOL),action,*identifiers],text=True))


def processes():
    rows=[]
    output=subprocess.check_output(["ps","-axo","pid=,ppid=,uid=,stat=,comm="],text=True)
    for line in output.splitlines():
        values=line.strip().split(None,4)
        if len(values)==5:
            rows.append(dict(pid=int(values[0]),ppid=int(values[1]),uid=int(values[2]),state=values[3],program=values[4]))
    return rows


def session_roots():
    roots=list(PRIVATE.glob("*/session.json"))
    roots+=list(PRIVATE.glob("build-policy-test-*/work/private/*/session.json"))
    return sorted(p.parent for p in roots if not p.is_symlink())


def session_info(root):
    root=Path(root)
    if root.resolve()!=root.absolute() or PRIVATE.resolve() not in root.resolve().parents:
        raise ValueError("Test root redirects outside the private workspace")
    descriptor=root/"session.json"
    if descriptor.is_symlink() or descriptor.stat().st_size>131072:
        raise ValueError("Invalid test descriptor")
    data=json.loads(descriptor.read_text())
    namespace=data.get("namespace","")
    if not re.fullmatch(r"HT[0-9]{3}",namespace) or not data.get("ready") or data.get("archived"):
        raise ValueError("Unfinished or archived test session")
    app=root/"HaoGouInput.app"
    profile=Path.home()/"Library/Application Support"/namespace/"InputMethod"/(namespace+"PY")
    prefix="dev."+namespace.lower()+"t"
    bundle_id=prefix+(".inputmethod.test" if data.get("identity_schema")==2 else ".inputmethod")
    if data.get("app")!=str(app) or data.get("profile")!=str(profile) or data.get("source_id")!=bundle_id+".pinyin":
        raise ValueError("Test descriptor identity or profile differs")
    if app.resolve()!=app or profile.resolve()!=profile:
        raise ValueError("Test application or profile redirects through a link")
    registered=Path.home()/"Library/Input Methods"/("HaoGouTest"+namespace+".app")
    if registered.exists() or registered.is_symlink():
        raise ValueError("Stop and remove the registered test copy before archiving its session")
    settings=app/"Contents/HaoGouSettings.app"
    for bundle,identifier in [(app,bundle_id),(settings,prefix+".preferences")]:
        if bundle.resolve()!=bundle or (bundle/"Contents/Info.plist").resolve()!=bundle/"Contents/Info.plist":
            raise ValueError("Test bundle identity redirects through a link")
        if plistlib.loads((bundle/"Contents/Info.plist").read_bytes()).get("CFBundleIdentifier")!=identifier:
            raise ValueError("Test application contains a production identity")
    layout=root/"layout/HaoGouSettings.app"
    if layout.exists():
        if layout.resolve()!=layout or plistlib.loads((layout/"Contents/Info.plist").read_bytes()).get("CFBundleIdentifier")!=prefix+".preferences":
            raise ValueError("Layout application identity differs")
    payloads=[app]+([layout] if layout.exists() else [])+([profile] if profile.exists() else [])
    size=sum(p.stat().st_size for payload in payloads for p in payload.rglob("*") if p.is_file() and not p.is_symlink())
    return {"root":root,"namespace":namespace,"source":data["source_id"],"app":app,"settings":settings,"profile":profile,
            "payloads":payloads,"bytes":size,"modified":descriptor.stat().st_mtime,"owner_pid":data.get("owner_pid")}


def owned_processes(session, rows):
    prefixes=[str(session["app"])+"/",str(session["root"]/"layout/HaoGouSettings.app")+"/",
              str(Path.home()/"Library/Input Methods"/("HaoGouTest"+session["namespace"]+".app"))+"/",
              str(project.ROOT/"build/input-source-guard/HaoGouInputGuardDevelopment.app")+"/"]
    return [row for row in rows if row["uid"]==os.getuid() and any(row["program"].startswith(prefix) for prefix in prefixes)]


def agent_files(include_offline=False):
    labels=set()
    for root in session_roots():
        try:
            path=root/"session.json"
            if path.is_symlink():continue
            data=json.loads(path.read_text())
            namespace=data.get("namespace","")
            suffix=".inputmethod.test.pinyin" if data.get("identity_schema")==2 else ".inputmethod.pinyin"
            if re.fullmatch(r"HT[0-9]{3}",namespace) and data.get("app")==str(root/"HaoGouInput.app") and data.get("source_id")=="dev."+namespace.lower()+"t"+suffix:
                labels.add("dev."+namespace.lower()+".SogouTaskManager")
        except (ValueError,OSError):pass
    found=[]
    if include_offline:labels.update({"dev.sgoff.SogouTaskManager","dev.haogou.SogouTaskManager"})
    folder=Path.home()/"Library/LaunchAgents"
    for label in labels:
        path=folder/(label+".plist")
        if not path.is_file() or path.is_symlink():continue
        data=plistlib.loads(path.read_bytes())
        program=data.get("Program") or (data.get("ProgramArguments") or [""])[0]
        expected="/Library/Input Methods/SGOffInput.app/Contents/SogouTaskManager.app/Contents/MacOS/SogouTaskManager"
        if data.get("Label")==label and program==expected and not Path(program).exists():
            found.append((path,label))
    return found


def clean_agents(include_offline=False):
    if include_offline:
        info=plistlib.loads(Path("/Library/Input Methods/SGOffInput.app/Contents/Info.plist").read_bytes())
        if tuple(map(int,info.get("HaoGouProjectVersion","0").split('.'))) < (0,5,4):
            raise RuntimeError("Upgrade the offline program before retiring its startup agent")
    targets=agent_files(include_offline)
    if not targets:return 0
    backup=PRIVATE/("retired-test-agents-"+str(time.time_ns()))
    backup.mkdir(mode=0o700)
    def loaded():
        result=subprocess.run(["launchctl","list"],capture_output=True,text=True,check=True)
        return {line.split()[-1] for line in result.stdout.splitlines() if line.split()}
    for path,label in targets:
        if label in loaded():
            subprocess.run(["launchctl","bootout","gui/"+str(os.getuid())+"/"+label],check=True,capture_output=True)
        if label in loaded():raise RuntimeError("Test startup service did not unload; file retained")
        if (path,label) not in agent_files(include_offline):raise RuntimeError("Startup file changed during cleanup")
        shutil.copy2(path,backup/path.name)
        retention.move_to_trash(path)
    return len(targets)


def owner_alive(session):
    pid=session.get("owner_pid")
    if not isinstance(pid,int) or pid<=0:return False
    try:os.kill(pid,0)
    except ProcessLookupError:return False
    except PermissionError:return True
    return True


def plan(keep=2,older_than_hours=0):
    found=[];skipped=0
    for root in session_roots():
        try:found.append(session_info(root.absolute()))
        except (ValueError,OSError,KeyError):skipped+=1
    state=sources();rows=processes();protected={s["root"] for s in sorted(found,key=lambda s:s["modified"],reverse=True)[:keep]}
    cutoff=time.time()-older_than_hours*3600
    cleanup=[]
    for item in found:
        item["running"]=len(owned_processes(item,rows))
        if item["root"] not in protected and item["modified"]<cutoff and not item["running"] and not owner_alive(item) and item["source"]!=state["current_source"]:
            cleanup.append(item)
    parents={r["pid"]:r for r in rows}
    zombies=[r for r in rows if "Z" in r["state"]]
    ours=[r for r in zombies if str(PRIVATE)+"/" in parents.get(r["ppid"],{}).get("program","")]
    launch_agents=[]
    for folder in [Path.home()/"Library/LaunchAgents",Path("/Library/LaunchAgents")]:
        if folder.is_dir():
            launch_agents += [p.name for p in folder.iterdir() if re.match(r"dev\.ht[0-9]{3}(t)?[.]",p.name)]
    summary={"validated_sessions":len(found),"unverified_or_archived_sessions_skipped":skipped,
             "cleanup_candidates":len(cleanup),"reclaimable_bytes":sum(s["bytes"] for s in cleanup),
             "project_test_processes":len({row["pid"] for s in found for row in owned_processes(s,rows)}),"project_zombies":len(ours),
             "unrelated_zombies":len(zombies)-len(ours),"test_input_sources":len(state["test_sources"]),
             "test_launch_agent_files":launch_agents,"current_input_source":state["current_source"],
             "verified_obsolete_test_agents":len(agent_files()),
             "obsolete_offline_agents":len(agent_files(True))-len(agent_files()),
             "personal_data_contents_read":False,"production_programs_modified":False}
    return cleanup,summary


@contextlib.contextmanager
def cleanup_lock():
    folder=project.ROOT/"build"
    folder.mkdir(parents=True,exist_ok=True)
    with (folder/".development-cleanup.lock").open("a") as lock:
        fcntl.flock(lock,fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield


def unregister_test_application(app):
    result = subprocess.run([str(LSREGISTER), "-u", str(app)], capture_output=True)
    if result.returncode == 0:
        return
    identifier = plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"]
    code = '''import CoreServices; import Foundation
var error: Unmanaged<CFError>?
let urls=LSCopyApplicationURLsForBundleIdentifier(CommandLine.arguments[1] as CFString,&error)?.takeRetainedValue() as? [URL]
let status=error.map{CFErrorGetCode($0.takeRetainedValue())} ?? 0
print(String(data:try! JSONSerialization.data(withJSONObject:["registered_here":urls?.contains{$0.standardizedFileURL.path==CommandLine.arguments[2]} ?? false,"query_status":status]),encoding:.utf8)!)'''
    state = json.loads(subprocess.check_output(["xcrun", "swift", "-e", code, identifier, str(app)], text=True, timeout=10))
    # 从未登记的前台预检副本也会返回 applicationNotFound；须经独立查询证明该路径未登记。
    if state.get("registered_here") is not False or state.get("query_status") not in (0, -10814):
        raise RuntimeError("Test application deregistration failed; payload retained: " + str(app))


def reset_test_permissions(app):
    # 会话专属权限需在程序挪走前重置。固定身份的授权由后续 HT 会话沿用。
    for info in [app/"Contents/Info.plist",*app.glob("Contents/Helpers/*.app/Contents/Info.plist")]:
        identifier=plistlib.loads(info.read_bytes()).get("CFBundleIdentifier","")
        if identifier == guard_build.FRONTEND_BUNDLE_ID:
            continue
        if re.fullmatch(r"dev\.ht[0-9]{3}t?\.[a-z.]+",identifier):
            subprocess.run(["tccutil","reset","All",identifier],capture_output=True)


def frontend_cleanup_apps(session):
    namespace = session["namespace"]
    prefix = "dev." + namespace.lower() + "t"
    apps = []
    for name, suffix in [("HaoGouGuardFrontend", "guardfrontend"), ("GuardFixture", "guardfixture"), ("GuardOutside", "guardoutside")]:
        app = session["app"] / "Contents/Helpers" / (name + ".app")
        if not app.exists() and not app.is_symlink():
            continue
        path = app / "Contents/Info.plist"
        if path.resolve() != path:
            raise RuntimeError("Frontend helper cleanup path redirects; payload retained")
        info = plistlib.loads(path.read_bytes())
        expected = {"CFBundleIdentifier": prefix + "." + suffix}
        if suffix == "guardfrontend" and info.get("CFBundleIdentifier") == guard_build.FRONTEND_BUNDLE_ID:
            directory = session["profile"].parent.parent / "guard-frontend"
            expected = guard_build.frontend_helper_identity(namespace, directory, prefix + ".inputmethod.test.pinyin")
            if session["source"] != expected["HaoGouGuardTargetSource"]:
                raise RuntimeError("Frontend helper cleanup requires a foreground HT session; payload retained")
        if any(info.get(key) != value for key, value in expected.items()):
            raise RuntimeError("Frontend helper cleanup identity differs; payload retained")
        apps.append(app)
    return apps


def release_namespaces():
    # 归档会话保留编号，是怕系统输入法列表里还挂着的旧测试源接到新资料上。测试源已不在系统列表、登记副本也已移走时编号放回复用，
    # 否则 HT001–HT999 会被占满，新测试会话建不出来。中断的会话要等创建它的进程结束一小时后才回收，避免碰到正在准备的会话。
    listed=[row["source_id"] for row in sources()["test_sources"]]
    released=[]
    for descriptor in PRIVATE.glob("HT[0-9][0-9][0-9]/session.json"):
        root=descriptor.parent
        namespace=root.name
        try:data=json.loads(descriptor.read_text())
        except (ValueError,OSError):continue
        if root.is_symlink() or data.get("namespace")!=namespace or (data.get("ready") and not data.get("archived")):continue
        if not data.get("archived") and (owner_alive(data) or descriptor.stat().st_mtime>time.time()-3600):continue
        if any(source.startswith("dev."+namespace.lower()) for source in listed):continue
        if (Path.home()/"Library/Input Methods"/("HaoGouTest"+namespace+".app")).exists():continue
        # 编号回收时一并撤掉系统应用登记、偏好设置和网络缓存，不在系统里留下指向废纸篓的测试程序。
        for app in root.rglob("*.app"):
            if not app.is_symlink():subprocess.run([str(LSREGISTER),"-u",str(app)],capture_output=True)
        prefix="dev."+namespace.lower()
        for preference in (Path.home()/"Library/Preferences").glob(prefix+"*.plist"):
            subprocess.run(["defaults","delete",preference.stem],capture_output=True)
        for path in [root,Path.home()/"Library/Application Support"/namespace,
                     *(Path.home()/"Library/Preferences").glob(prefix+"*.plist"),*(Path.home()/"Library/HTTPStorages").glob(prefix+"*")]:
            if path.exists() and not path.is_symlink():retention.move_to_trash(path)
        released.append(namespace)
    return released


def clean(keep=2,older_than_hours=0,include_offline=False):
    with cleanup_lock():
        return _clean(keep,older_than_hours,include_offline)


def _clean(keep,older_than_hours,include_offline):
    candidates,before=plan(keep,older_than_hours)
    test_agents_before=len(agent_files())
    agents_removed=clean_agents(include_offline)
    state=sources("disable",[s["source"] for s in candidates])
    if any(row.get("disable_status",0)!=0 for row in state["test_sources"]):
        raise RuntimeError("A test input source is active or could not be disabled; cleanup stopped")
    cleaned=0;removed_bytes=0;stopped=0;trashed=[];skipped=[]
    for candidate in candidates:
        session=session_info(candidate["root"])
        if session["modified"]!=candidate["modified"]:continue
        if sources()["current_source"]==session["source"]:continue
        if owned_processes(session,processes()) or owner_alive(session):continue
        if sources()["current_source"]==session["source"]:continue
        if not all(retention.unused(payload) for payload in session["payloads"]):
            skipped.append({"root":str(session["root"]),"reason":"open_files_or_check_incomplete"});continue
        applications = frontend_cleanup_apps(session) + [p for p in session["payloads"] if p.suffix == ".app"]
        for app in applications:
            reset_test_permissions(app)
            unregister_test_application(app)
        payloads=[]
        for payload in session["payloads"]:
            if payload.resolve()!=payload:raise RuntimeError("Cleanup payload began redirecting")
            payloads.append({"path":str(payload),"allocated_bytes":retention.allocated_bytes(payload)})
        for payload in payloads:
            retention.move_to_trash(Path(payload["path"]))
            trashed.append(payload)
        # Keep the HT directory reserved so cached source IDs cannot acquire a new profile.
        reserve=session["profile"].parent.parent
        reserve.mkdir(parents=True,exist_ok=True)
        (reserve/"haogou-test-reservation.json").write_text(json.dumps({"namespace":session["namespace"],"archived":True})+"\n")
        descriptor=session["root"]/"session.json"
        data=json.loads(descriptor.read_text());data.update(ready=False,archived=True,cleanup_utc=datetime.datetime.now(datetime.timezone.utc).isoformat())
        descriptor.write_text(json.dumps(data,ensure_ascii=False,indent=2)+"\n")
        cleaned+=1;removed_bytes+=session["bytes"]
    released=release_namespaces()
    retained_artifacts=retention.clean()
    _,after=plan(keep,older_than_hours)
    result={"before":before,"after":after,"sessions_archived":cleaned,"logical_bytes_removed":removed_bytes,
            "logical_bytes_moved_to_trash":removed_bytes,
            "obsolete_startup_agents_removed":agents_removed,
            "obsolete_test_agents_removed":min(test_agents_before,agents_removed),
            "obsolete_offline_agents_removed":max(0,agents_removed-test_agents_before),
            "project_processes_stopped":stopped,"production_programs_modified":False,
            "trashed_test_payloads":trashed,"namespaces_released":released,"skipped_test_sessions":skipped,"artifact_retention":retained_artifacts,
            "allocated_bytes_moved_to_trash":sum(p["allocated_bytes"] for p in trashed)+retained_artifacts["allocated_bytes_moved_to_trash"],
            "trash_emptied":False,
            "personal_data_contents_read":False}
    path=project.ROOT.parent/"outputs"/("开发环境清理-"+project.CONFIG["version"]+"-"+str(time.time_ns())+".json")
    path.write_text(json.dumps(result,ensure_ascii=False,indent=2)+"\n")
    # 清理报告只记这一次清了什么，看最新几份就够；旧报告挪进废纸篓，免得每次开发收尾都多一份。
    reports=sorted(path.parent.glob("开发环境清理-*.json"),key=lambda item:item.stat().st_mtime,reverse=True)
    for old in reports[REPORTS_KEPT:]:
        if not old.is_symlink():retention.move_to_trash(old)
    result["report"]=str(path)
    return result


def run_and_clean(command):
    if command and command[0]=="--":command=command[1:]
    if not command:raise ValueError("run requires a development command")
    status=subprocess.run(command).returncode
    try:
        result=clean()
        print(json.dumps({"development_cleanup_report":result["report"],
                          "allocated_bytes_moved_to_trash":result["allocated_bytes_moved_to_trash"],
                          "retained_artifacts":result.get("artifact_retention",{}).get("in_use_or_changed",[]),
                          "unverified_artifacts":result.get("artifact_retention",{}).get("skipped",[])},ensure_ascii=False))
    except (OSError,ValueError,RuntimeError,subprocess.SubprocessError) as error:
        print("开发收尾清理未完成："+str(error),file=sys.stderr)
        return status or 1
    return status


if __name__=="__main__":
    if len(sys.argv)>1 and sys.argv[1]=="run":
        raise SystemExit(run_and_clean(sys.argv[2:]))
    parser=argparse.ArgumentParser(description="Inspect or archive proven synthetic test payloads, preserving reports, baselines and production data.")
    parser.add_argument("action",choices=["audit","clean"],nargs="?",default="audit")
    parser.add_argument("--keep",type=int,default=2)
    parser.add_argument("--older-than-hours",type=float,default=0)
    parser.add_argument("--include-offline-agent",action="store_true")
    args=parser.parse_args()
    if args.keep<1 or args.older_than_hours<0:parser.error("Keep at least one recent session and a nonnegative age")
    result=plan(args.keep,args.older_than_hours)[1] if args.action=="audit" else clean(args.keep,args.older_than_hours,args.include_offline_agent)
    if args.action=="audit":result["artifact_retention"]=retention.plan()
    print(json.dumps(result,ensure_ascii=False,indent=2))
