#!/usr/bin/env python3
"""按安装包路径采集 CPU、物理内存占用；不访问输入法用户数据。"""

import argparse
import ctypes as C
import datetime as dt
import fcntl
import json
import os
from pathlib import Path
import plistlib
import signal
import subprocess
import sys
import time


ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "outputs" / "resource-monitor"
BUNDLES = {
    "haogou": [Path("/Library/Input Methods/SGOffInput.app"),
               Path.home() / "Library/Input Methods/HaoGouInput.app"],
    "sogou": [Path("/Library/Input Methods/SogouInput.app")],
}


class Usage(C.Structure):
    _fields_ = [("uuid", C.c_uint8 * 16)] + [
        (name, C.c_uint64) for name in (
            "user", "system", "idle_wakeups", "interrupt_wakeups", "pageins",
            "wired", "resident", "footprint", "start", "exit")]


LIB = C.CDLL("/usr/lib/libproc.dylib", use_errno=True)
LIB.proc_listpids.argtypes = [C.c_uint32, C.c_uint32, C.c_void_p, C.c_int]
LIB.proc_listpids.restype = C.c_int
LIB.proc_pidpath.argtypes = [C.c_int, C.c_void_p, C.c_uint32]
LIB.proc_pidpath.restype = C.c_int
LIB.proc_pid_rusage.argtypes = [C.c_int, C.c_int, C.c_void_p]
LIB.proc_pid_rusage.restype = C.c_int


class Timebase(C.Structure):
    _fields_ = [("numer", C.c_uint32), ("denom", C.c_uint32)]


TIMEBASE = Timebase()
SYSTEM = C.CDLL("/usr/lib/libSystem.B.dylib")
SYSTEM.mach_timebase_info.argtypes = [C.POINTER(Timebase)]
SYSTEM.mach_timebase_info.restype = C.c_int
if SYSTEM.mach_timebase_info(C.byref(TIMEBASE)) != 0 or not TIMEBASE.denom:
    raise RuntimeError("cannot read CPU counter timebase")


def cpu_nanoseconds(value):
    # libproc 的 CPU 计数使用 Mach tick，Apple Silicon 上不能直接当成纳秒。
    return (value.user + value.system) * TIMEBASE.numer // TIMEBASE.denom


def timestamp():
    return dt.datetime.now(dt.timezone.utc).isoformat()


def save(path, value):
    temporary = path.with_suffix(".tmp")
    temporary.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n")
    temporary.replace(path)


def usage(pid):
    result = Usage()
    if LIB.proc_pid_rusage(pid, 0, C.byref(result)):
        raise OSError(C.get_errno(), "process resource read failed")
    return result


