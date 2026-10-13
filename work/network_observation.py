import argparse
import datetime
import json
from pathlib import Path
import subprocess
import time

import project
from test_session import TestSession


def pids(identifiers):
    code='import AppKit; import Foundation; let ids=Array(CommandLine.arguments.dropFirst()); let values=ids.flatMap{NSRunningApplication.runningApplications(withBundleIdentifier:$0)}.map{$0.processIdentifier}; print(String(data:try! JSONSerialization.data(withJSONObject:values),encoding:.utf8)!)'
    return json.loads(subprocess.check_output(["xcrun", "swift", "-e", code, *identifiers], text=True))


def snapshot(process_ids):
    if not process_ids: return {"available": True, "processes": 0, "tcp_sockets": 0, "udp_sockets": 0}
    result=subprocess.run(["lsof", "-nP", "-a", "-p", ",".join(map(str,process_ids)), "-i", "-FP"],capture_output=True,text=True,timeout=10)
    if result.stderr.strip() or result.returncode not in [0,1]:
        return {"available": False, "reason": "socket listing unavailable"}
    protocols=[line[1:] for line in result.stdout.splitlines() if line.startswith("P")]
    return {"available": True, "processes": len(process_ids), "tcp_sockets": protocols.count("TCP"), "udp_sockets": protocols.count("UDP")}


def main():
    parser=argparse.ArgumentParser(description="后台观察指定输入法进程的套接字数量，不记录地址、流量内容或输入文字。")
    parser.add_argument("--duration",type=int,default=30)
    parser.add_argument("--interval",type=int,default=5)
    parser.add_argument("--session",help="只观察此隔离测试会话")
    args=parser.parse_args()
    if not 1<=args.duration<=86400 or not 1<=args.interval<=60: raise SystemExit("Observation bounds are invalid")
    if args.session:
        session=TestSession.load(args.session);identifiers=[session.bundle_id,session.settings_id]
    else:
        identifiers=["dev.haogou.inputmethod","dev.haogou.preferences","dev.sgoff.inputmethod.sogou","dev.sgoff.SGOffPreference"]
    path=project.ROOT/"private"/("network-observation-"+str(time.time_ns())+".json")
    rows=[];deadline=time.monotonic()+args.duration
    while True:
        row=snapshot(pids(identifiers));row["time_utc"]=datetime.datetime.now(datetime.timezone.utc).isoformat();rows.append(row)
        remaining=deadline-time.monotonic()
        if remaining<=0: break
        time.sleep(min(args.interval,remaining))
    result={"scope":"selected input-method processes only","samples":rows,"payload_or_addresses_recorded":False,"limitations":["socket snapshots can miss short-lived connections","does not attribute delegated traffic through system daemons or proxies","does not replace packet-level multi-hour offline acceptance"]}
    path.write_text(json.dumps(result,ensure_ascii=False,indent=2)+"\n")
    print(json.dumps({"samples":len(rows),"available":all(r["available"] for r in rows),"max_tcp_sockets":max((r.get("tcp_sockets",0) for r in rows),default=0),"max_udp_sockets":max((r.get("udp_sockets",0) for r in rows),default=0),"report":str(path)},ensure_ascii=False))


if __name__=="__main__":main()
