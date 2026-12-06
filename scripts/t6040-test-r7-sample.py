#!/usr/bin/env python3
"""Offline R7 capture fixtures; no device access or live subprocesses."""
import csv
import hashlib
from decimal import Decimal
import importlib.util
import io
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("r7_sample", Path(__file__).with_name("t6040-r7-sample.py"))
r7 = importlib.util.module_from_spec(spec)
spec.loader.exec_module(r7)


class SampleTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.sys = self.root / "sys"
        self.b = self.sys / "class/power_supply/macsmc-battery"
        self.ac = self.sys / "class/power_supply/macsmc-ac"
        self.hw = self.sys / "class/hwmon/hwmon7"
        self.put(self.ac / "online", "0")
        for name, value in {"status": "Discharging", "voltage_now": "12000000",
                            "current_now": "-500000", "charge_counter": "-3600",
                            "capacity": "78", "temp": "300"}.items():
            self.put(self.b / name, value)
        self.put(self.hw / "name", "macsmc_hwmon")
        for i, label in enumerate((*r7.DIES, *r7.BATTERIES), 1):
            self.put(self.hw / f"temp{i}_label", label)
            self.put(self.hw / f"temp{i}_input", "35000")
        self.plist = {"Voltage": 12000, "InstantAmperage": (1 << 64) - 501,
                      "AppleRawCurrentCapacity": 4000, "CurrentCapacity": 78,
                      "Temperature": 3000, "ExternalConnected": False, "IsCharging": False}

    def tearDown(self):
        self.tmp.cleanup()

    @staticmethod
    def put(path, value):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(value)

    def mac(self):
        return r7.macos_sample(plistlib.dumps([self.plist]))

    def test_plist_exact_unsigned_and_units(self):
        self.assertEqual(self.mac(), (12000000, -501000, 4000000, 78,
                                      Decimal(30), 0, 0, None))
        self.plist["InstantAmperage"] = -501
        self.assertEqual(self.mac()[1], -501000)
        self.plist["InstantAmperage"] = (1 << 63)
        self.assertEqual(self.mac()[1], -(1 << 63) * 1000)

    def test_plist_abort_safety_and_missing(self):
        for key, value in (("ExternalConnected", True), ("IsCharging", True),
                           ("Temperature", 4500), ("InstantAmperage", 2),
                           ("InstantAmperage", True), ("Voltage", None),
                           ("AppleRawCurrentCapacity", -1), ("ExternalConnected", 0)):
            with self.subTest(key=key, value=value):
                original = self.plist[key]
                if value is None:
                    del self.plist[key]
                else:
                    self.plist[key] = value
                with self.assertRaises(r7.Abort):
                    self.mac()
                self.plist[key] = original
        for data in (b"<plist>", plistlib.dumps([]), plistlib.dumps([self.plist, self.plist])):
            with self.assertRaises(r7.Abort):
                r7.macos_sample(data)

    def test_linux_counter_units_and_thermal_max(self):
        self.put(self.hw / "temp2_input", "90000")
        self.assertEqual(r7.linux_sample(self.sys, "raw-mC"),
                         (12000000, -500000, Decimal(-1000), 78, Decimal(35), 0, 0, Decimal(90)))
        self.assertEqual(r7.linux_sample(self.sys, "fixed-uAh")[2], Decimal(-3600))
        self.put(self.b / "charge_counter", "-1")
        self.assertAlmostEqual(r7.linux_sample(self.sys, "raw-mC")[2], Decimal(-5) / 18)
        zone = self.sys / "class/thermal/thermal_zone0"
        self.put(zone / "type", "gpu0-thermal")
        self.put(zone / "temp", "99000")
        self.assertEqual(r7.linux_sample(self.sys, "raw-mC")[-1], Decimal(99))
        self.put(zone / "temp", "100000")
        with self.assertRaises(r7.Abort):
            r7.linux_sample(self.sys, "raw-mC")
        (zone / "temp").unlink()
        with self.assertRaises(OSError):
            r7.linux_sample(self.sys, "raw-mC")

    def test_additional_exposed_die_is_not_only_telemetry(self):
        self.put(self.hw / "temp99_label", "GPU Tg04")
        self.put(self.hw / "temp99_input", "100000")
        with self.assertRaisesRegex(r7.Abort, "die temperature"):
            r7.linux_sample(self.sys, "raw-mC")

    def test_linux_fail_closed(self):
        cases = ((self.ac / "online", "1"), (self.ac / "online", "2"),
                 (self.b / "status", "Charging"), (self.b / "temp", "450"),
                 (self.b / "temp", "-401"), (self.b / "current_now", "1"),
                 (self.b / "voltage_now", "garbage"),
                 (self.hw / "temp2_input", "100000"),
                 (self.hw / f"temp{len(r7.DIES) + 1}_input", "45000"))
        for path, value in cases:
            with self.subTest(path=path, value=value):
                original = path.read_text()
                self.put(path, value)
                with self.assertRaises((r7.Abort, OSError)):
                    r7.linux_sample(self.sys, "raw-mC")
                self.put(path, original)
        (self.hw / "temp2_input").unlink()
        with self.assertRaises((r7.Abort, OSError)):
            r7.linux_sample(self.sys, "raw-mC")
        self.put(self.hw / "temp2_input", "35000")
        (self.hw / "temp2_label").unlink()
        with self.assertRaises(r7.Abort):
            r7.linux_sample(self.sys, "raw-mC")
        self.put(self.hw / "temp2_label", r7.DIES[1])
        self.put(self.hw / "temp999_label", r7.DIES[0])
        with self.assertRaises(r7.Abort):
            r7.linux_sample(self.sys, "raw-mC")

    def test_requires_die_attestation_and_counter_unit(self):
        out = self.root / "out.csv"
        for cmd in (["sample", "macos", "--output", str(out)],
                    ["sample", "linux", "--output", str(out)]):
            with self.subTest(cmd=cmd), patch.object(r7.sys, "argv", cmd), \
                 patch.object(r7.sys, "stderr", new_callable=io.StringIO), \
                 patch.object(r7.subprocess, "run", side_effect=AssertionError("live subprocess")), \
                 patch.object(r7.platform, "release", side_effect=AssertionError("live metadata")):
                with self.assertRaises(SystemExit) as result:
                    r7.main()
                self.assertEqual(result.exception.code, 2)
                self.assertFalse(out.exists())

    def test_capture_csv_without_live_access(self):
        out = self.root / "capture.csv"
        real_linux_sample = r7.linux_sample
        with patch.object(r7.sys, "argv", ["sample", "linux", "--counter-unit", "raw-mC",
                                          "--output", str(out), "--duration", "1"]), \
             patch.object(r7, "linux_sample", side_effect=lambda _, unit: real_linux_sample(self.sys, unit)), \
             patch.object(r7.signal, "signal"), \
             patch.object(r7.platform, "release", return_value="fixture-kernel"), \
             patch.object(r7.time, "monotonic", side_effect=[100, 101]), \
             patch.object(r7.time, "sleep"), \
             patch.object(r7.subprocess, "run", side_effect=AssertionError("live subprocess")):
            self.assertEqual(r7.main(), 0)
        with out.open(newline="") as f:
            rows = list(csv.DictReader(f))
        self.assertEqual(len(rows), 2)
        self.assertEqual(tuple(rows[0]), r7.HEADER)
        self.assertEqual((rows[0]["current_ua"], rows[0]["charge_uah"], rows[0]["die_c"],
                          rows[0]["system_release"], rows[0]["counter_unit"]),
                         ("-500000", "-1000", "35", "fixture-kernel", "raw-mC"))
        marker = Path(str(out) + ".complete")
        self.assertEqual(marker.read_text(), f"sha256 {hashlib.sha256(out.read_bytes()).hexdigest()}\n")

    def test_macos_capture_and_abort_invalidate(self):
        out = self.root / "mac.csv"
        cmd = ["sample", "macos", "--independent-die-monitor", "--output", str(out), "--duration", "1"]
        fake = subprocess.CompletedProcess([], 0, plistlib.dumps([self.plist]), b"")
        with patch.object(r7.sys, "argv", cmd), \
             patch.object(r7.signal, "signal"), \
             patch.object(r7.platform, "release", return_value="fixture-darwin"), \
             patch.object(r7.platform, "mac_ver", return_value=("fixture-macos", (), "")), \
             patch.object(r7.time, "monotonic", side_effect=[0, 1]), \
             patch.object(r7.time, "sleep"), \
             patch.object(r7.subprocess, "run", return_value=fake) as run:
            self.assertEqual(r7.main(), 0)
            self.assertEqual(run.call_count, 2)
        with out.open(newline="") as f:
            row = next(csv.DictReader(f))
        self.assertEqual((row["die_c"], row["current_ua"], row["system_release"]),
                         ("", "-501000", "macOS fixture-macos; Darwin fixture-darwin"))
        marker = Path(str(out) + ".complete")
        self.assertEqual(marker.read_text(), f"sha256 {hashlib.sha256(out.read_bytes()).hexdigest()}\n")
        marker.unlink()
        out.unlink()
        self.plist["Temperature"] = 4500
        fake.stdout = plistlib.dumps([self.plist])
        with patch.object(r7.sys, "argv", cmd), \
             patch.object(r7.signal, "signal"), \
             patch.object(r7.platform, "release", return_value="fixture-darwin"), \
             patch.object(r7.platform, "mac_ver", return_value=("fixture-macos", (), "")), \
             patch.object(r7.time, "monotonic", return_value=0), \
             patch.object(r7.subprocess, "run", return_value=fake), \
             patch.object(r7.sys, "stderr", new_callable=io.StringIO) as stderr:
            self.assertEqual(r7.main(), 1)
            self.assertIn("STOP THE WORKLOAD", stderr.getvalue())
        with out.open(newline="") as f:
            self.assertEqual(list(csv.reader(f))[-1][0], "ABORT")
        self.assertFalse(marker.exists())

    def test_interrupted_capture_has_no_completion_marker(self):
        out = self.root / "interrupted.csv"
        cmd = ["sample", "macos", "--independent-die-monitor", "--output", str(out), "--duration", "20"]
        fake = subprocess.CompletedProcess([], 0, plistlib.dumps([self.plist]), b"")
        with patch.object(r7.sys, "argv", cmd), patch.object(r7.signal, "signal"), \
             patch.object(r7.platform, "release", return_value="fixture-darwin"), \
             patch.object(r7.platform, "mac_ver", return_value=("fixture-macos", (), "")), \
             patch.object(r7.time, "monotonic", side_effect=[0, 1]), \
             patch.object(r7.time, "sleep"), \
             patch.object(r7.subprocess, "run", side_effect=[fake, KeyboardInterrupt()]), \
             patch.object(r7.sys, "stderr", new_callable=io.StringIO):
            self.assertEqual(r7.main(), 1)
        self.assertFalse(Path(str(out) + ".complete").exists())
        with out.open(newline="") as f:
            rows = list(csv.reader(f))
        self.assertEqual(rows[-1][0], "ABORT")

    def test_duration_begins_at_first_sample(self):
        out = self.root / "duration.csv"
        cmd = ["sample", "macos", "--independent-die-monitor", "--output", str(out)]
        fake = subprocess.CompletedProcess([], 0, plistlib.dumps([self.plist]), b"")
        with patch.object(r7.sys, "argv", cmd), patch.object(r7.signal, "signal"), \
             patch.object(r7.platform, "release", return_value="fixture-darwin"), \
             patch.object(r7.platform, "mac_ver", return_value=("fixture-macos", (), "")), \
             patch.object(r7.time, "monotonic", side_effect=[100, 7299, 7300]), \
             patch.object(r7.time, "sleep"), \
             patch.object(r7.subprocess, "run", return_value=fake):
            self.assertEqual(r7.main(), 0)
        with out.open(newline="") as f:
            rows = list(csv.DictReader(f))
        self.assertEqual([row["time_s"] for row in rows], ["0.000000", "7199.000000", "7200.000000"])

    def test_existing_marker_is_preserved(self):
        out = self.root / "capture.csv"
        marker = Path(str(out) + ".complete")
        marker.write_text("existing")
        cmd = ["sample", "linux", "--counter-unit", "raw-mC", "--output", str(out)]
        with patch.object(r7.sys, "argv", cmd), patch.object(r7.signal, "signal"), \
             patch.object(r7.sys, "stderr", new_callable=io.StringIO), \
             patch.object(r7, "linux_sample", side_effect=AssertionError("live sensor")):
            self.assertEqual(r7.main(), 1)
        self.assertEqual(marker.read_text(), "existing")
        self.assertFalse(out.exists())


if __name__ == "__main__":
    unittest.main()
