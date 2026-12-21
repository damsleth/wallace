#!/bin/sh
# Wallace (R7/7001, 5060): macOS-side reference for Linux power numbers. Runs in macOS on the M4, no sudo, on AC or battery.
# SystemLoad is the whole-system draw (the battery-side counterpart of Linux PSTR). Leave the machine idle, fix the
# brightness, and note what is running: an interactive session reads 3-4x idle.
# Usage: scripts/t6040-macos-power-sample.sh [seconds, default 120]
# Results are also appended to $WALLACE_POWER_LOG (default ~/wallace-power-samples.log) so a run isn't lost with the terminal.
# Use full-width differences. A sleep can outlast the requested delay.
exec python3 - "${1:-120}" <<'PY'
import os
import plistlib
import subprocess
import sys
import time


def read():
    data = subprocess.check_output(["ioreg", "-rc", "AppleSmartBattery", "-d", "1", "-a"])
    device, = plistlib.loads(data)
    return device["ExternalConnected"], device["PowerTelemetryData"]


def delta(key):
    x, y = first[key], last[key]
    if type(x) is not int or type(y) is not int or not 0 <= x <= y:
        raise ValueError(f"invalid or regressed {key}")
    return y - x


try:
    seconds = int(sys.argv[1])
    if seconds < 1:
        raise ValueError("expected a positive interval")
    start = time.time()
    ac, first = read()
    time.sleep(seconds)
    end_ac, last = read()
    elapsed = time.time() - start
    if type(ac) is not bool or ac is not end_ac:
        raise ValueError("power source changed or unknown")
    source = "AC Power" if ac else "Battery Power"
    lines = [f"# {time.strftime('%F %T', time.localtime(start))}, {source}, elapsed {elapsed:.1f} s"]
    for field in ("SystemLoad", "SystemPowerIn"):
        count = delta(field + "AccumulatorCount")
        total = delta("Accumulated" + field)
        if field == "SystemPowerIn" and not ac:
            if count or total:
                raise ValueError("adapter activity during battery sample")
            continue
        if not count:
            raise ValueError(f"no new {field} samples")
        lines.append(f"{field}: {total/count/1000:.3f} W over {count} samples (requested {seconds} s)")
    report = "\n".join(lines)
    path = os.getenv("WALLACE_POWER_LOG") or os.path.expanduser("~/wallace-power-samples.log")
    with open(path, "a") as log:
        print(report, file=log)
    print(report)
except (OSError, subprocess.CalledProcessError, ValueError, KeyError, TypeError, plistlib.InvalidFileException) as error:
    sys.exit(f"Invalid power interval: {error}")
PY
