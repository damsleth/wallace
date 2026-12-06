#!/usr/bin/env python3
"""Compare two offline R7 P1 or P2 captures; no lease, hardware access or writes.

Usage: python3 scripts/t6040-r7-compare.py MACOS.csv LINUX.csv
CSV columns: time_s,voltage_uv,current_ua,charge_uah,capacity_pct,battery_c,
external,charging. Current is negative on discharge; charge decreases. Times
are monotonic seconds, booleans are 0/1. Optional die_c is checked if present.
Each CSV requires a sibling <filename>.complete containing "sha256 <hex>\n";
its hash must match the complete CSV exactly.
If counter_unit is supplied, it must agree with the OS argument; otherwise OS
attribution depends on the caller selecting the correct inputs.
Sampling is nominally 10 s; a gap over 20 s invalidates the capture. The first
10 minutes are discarded; the window ends at 2 h from the first sample or the
first 55% crossing, whichever comes first. The comparison is numerical only:
matched workload, brightness, cable removal and thermal conditions need
independent confirmation. Exit 0: numerical pass; 1: numerical fail; 2: invalid.
"""

import argparse
import csv
import hashlib
import io
import math
import re
import sys


FIELDS = ("time_s", "voltage_uv", "current_ua", "charge_uah", "capacity_pct",
          "battery_c", "external", "charging")


def load_capture(path, os_name):
    with open(path, "rb") as stream:
        data = stream.read()
    try:
        with open(f"{path}.complete", "rb") as stream:
            marker = stream.read()
    except FileNotFoundError as exc:
        raise ValueError(f"missing completion marker for {path}") from exc
    if not re.fullmatch(rb"sha256 [0-9a-f]{64}\n", marker):
        raise ValueError(f"invalid completion marker for {path}")
    if marker[7:71].decode("ascii") != hashlib.sha256(data).hexdigest():
        raise ValueError(f"completion hash mismatch for {path}")
    with io.StringIO(data.decode("utf-8-sig"), newline="") as stream:
        reader = csv.DictReader(stream, strict=True)
        if (reader.fieldnames is None or len(set(reader.fieldnames)) != len(reader.fieldnames)
                or not set(FIELDS).issubset(reader.fieldnames)):
            raise ValueError("missing or duplicate CSV columns")
        rows = []
        for row in reader:
            if None in row or any(row[name] is None for name in reader.fieldnames):
                raise ValueError(f"line {reader.line_num}: malformed row")
            if "counter_unit" in row:
                allowed = {"macOS-mAh"} if os_name == "macOS" else {"raw-mC", "fixed-uAh"}
                if row["counter_unit"] not in allowed:
                    raise ValueError(f"line {reader.line_num}: counter_unit does not match {os_name} input")
            try:
                values = {name: float(row[name]) for name in FIELDS}
                die = float(row["die_c"]) if row.get("die_c", "").strip() else None
            except ValueError as exc:
                raise ValueError(f"line {reader.line_num}: invalid number") from exc
            if not all(math.isfinite(value) for value in values.values()) or (die is not None and not math.isfinite(die)):
                raise ValueError(f"line {reader.line_num}: nonfinite value")
            t, v, i, q, pct, temp, external, charging = (values[name] for name in FIELDS)
            if (t < 0 or v <= 0 or i > 0 or not 0 <= pct <= 100 or temp < -273.15
                    or (die is not None and die < -273.15)
                    or row["external"] not in ("0", "1") or row["charging"] not in ("0", "1")):
                raise ValueError(f"line {reader.line_num}: invalid measurement")
            if external or charging:
                raise ValueError(f"line {reader.line_num}: externally powered or charging")
            if temp >= 45 or (die is not None and die >= 100):
                raise ValueError(f"line {reader.line_num}: thermal limit reached")
            if rows:
                previous = rows[-1]
                interval = t - previous[0]
                if interval <= 0 or interval > 20:
                    raise ValueError(f"line {reader.line_num}: nonmonotonic time or sample gap > 20 s")
                if q > previous[3]:
                    raise ValueError(f"line {reader.line_num}: charge increased on discharge")
            rows.append((t, v, i, q, pct, temp))
    if len(rows) < 2:
        raise ValueError("capture too short")
    if not 75 <= rows[0][4] <= 80:
        raise ValueError("start capacity outside 75–80%")
    if not 25 <= rows[0][5] <= 35:
        raise ValueError("start battery temperature outside 25–35 C")
    return rows


