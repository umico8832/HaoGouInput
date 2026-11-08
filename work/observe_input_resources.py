"""同时只读观察两个已运行输入法，不切换输入源或注入输入。"""

import argparse
import csv
import ctypes as C
import datetime as dt
import json
import os
from pathlib import Path
import subprocess
import threading
import time

import resource_monitor as monitor
from deploy import current_source


def summarize(rows):
    valid = [row for row in rows if row["valid_seconds"] > 0]
    seconds = sum(row["valid_seconds"] for row in valid)
    if not valid:
        return {"effective_seconds": 0}
    return {
        "effective_seconds": seconds, "samples": len(valid),
        "cpu_average_percent": sum(r["cpu_percent"] * r["valid_seconds"] for r in valid) / seconds,
        "cpu_peak_percent": max(r["cpu_percent"] for r in valid),
        "memory_average_mib": sum(r["memory_mib"] * r["valid_seconds"] for r in valid) / seconds,
        "memory_peak_mib": max(r["memory_mib"] for r in valid),
        "memory_first_mib": valid[0]["memory_mib"],
        "memory_last_mib": valid[-1]["memory_mib"],
    }


def network_reader(process, path, result):
    try:
        with path.open("x", buffering=1) as stream:
            for cells in csv.reader(process.stdout):
                if len(cells) >= 3 and cells[1:3] == ["bytes_in", "bytes_out"]:
                    result["frames"] += 1
                elif len(cells) >= 3 and cells[0]:
                    row = {"time_utc": monitor.timestamp(), "process": cells[0],
                           "bytes_in": int(cells[1]), "bytes_out": int(cells[2])}
                    result["process_rows"] += 1
                    stream.write(json.dumps(row) + "\n")
    except Exception as error:
        result["parse_error"] = str(error)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--seconds", type=int, default=600)
    args = parser.parse_args()
    if args.seconds < 2:
        parser.error("seconds must be at least two")
    os.umask(0o077)
    folder = args.output.resolve()
    if folder.parent != (monitor.ROOT / "outputs").resolve():
        parser.error("output must be a new direct child of outputs")
    folder.mkdir()
    graphics = C.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
    graphics.CGEventSourceSecondsSinceLastEventType.argtypes = [C.c_int, C.c_uint32]
    graphics.CGEventSourceSecondsSinceLastEventType.restype = C.c_double
    initial = {label: monitor.snapshot(label)[0] for label in ("haogou", "sogou")}
    if not all(initial.values()):
        raise RuntimeError("Both input methods must already be running; this observer will not launch them")
    pids = sorted({key[0] for group in initial.values() for key in group})
    result = {
        "status": "running", "started_utc": monitor.timestamp(),
        "duration_requested_seconds": args.seconds, "interval_seconds": 1,
        "scope": "simultaneous passive observation of existing processes, not controlled input benchmarking",
        "cpu_basis": "100 percent = one CPU core", "memory_basis": "sum of ri_phys_footprint in MiB",
        "initial_input_source": current_source(), "network_tracked_pids": pids,
        "key_events_posted": False, "network_pid_coverage_stable": True,
        "network": {"frames": 0, "process_rows": 0,
                    "scope": "nettop external interfaces; per-process byte summaries only; no packet contents or destination addresses"},
    }
    monitor.save(folder / "result.json", result)
    records = {label: [] for label in initial}
    prior = {label: None for label in initial}
    prior_wall = {label: None for label in initial}
    keeper = subprocess.Popen(["/usr/bin/caffeinate", "-i", "-w", str(os.getpid())])
    command = ["/usr/bin/nettop", "-P", "-n", "-x", "-L", str(args.seconds + 2),
               "-s", "1", "-J", "bytes_in,bytes_out", "-t", "external"]
    for pid in pids:
        command.extend(["-p", str(pid)])
    network_log = (folder / "network-errors.log").open("w")
    network = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=network_log, text=True)
    reader = threading.Thread(target=network_reader, args=(network, folder / "network.jsonl", result["network"]), daemon=True)
    reader.start()
    start = time.monotonic()
    try:
        with (folder / "samples.jsonl").open("x", buffering=1) as stream:
            for index in range(args.seconds + 1):
                due = start + index
                time.sleep(max(0, due - time.monotonic()))
                idle = graphics.CGEventSourceSecondsSinceLastEventType(1, 0xFFFFFFFF) >= 60
                present_pids = set()
                for label in initial:
                    snapshot, errors = monitor.snapshot(label)
                    wall = time.time()
                    elapsed = wall - prior_wall[label] if prior_wall[label] is not None else 0
                    row = monitor.interval_sample(prior[label], snapshot, elapsed, 1, errors)
                    row.update(label=label, system_idle_60s=idle)
                    records[label].append(row)
                    stream.write(json.dumps(row, ensure_ascii=False) + "\n")
                    prior[label], prior_wall[label] = (snapshot if not errors else None), wall
                    present_pids.update(key[0] for key in snapshot)
                if present_pids != set(pids):
                    result["network_pid_coverage_stable"] = False
                if index % 30 == 0:
                    result["observations_per_label"] = index + 1
                    monitor.save(folder / "result.json", result)
        result["status"] = "completed"
    except BaseException as error:
        result["status"] = "interrupted"
        result["error_type"] = type(error).__name__
        raise
    finally:
        if network.poll() is None:
            try:
                network.wait(timeout=5)
            except subprocess.TimeoutExpired:
                network.terminate()
        network.wait(timeout=5)
        reader.join(timeout=5)
        network_log.close()
        keeper.terminate()
        keeper.wait(timeout=5)
        result["network"]["returncode"] = network.returncode
        result["network"]["error_log_bytes"] = (folder / "network-errors.log").stat().st_size
        result["network"]["reader_finished"] = not reader.is_alive()
        result["summary"] = {label: summarize(rows) for label, rows in records.items()}
        result["idle_summary"] = {label: summarize([r for r in rows if r["system_idle_60s"]])
                                  for label, rows in records.items()}
        result["final_input_source"] = current_source()
        result["ended_utc"] = monitor.timestamp()
        monitor.save(folder / "result.json", result)
    print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