def snapshot(label):
    size = LIB.proc_listpids(1, 0, None, 0)
    if size <= 0:
        raise RuntimeError("process enumeration failed")
    pids = (C.c_int * (size // C.sizeof(C.c_int) + 1024))()
    size = LIB.proc_listpids(1, 0, pids, C.sizeof(pids))
    if size <= 0 or size >= C.sizeof(pids):
        raise RuntimeError("incomplete process enumeration")
    prefixes = [str(bundle) + "/" for bundle in BUNDLES[label]]
    result, errors = {}, 0
    for pid in pids[:size // C.sizeof(C.c_int)]:
        if pid <= 0:
            continue
        buffer = C.create_string_buffer(4096)
        if LIB.proc_pidpath(pid, buffer, len(buffer)) <= 0:
            continue
        path = os.fsdecode(buffer.value)
        if not any(path.startswith(prefix) for prefix in prefixes):
            continue
        try:
            current = usage(pid)
        except OSError:
            errors += 1
            continue
        result[(pid, current.start)] = {
            "pid": pid, "name": Path(path).name,
            "cpu_ns": cpu_nanoseconds(current),
            "memory_bytes": current.footprint,
        }
    return result, errors


def interval_sample(previous, current, elapsed, interval, errors):
    reason = None
    if errors:
        reason = "read_error"
    elif not current:
        reason = "no_target_process"
    elif previous is None:
        reason = "baseline"
    elif elapsed <= 0 or elapsed > interval * 2:
        reason = "sleep_or_sampling_gap"
    elif previous.keys() != current.keys():
        reason = "process_set_changed"
    delta = sum(value["cpu_ns"] - previous[key]["cpu_ns"]
                for key, value in current.items()) if reason is None else 0
    if delta < 0:
        reason = "counter_reset"
    return {
        "time_utc": timestamp(), "valid_seconds": elapsed if reason is None else 0,
        "cpu_percent": delta / 1e9 / elapsed * 100 if reason is None else None,
        "memory_mib": sum(p["memory_bytes"] for p in current.values()) / 1048576
                      if current and not errors else None,
        "skip_reason": reason, "processes": list(current.values()),
    }


def collect(args):
    folder = Path(args.directory)
    with (OUTPUT / (args.label + ".lock")).open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        versions = {}
        for bundle in BUNDLES[args.label]:
            info = bundle / "Contents/Info.plist"
            if info.exists():
                with info.open("rb") as stream:
                    data = plistlib.load(stream)
                versions[bundle.name] = {
                    key: data.get(key) for key in
                    ("CFBundleShortVersionString", "CFBundleVersion",
                     "HaoGouProjectVersion", "HaoGouProjectBuild")}
        started = time.time()
        metadata = {
            "label": args.label, "pid": os.getpid(), "started_utc": timestamp(),
            "deadline_utc": dt.datetime.fromtimestamp(started + args.hours * 3600,
                                                     dt.timezone.utc).isoformat(),
            "hours": args.hours, "interval_seconds": args.interval,
            "versions": versions, "cpu_basis": "100 percent = one CPU core",
            "memory_basis": "sum of ri_phys_footprint, MiB",
            "scope": "executables inside the selected installed app bundles",
            "idle_classification": "none; idle periods can be selected by time later",
        }
        save(folder / "session.json", metadata)
        state = {"status": "running", "samples": 0, "effective_seconds": 0.0,
                 "cpu_average_percent": None, "cpu_peak_percent": None,
                 "memory_average_mib": None, "memory_peak_mib": None}
        previous, previous_time = None, None
        cpu_weight, memory_weight = 0.0, 0.0
        stopping = False

        def stop(signum, frame):
            nonlocal stopping
            stopping = True

        signal.signal(signal.SIGTERM, stop)
        signal.signal(signal.SIGINT, stop)
        try:
            with (folder / "samples.jsonl").open("x", buffering=1) as stream:
                while time.time() < started + args.hours * 3600:
                    if stopping or (folder / "STOP").exists():
                        state["status"] = "stopped"
                        break
                    sample_started = time.monotonic()
                    current, errors = snapshot(args.label)
                    now = time.time()
                    elapsed = now - previous_time if previous_time is not None else 0
                    row = interval_sample(previous, current, elapsed, args.interval, errors)
                    stream.write(json.dumps(row, ensure_ascii=False) + "\n")
                    state["samples"] += 1
                    seconds = row["valid_seconds"]
                    if seconds:
                        state["effective_seconds"] += seconds
                        cpu_weight += row["cpu_percent"] * seconds
                        memory_weight += row["memory_mib"] * seconds
                        state["cpu_average_percent"] = cpu_weight / state["effective_seconds"]
                        state["memory_average_mib"] = memory_weight / state["effective_seconds"]
                        for key, value in (("cpu_peak_percent", row["cpu_percent"]),
                                           ("memory_peak_mib", row["memory_mib"])):
                            state[key] = max(state[key] or 0, value)
                    state["last_sample_utc"] = row["time_utc"]
                    state["last_skip_reason"] = row["skip_reason"]
                    save(folder / "status.json", state)
                    previous = current if not errors else None
                    previous_time = now
                    time.sleep(max(0, min(args.interval - (time.monotonic() - sample_started),
                                          started + args.hours * 3600 - time.time())))
                else:
                    state["status"] = "completed"
        except Exception as error:
            state["status"] = "failed"
            state["error"] = str(error)
            raise
        finally:
            state["ended_utc"] = timestamp()
            save(folder / "status.json", state)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["start", "collect", "status", "stop"])
    parser.add_argument("--label", choices=BUNDLES, default="haogou")
    parser.add_argument("--hours", type=float, default=24)
    parser.add_argument("--interval", type=float, default=5)
    parser.add_argument("--directory")
    args = parser.parse_args()
    if args.hours <= 0 or args.interval <= 0:
        parser.error("hours and interval must be positive")
    os.umask(0o077)
    if args.action == "start":
        OUTPUT.mkdir(parents=True, exist_ok=True)
        with (OUTPUT / (args.label + ".lock")).open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        folder = OUTPUT / (args.label + "-" + dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%S%fZ"))
        folder.mkdir()
        with (folder / "worker.log").open("w") as log:
            process = subprocess.Popen([
                sys.executable, str(Path(__file__).resolve()), "collect", "--label", args.label,
                "--hours", str(args.hours), "--interval", str(args.interval), "--directory", str(folder)
            ], stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)
        time.sleep(1)
        if process.poll() is not None or not (folder / "status.json").exists():
            raise RuntimeError("collector failed to start; inspect " + str(folder / "worker.log"))
        print(json.dumps({"directory": str(folder), "pid": process.pid}, ensure_ascii=False))
    elif args.action == "collect":
        collect(args)
    else:
        if not args.directory:
            parser.error("--directory is required")
        folder = Path(args.directory).resolve()
        if folder.parent != OUTPUT or not (folder / "session.json").is_file():
            parser.error("directory must be a resource-monitor session")
        if args.action == "stop":
            (folder / "STOP").touch()
        print((folder / "status.json").read_text())


if __name__ == "__main__":
    main()