def interpolate(a, b, t):
    fraction = (t - a[0]) / (b[0] - a[0])
    return tuple(x + fraction * (y - x) for x, y in zip(a, b))


def analyze(rows):
    start = rows[0][0]
    warm = start + 600
    end = start + 7200
    end_reason = "2h"
    for a, b in zip(rows, rows[1:]):
        if a[4] > 80 or b[4] > 80:
            raise ValueError("capacity outside upper band")
        if b[4] <= 55:
            crossing = a[0] + (b[0] - a[0]) * (a[4] - 55) / (a[4] - b[4])
            if crossing < end:
                end, end_reason = crossing, "55%"
            break
        if b[0] >= end:
            break
    if rows[-1][0] < end:
        raise ValueError("capture ended before 2h or 55%")
    if end <= warm:
        raise ValueError("capture too short after 10-minute warm-up")

    energy_parts, voltage_parts = [], []
    first = last = None
    for a, b in zip(rows, rows[1:]):
        left, right = max(a[0], warm), min(b[0], end)
        if left >= right:
            continue
        x = interpolate(a, b, left)
        y = interpolate(a, b, right)
        if first is None:
            first = x
        last = y
        dt = right - left
        energy_parts.append(((-x[1] / 1e6 * x[2] / 1e6) + (-y[1] / 1e6 * y[2] / 1e6)) * dt / 2 / 3600)
        voltage_parts.append((x[1] / 1e6 + y[1] / 1e6) * dt / 2)
    if first is None or last is None:
        raise ValueError("capture too short after 10-minute warm-up")
    energy = math.fsum(energy_parts)
    voltage_time = math.fsum(voltage_parts)
    duration = end - warm
    counter_energy = (first[3] - last[3]) / 1e6 * (voltage_time / duration)
    if not all(math.isfinite(v) for v in (energy, voltage_time, counter_energy)) or energy <= 0 or counter_energy <= 0:
        raise ValueError("invalid or zero discharge energy")
    discrepancy = abs(counter_energy - energy) / energy
    if discrepancy > 0.05 + 1e-12:
        raise ValueError(f"charge/current energy disagreement {discrepancy:.3%} exceeds 5%")
    power = energy * 3600 / duration
    if not math.isfinite(power) or power <= 0:
        raise ValueError("invalid or zero discharge power")
    return power, energy, discrepancy, duration, end_reason


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("macos", help="macOS capture CSV")
    parser.add_argument("linux", help="Linux capture CSV")
    args = parser.parse_args()
    try:
        mac, linux = load_capture(args.macos, "macOS"), load_capture(args.linux, "Linux")
        if abs(mac[0][4] - linux[0][4]) > 3:
            raise ValueError("start capacities differ by more than 3 percentage points")
        results = [analyze(mac), analyze(linux)]
        ratio = results[0][0] / results[1][0]
        if not math.isfinite(ratio):
            raise ValueError("invalid power ratio")
    except (OSError, UnicodeError, csv.Error, ValueError, OverflowError) as exc:
        print(f"INVALID: {exc}", file=sys.stderr)
        return 2
    for name, result in zip(("macOS", "Linux"), results):
        power, energy, discrepancy, duration, end_reason = result
        print(f"{name}: {power:.6f} W, {energy:.6f} Wh, {duration:.3f} s, end={end_reason}, charge check={discrepancy:.3%}")
    passed = 5 * results[0][0] >= 4 * results[1][0]
    print(f"Pmac/Plinux = {ratio:.12f}: numerical {'PASS' if passed else 'FAIL'} (threshold 0.80)")
    print("Not protocol qualification: independently verify workload, brightness, cable and thermal conditions.")
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
