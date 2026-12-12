import ctypes
import io
import os
from pathlib import Path
import resource
import runpy
import subprocess
import sys
import time
import unittest
from unittest.mock import patch


class FilterMeasurementTest(unittest.TestCase):
    def setUp(self):
        self.meter = runpy.run_path(str(Path(__file__).with_name("measure-runtime.py")))

    def test_filter_cpu_is_separate_and_pid_reuse_invalidates_the_result(self):
        counters = {"started": 1, "cpu_seconds": 2, "child_cpu_seconds": 1,
                    "idle_wakeups": 10, "rss_mib": 14, "footprint_mib": 18}
        last = dict(counters, cpu_seconds=3, idle_wakeups=20, footprint_mib=21)
        summary = self.meter["process_summary"]([counters, last], 10)
        self.assertEqual(summary["average_cpu_percent_of_one_core"], 10)
        self.assertEqual(summary["peak_footprint_mib"], 21)
        self.assertEqual(summary["idle_wakeups_per_second"], 1)
        with self.assertRaises(RuntimeError):
            self.meter["process_summary"]([counters, dict(last, started=2)], 10)

    def test_nettop_excludes_baseline_and_other_processes(self):
        data = """time,,bytes_in,bytes_out,
00:00:00,Test.42,9999999,500000,
00:00:01,Test.42,250000,125000,
00:00:01,Test.142,1234567,1234567,
00:00:02,Test.42,750000,125000,
"""
        result = self.meter["traffic_summary"](io.StringIO(data), 42, 2)
        self.assertEqual(result["received_mbps"], 4)
        self.assertEqual(result["sent_mbps"], 1)
        with self.assertRaises(RuntimeError):
            self.meter["traffic_summary"](io.StringIO(data), 42, 3)


class CPUTimeTest(unittest.TestCase):
    def test_mach_counters_match_process_and_child_cpu_clocks(self):
        meter = runpy.run_path(str(Path(__file__).with_name("measure-runtime.py")))
        sample = meter["sample"]
        lib = ctypes.CDLL("/usr/lib/libproc.dylib")
        tick = meter["seconds_per_tick"]()
        with patch.dict(sample.__globals__, battery=lambda: {}):
            before = sample(lib, os.getpid(), tick)
            start = time.process_time()
            while time.process_time() - start < 0.08:
                pass
            child_before = resource.getrusage(resource.RUSAGE_CHILDREN)
            workload = """import time
start = time.process_time()
while time.process_time() - start < 0.08:
    pass
"""
            subprocess.run([sys.executable, "-c", workload], check=True)
            child_after = resource.getrusage(resource.RUSAGE_CHILDREN)
            elapsed = time.process_time() - start
            after = sample(lib, os.getpid(), tick)
        child_cpu = child_after.ru_utime + child_after.ru_stime - child_before.ru_utime - child_before.ru_stime
        self.assertAlmostEqual(after["cpu_seconds"] - before["cpu_seconds"], elapsed, delta=0.02)
        self.assertAlmostEqual(after["child_cpu_seconds"] - before["child_cpu_seconds"], child_cpu, delta=0.02)


if __name__ == "__main__":
    unittest.main()
