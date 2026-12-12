#!/usr/bin/env python3
"""Measure the running app and whole-Mac battery state without changing either."""

import argparse
import csv
import ctypes
import datetime
import json
import pathlib
import plistlib
import subprocess
import tempfile
import time


class Usage(ctypes.Structure):
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [
        (name, ctypes.c_uint64)
        for name in (
            "user_time", "system_time", "idle_wakeups", "interrupt_wakeups",
            "pageins", "wired_size", "resident_size", "footprint", "start", "exit",
            "child_user_time", "child_system_time", "child_idle_wakeups",
            "child_interrupt_wakeups", "child_pageins", "child_elapsed",
            "disk_read", "disk_written",
        )
    ]


class MachTimebase(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]


def seconds_per_tick():
    timebase = MachTimebase()
    system = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
    if system.mach_timebase_info(ctypes.byref(timebase)) != 0 or not timebase.denom:
        raise RuntimeError("Mach timebase unavailable.")
    return timebase.numer / timebase.denom / 1e9


def battery():
    raw = subprocess.check_output(["/usr/sbin/ioreg", "-a", "-r", "-c", "AppleSmartBattery"])
    records = plistlib.loads(raw)
    if not records:
        return {}
    return {key: records[0].get(key) for key in (
        "ExternalConnected", "IsCharging", "CurrentCapacity", "MaxCapacity",
        "AppleRawCurrentCapacity", "AppleRawMaxCapacity", "Voltage", "Amperage",
        "InstantAmperage", "Temperature",
    )}


def process_counters(lib, pid, tick_seconds):
    usage = Usage()
    if lib.proc_pid_rusage(pid, 2, ctypes.byref(usage)) != 0:
        raise RuntimeError(f"Process {pid} exited or its counters are unavailable.")
    return {
        "started": usage.start,
        "cpu_seconds": (usage.user_time + usage.system_time) * tick_seconds,
        "child_cpu_seconds": (usage.child_user_time + usage.child_system_time) * tick_seconds,
        "idle_wakeups": usage.idle_wakeups + usage.child_idle_wakeups,
        "rss_mib": usage.resident_size / 1048576,
        "footprint_mib": usage.footprint / 1048576,
    }


def sample(lib, pid, tick_seconds, filter_pid=None):
    result = {
        "at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "monotonic": time.monotonic(),
        **process_counters(lib, pid, tick_seconds),
    }
    if filter_pid:
        result["filter"] = process_counters(lib, filter_pid, tick_seconds)
    result["battery"] = battery()
    return result


def process_summary(samples, elapsed):
    first, last = samples[0], samples[-1]
    if any(item["started"] != first["started"] for item in samples):
        raise RuntimeError("The measured process restarted. Discard this sample.")
    cpu = last["cpu_seconds"] - first["cpu_seconds"]
    child_cpu = last["child_cpu_seconds"] - first["child_cpu_seconds"]
    return {
        "app_cpu_seconds": cpu,
        "terminated_helper_cpu_seconds": child_cpu,
        "average_cpu_percent_of_one_core": (cpu + child_cpu) / elapsed * 100,
        "idle_wakeups_per_second": (last["idle_wakeups"] - first["idle_wakeups"]) / elapsed,
        "peak_rss_mib": max(item["rss_mib"] for item in samples),
        "peak_footprint_mib": max(item["footprint_mib"] for item in samples),
    }


def traffic_summary(stream, pid, seconds):
    rows = csv.reader(stream)
    columns = next(rows, [])
    if not {"bytes_in", "bytes_out"}.issubset(columns):
        raise RuntimeError("nettop did not supply byte counters.")
    inbound, outbound = columns.index("bytes_in"), columns.index("bytes_out")
    values = []
    for row in rows:
        if len(row) <= max(inbound, outbound) or not any(field.endswith(f".{pid}") for field in row):
            continue
        values.append((int(row[inbound]), int(row[outbound])))
    if len(values) != seconds + 1:
        raise RuntimeError("Incomplete nettop samples. Use the PID of a process with continuous traffic.")
    # Delta mode starts with a cumulative snapshot.
    received = sum(pair[0] for pair in values[1:])
    sent = sum(pair[1] for pair in values[1:])
    return {
        "seconds": seconds,
        "received_bytes": received,
        "sent_bytes": sent,
        "received_mbps": received * 8 / seconds / 1e6,
        "sent_mbps": sent * 8 / seconds / 1e6,
        "scope": "Observed traffic for one process only. Excludes other apps and separate helper processes.",
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pid", type=int, required=True)
    parser.add_argument("--filter-pid", type=int, help="Record a separate network filter process's CPU and memory")
    parser.add_argument("--traffic-pid", type=int, help="Passively measure a selected app's throughput with nettop")
    parser.add_argument("--seconds", type=int, default=600)
    parser.add_argument("--output", type=pathlib.Path, required=True)
    args = parser.parse_args()
    if args.seconds < 1 or args.seconds > 3600:
        parser.error("--seconds must be between 1 and 3600")
    pids = [pid for pid in (args.pid, args.filter_pid, args.traffic_pid) if pid is not None]
    if any(pid < 1 for pid in pids) or len(pids) != len(set(pids)):
        parser.error("process IDs must be positive and distinct")
    lib = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
    lib.proc_pid_rusage.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_void_p]
    lib.proc_pid_rusage.restype = ctypes.c_int
    args.output.parent.mkdir(parents=True, exist_ok=True)
    tick_seconds = seconds_per_tick()
    if not args.traffic_pid:
        measure(args, lib, tick_seconds)
        return
    with tempfile.TemporaryFile(mode="w+t", encoding="utf-8") as traffic:
        command = ["/usr/bin/nettop", "-n", "-P", "-x", "-d", "-p", str(args.traffic_pid),
                   "-J", "bytes_in,bytes_out", "-s", "1", "-L", str(args.seconds + 1)]
        with subprocess.Popen(command, stdout=traffic) as process:
            try:
                measure(args, lib, tick_seconds, process, traffic)
            finally:
                if process.poll() is None:
                    process.kill()


def measure(args, lib, tick_seconds, process=None, traffic=None):
    first = sample(lib, args.pid, tick_seconds, args.filter_pid)
    samples = [first]
    print(json.dumps({"started": first["at"], "pid": args.pid, "battery": first["battery"]}), flush=True)
    while time.monotonic() - first["monotonic"] < args.seconds:
        time.sleep(min(5, max(0, args.seconds - (time.monotonic() - first["monotonic"]))))
        samples.append(sample(lib, args.pid, tick_seconds, args.filter_pid))
        args.output.write_text(json.dumps({"samples": samples}, indent=2))
    last = samples[-1]
    elapsed = last["monotonic"] - first["monotonic"]
    result = {
        "elapsed_seconds": elapsed,
        **process_summary(samples, elapsed),
        "battery_only_samples": sum(item["battery"].get("ExternalConnected") is False for item in samples),
        "sample_count": len(samples),
        "battery_start": first["battery"],
        "battery_end": last["battery"],
        "battery_scope": "Whole Mac; battery consumption cannot be attributed to this app alone.",
    }
    if args.filter_pid:
        result["filter"] = process_summary([item["filter"] for item in samples], elapsed)
    if process is not None:
        if process.wait(timeout=10) != 0:
            raise RuntimeError("nettop failed to collect traffic counters.")
        traffic.seek(0)
        result["traffic"] = traffic_summary(traffic, args.traffic_pid, args.seconds)
    args.output.write_text(json.dumps({"summary": result, "samples": samples}, indent=2))
    print(json.dumps(result, indent=2), flush=True)


if __name__ == "__main__":
    main()
