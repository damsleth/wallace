#!/usr/bin/env python3
"""Offline synthetic R7 comparator tests: python3 scripts/t6040-test-r7-compare.py.

Uses temporary CSV files only; no lease, hardware access or persistent writes.
"""

import csv
import hashlib
import importlib.util
import plistlib
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).with_name("t6040-r7-compare.py")
HEADER = ("time_s", "voltage_uv", "current_ua", "charge_uah", "capacity_pct",
          "battery_c", "external", "charging", "die_c")


def capture(current=-1_000_000, *, times=None, capacity=78, charge_scale=1):
    times = list(range(0, 7201, 10)) if times is None else times
    charge = 4_000_000.0
    rows = []
    for t in times:
        if rows:
            charge += (t - rows[-1][0]) * (current + rows[-1][2]) / 2 / 3600 * charge_scale
        rows.append([t, 12_000_000, current, charge, capacity, 30, 0, 0, ""])
    return rows


class ComparisonTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.mac = Path(self.temp.name) / "mac.csv"
        self.linux = Path(self.temp.name) / "linux.csv"

    def compare(self, mac, linux, header=HEADER):
        for path, rows in ((self.mac, mac), (self.linux, linux)):
            with path.open("w", newline="") as f:
                writer = csv.writer(f)
                writer.writerow(header)
                writer.writerows(rows)
            digest = hashlib.sha256(path.read_bytes()).hexdigest()
            Path(f"{path}.complete").write_text(f"sha256 {digest}\n", encoding="ascii")
        return subprocess.run([sys.executable, str(SCRIPT), str(self.mac), str(self.linux)],
                              capture_output=True, text=True)

    def test_sampler_to_comparator_end_to_end(self):
        spec = importlib.util.spec_from_file_location("r7_sample", SCRIPT.with_name("t6040-r7-sample.py"))
        sampler = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(sampler)
        sysroot = Path(self.temp.name) / "sys"
        battery = sysroot / "class/power_supply/macsmc-battery"
        ac = sysroot / "class/power_supply/macsmc-ac"
        hwmon = sysroot / "class/hwmon/hwmon0"

        def put(path, value):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(str(value))

        put(ac / "online", 0)
        for name, value in {"status": "Discharging", "voltage_now": 12000000,
                            "current_now": -1000000, "capacity": 78, "temp": 300}.items():
            put(battery / name, value)
        put(hwmon / "name", "macsmc_hwmon")
        for i, label in enumerate((*sampler.DIES, *sampler.BATTERIES), 1):
            put(hwmon / f"temp{i}_label", label)
            put(hwmon / f"temp{i}_input", 30000)

        clock = [0]
        real_linux_sample = sampler.linux_sample

        def linux_sample(_, unit):
            clock[0] += 2  # Sensor reads take time before each timestamp.
            put(battery / "charge_counter", -1000 * (clock[0] - 2))
            return real_linux_sample(sysroot, unit)

        def ioreg(*args, **kwargs):
            clock[0] += 2
            data = {"Voltage": 12000, "InstantAmperage": (1 << 64) - 800,
                    "AppleRawCurrentCapacity": 4000 - round((clock[0] - 2) * 800 / 3600),
                    "CurrentCapacity": 78, "Temperature": 3000,
                    "ExternalConnected": False, "IsCharging": False}
            return subprocess.CompletedProcess(args, 0, plistlib.dumps([data]), b"")

        for name, output, options in (("macos", self.mac, ["--independent-die-monitor"]),
                                      ("linux", self.linux, ["--counter-unit", "raw-mC"])):
            clock[0] = 0
            with patch.object(sampler.sys, "argv", ["sample", name, *options, "--output", str(output)]), \
                 patch.object(sampler.signal, "signal"), \
                 patch.object(sampler.platform, "release", return_value="fixture-kernel"), \
                 patch.object(sampler.platform, "mac_ver", return_value=("fixture-macos", (), "")), \
                 patch.object(sampler.time, "monotonic", side_effect=lambda: clock[0]), \
                 patch.object(sampler.time, "sleep", side_effect=lambda seconds: clock.__setitem__(0, clock[0] + seconds)), \
                 patch.object(sampler, "linux_sample", side_effect=linux_sample), \
                 patch.object(sampler.subprocess, "run", side_effect=ioreg):
                self.assertEqual(sampler.main(), 0)
            with output.open(newline="") as stream:
                rows = list(csv.DictReader(stream))
            self.assertEqual(float(rows[0]["time_s"]), 0)
            self.assertGreaterEqual(float(rows[-1]["time_s"]), 7200)

        command = [sys.executable, str(SCRIPT), str(self.mac), str(self.linux)]
        result = subprocess.run(command, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn("macOS: 9.600000 W", result.stdout)
        self.assertIn("Linux: 12.000000 W", result.stdout)
        self.assertIn("end=2h", result.stdout)
        swapped = subprocess.run(command[:2] + [str(self.linux), str(self.mac)], capture_output=True, text=True)
        self.assertEqual(swapped.returncode, 2)
        self.assertIn("counter_unit does not match macOS", swapped.stderr)
        wrong_linux = subprocess.run(command[:2] + [str(self.mac), str(self.mac)], capture_output=True, text=True)
        self.assertEqual(wrong_linux.returncode, 2)
        self.assertIn("counter_unit does not match Linux", wrong_linux.stderr)

    def test_power_ratio_threshold_and_2h(self):
        linux = capture()
        for current, code, verdict in [(-800_000, 0, "numerical PASS"),
                                       (-799_999.99, 1, "numerical FAIL"),
                                       (-799_000, 1, "numerical FAIL"),
                                       (-801_000, 0, "numerical PASS")]:
            with self.subTest(current=current):
                result = self.compare(capture(current), linux)
                self.assertEqual(result.returncode, code, result.stderr)
                self.assertIn(verdict, result.stdout)
                self.assertIn("6600.000 s, end=2h", result.stdout)
                self.assertIn("independently verify", result.stdout)

    def test_start_band_and_matching_boundaries(self):
        for mac_pct, linux_pct, valid in [(75, 78, True), (80, 77, True),
                                          (74.99, 78, False), (80.01, 78, False),
                                          (75, 78.01, False), (78, 81, False)]:
            with self.subTest(mac=mac_pct, linux=linux_pct):
                result = self.compare(capture(capacity=mac_pct), capture(capacity=linux_pct))
                self.assertEqual(result.returncode, 0 if valid else 2, result.stderr)

    def test_charge_disagreement_boundary(self):
        for scale, valid in [(0.95, True), (1.05, True), (0.949, False), (1.051, False)]:
            with self.subTest(scale=scale):
                result = self.compare(capture(charge_scale=scale), capture())
                self.assertEqual(result.returncode, 0 if valid else 2, result.stderr)
                if not valid:
                    self.assertIn("exceeds 5%", result.stderr)

    def test_55_percent_end_and_short_capture(self):
        rows = capture(times=list(range(0, 1801, 10)))
        for row in rows:
            row[4] = 78 - 23 * row[0] / 1800
        result = self.compare(rows, rows)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("1200.000 s, end=55%", result.stdout)
        incomplete = capture(times=list(range(0, 1801, 10)))
        result = self.compare(incomplete, capture())
        self.assertEqual(result.returncode, 2)
        self.assertIn("before 2h or 55%", result.stderr)
        for row in incomplete:
            row[4] = max(55, 78 - 23 * row[0] / 600)
        result = self.compare(incomplete, capture())
        self.assertEqual(result.returncode, 2)
        self.assertIn("too short", result.stderr)

    def test_irregular_intervals_and_cutoff_interpolation(self):
        rows = capture(times=list(range(0, 7210, 13)))
        result = self.compare(rows, rows)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("12.000000 W, 22.000000 Wh, 6600.000 s, end=2h", result.stdout)
        early = capture(times=list(range(0, 1810, 13)))
        for row in early:
            row[4] = 78 - 23 * row[0] / 1800
        result = self.compare(early, early)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("1200.000 s, end=55%", result.stdout)

    def test_gap_boundary(self):
        rows = capture(times=list(range(0, 7201, 20)))
        result = self.compare(rows, rows)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_warmup_excluded(self):
        rows = capture()
        # A different warm-up power must not influence the measured average.
        for row in rows:
            if row[0] < 600:
                row[2] = -2_000_000
        result = self.compare(rows, capture())
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Pmac/Plinux = 1.000000", result.stdout)

    def test_invalid_measurements(self):
        cases = [
            ("gap", 1, 0, 21, "gap"),
            ("duplicate time", 1, 0, 0, "nonmonotonic"),
            ("nonfinite", 20, 1, "nan", "nonfinite"),
            ("invalid voltage", 20, 1, 0, "invalid measurement"),
            ("positive current", 20, 2, 1, "invalid measurement"),
            ("invalid capacity", 20, 4, -1, "invalid measurement"),
            ("out of band", 20, 4, 81, "upper band"),
            ("invalid boolean", 20, 6, 2, "invalid measurement"),
            ("external power", 20, 6, 1, "externally powered"),
            ("charging", 20, 7, 1, "externally powered"),
            ("battery limit", 20, 5, 45, "thermal limit"),
            ("die limit", 20, 8, 100, "thermal limit"),
            ("nonfinite die", 20, 8, "inf", "nonfinite"),
            ("die below absolute zero", 20, 8, -274, "invalid measurement"),
            ("start cold", 0, 5, 24.9, "temperature"),
            ("start hot", 0, 5, 35.1, "temperature"),
            ("counter increase", 20, 3, 5_000_000, "charge increased"),
        ]
        for name, row, column, value, reason in cases:
            with self.subTest(name=name):
                mac = capture()
                mac[row][column] = value
                result = self.compare(mac, capture())
                self.assertEqual(result.returncode, 2, result.stdout)
                self.assertIn(reason, result.stderr)
                self.assertNotIn("numerical PASS", result.stdout)

    def test_completion_marker_required_and_bound_to_csv(self):
        marker = Path(f"{self.mac}.complete")
        for case in ("missing", "malformed", "mismatch", "modified CSV"):
            with self.subTest(case=case):
                self.assertEqual(self.compare(capture(), capture()).returncode, 0)
                if case == "missing":
                    marker.unlink()
                elif case == "malformed":
                    marker.write_text("done\n")
                elif case == "mismatch":
                    marker.write_text("sha256 " + "0" * 64 + "\n")
                else:
                    with self.mac.open("a") as f:
                        f.write("\n")
                result = subprocess.run([sys.executable, str(SCRIPT), str(self.mac), str(self.linux)],
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode, 2)
                self.assertIn("completion", result.stderr)
                self.assertNotIn("numerical PASS", result.stdout)

    def test_abort_marker_invalidates_capture(self):
        rows = capture()
        rows.append(["ABORT"])
        result = self.compare(rows, capture())
        self.assertEqual(result.returncode, 2)
        self.assertIn("malformed row", result.stderr)

    def test_missing_and_duplicate_headers(self):
        for header in (HEADER[:-2], HEADER[:-1] + ("time_s",)):
            with self.subTest(header=header):
                result = self.compare(capture(), capture(), header=header)
                self.assertEqual(result.returncode, 2)
                self.assertIn("columns", result.stderr)

    def test_zero_discharge_is_invalid(self):
        result = self.compare(capture(0), capture())
        self.assertEqual(result.returncode, 2)
        self.assertIn("zero discharge", result.stderr)


if __name__ == "__main__":
    unittest.main()
