import argparse
import datetime
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import subprocess
import time

import project

PRIVATE=project.ROOT / "private"
SOURCE_TOOL=project.ROOT / "build/test-sources"
LSREGISTER=Path("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")


def sources(action="audit", identifiers=()):
    source=project.ROOT / "test_sources.swift"
    if not SOURCE_TOOL.exists() or SOURCE_TOOL.stat().st_mtime < source.stat().st_mtime:
        subprocess.run(["xcrun","swiftc",str(source),"-o",str(SOURCE_TOOL)],check=True,capture_output=True)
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
    if data.get("app")!=str(app) or data.get("profile")!=str(profile) or data.get("source_id")!=prefix+".inputmethod.pinyin":
        raise ValueError("Test descriptor identity or profile differs")
    if app.resolve()!=app or profile.resolve()!=profile:
        raise ValueError("Test application or profile redirects through a link")
    settings=app/"Contents/HaoGouSettings.app"
    for bundle,identifier in [(app,prefix+".inputmethod"),(settings,prefix+".preferences")]:
        if plistlib.loads((bundle/"Contents/Info.plist").read_bytes()).get("CFBundleIdentifier")!=identifier:
            raise ValueError("Test application contains a production identity")
    layout=root/"layout/HaoGouSettings.app"
    if layout.exists():
        if layout.resolve()!=layout or plistlib.loads((layout/"Contents/Info.plist").read_bytes()).get("CFBundleIdentifier")!=prefix+".preferences":
            raise ValueError("Layout application identity differs")
    payloads=[app]+([layout] if layout.exists() else [])+([profile] if profile.exists() else [])
    size=sum(p.stat().st_size for payload in payloads for p in payload.rglob("*") if p.is_file() and not p.is_symlink())
    return {"root":root,"namespace":namespace,"source":data["source_id"],"app":app,"settings":settings,"profile":profile,
            "payloads":payloads,"bytes":size,"modified":descriptor.stat().st_mtime}


def owned_processes(session, rows):
    prefixes=[str(session["app"])+"/",str(session["root"]/"layout/HaoGouSettings.app")+"/"]
    return [row for row in rows if row["uid"]==os.getuid() and any(row["program"].startswith(prefix) for prefix in prefixes)]


def agent_files(include_offline=False):
    labels=set()
    for root in session_roots():
        try:
            path=root/"session.json"
            if path.is_symlink():continue
            data=json.loads(path.read_text())
            namespace=data.get("namespace","")
            if re.fullmatch(r"HT[0-9]{3}",namespace) and data.get("app")==str(root/"HaoGouInput.app") and data.get("source_id")=="dev."+namespace.lower()+"t.inputmethod.pinyin":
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
        path.unlink()
    return len(targets)


def plan(keep=2,older_than_hours=12):
    found=[];skipped=0
    for root in session_roots():
        try:found.append(session_info(root.absolute()))
        except (ValueError,OSError,KeyError):skipped+=1
    state=sources();rows=processes();protected={s["root"] for s in sorted(found,key=lambda s:s["modified"],reverse=True)[:keep]}
    cutoff=time.time()-older_than_hours*3600
    cleanup=[]
    for item in found:
        item["running"]=len(owned_processes(item,rows))
        if item["root"] not in protected and item["modified"]<cutoff and not item["running"] and item["source"]!=state["current_source"]:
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
             "project_test_processes":sum(s["running"] for s in found),"project_zombies":len(ours),
             "unrelated_zombies":len(zombies)-len(ours),"test_input_sources":len(state["test_sources"]),
             "test_launch_agent_files":launch_agents,"current_input_source":state["current_source"],
             "verified_obsolete_test_agents":len(agent_files()),
             "obsolete_offline_agents":len(agent_files(True))-len(agent_files()),
             "personal_data_contents_read":False,"production_programs_modified":False}
    return cleanup,summary


def clean(keep=2,older_than_hours=12,include_offline=False):
    candidates,before=plan(keep,older_than_hours)
    test_agents_before=len(agent_files())
    agents_removed=clean_agents(include_offline)
    state=sources("disable",[s["source"] for s in candidates])
    if any(row.get("disable_status",0)!=0 for row in state["test_sources"]):
        raise RuntimeError("A test input source is active or could not be disabled; cleanup stopped")
    cleaned=0;removed_bytes=0;stopped=0
    for candidate in candidates:
        session=session_info(candidate["root"])
        if sources()["current_source"]==session["source"]:continue
        if owned_processes(session,processes()):continue
        if sources()["current_source"]==session["source"]:continue
        for app in [p for p in session["payloads"] if p.suffix==".app"]:
            result=subprocess.run([str(LSREGISTER),"-u",str(app)],capture_output=True)
            if result.returncode:raise RuntimeError("Test application deregistration failed; payload retained")
        for payload in session["payloads"]:
            if payload.resolve()!=payload:raise RuntimeError("Cleanup payload began redirecting")
            shutil.rmtree(payload)
        # Keep the HT directory reserved so cached source IDs cannot acquire a new profile.
        reserve=session["profile"].parent.parent
        reserve.mkdir(parents=True,exist_ok=True)
        (reserve/"haogou-test-reservation.json").write_text(json.dumps({"namespace":session["namespace"],"archived":True})+"\n")
        descriptor=session["root"]/"session.json"
        data=json.loads(descriptor.read_text());data.update(ready=False,archived=True,cleanup_utc=datetime.datetime.now(datetime.timezone.utc).isoformat())
        descriptor.write_text(json.dumps(data,ensure_ascii=False,indent=2)+"\n")
        cleaned+=1;removed_bytes+=session["bytes"]
    _,after=plan(keep,older_than_hours)
    result={"before":before,"after":after,"sessions_archived":cleaned,"logical_bytes_removed":removed_bytes,
            "obsolete_startup_agents_removed":agents_removed,
            "obsolete_test_agents_removed":min(test_agents_before,agents_removed),
            "obsolete_offline_agents_removed":max(0,agents_removed-test_agents_before),
            "project_processes_stopped":stopped,"reports_retained":True,"production_programs_modified":False,
            "personal_data_contents_read":False}
    path=project.ROOT.parent/"outputs"/("开发环境清理-"+project.CONFIG["version"]+"-"+str(time.time_ns())+".json")
    path.write_text(json.dumps(result,ensure_ascii=False,indent=2)+"\n")
    result["report"]=str(path)
    return result


if __name__=="__main__":
    parser=argparse.ArgumentParser(description="Inspect or archive proven synthetic test payloads, preserving reports, baselines and production data.")
    parser.add_argument("action",choices=["audit","clean"],nargs="?",default="audit")
    parser.add_argument("--keep",type=int,default=2)
    parser.add_argument("--older-than-hours",type=float,default=12)
    parser.add_argument("--include-offline-agent",action="store_true")
    args=parser.parse_args()
    if args.keep<1 or args.older_than_hours<0:parser.error("Keep at least one recent session and a nonnegative age")
    result=plan(args.keep,args.older_than_hours)[1] if args.action=="audit" else clean(args.keep,args.older_than_hours,args.include_offline_agent)
    print(json.dumps(result,ensure_ascii=False,indent=2))
