#!/usr/bin/env python3
"""Read-only R7 P1/P2 battery capture; run on the measured OS, no root or rig commands.

Usage: python3 t6040-r7-sample.py linux --counter-unit raw-mC --output run.csv
       python3 t6040-r7-sample.py macos --independent-die-monitor --output run.csv
Choose raw-mC only for a kernel known to expose raw BAAC; choose fixed-uAh only
for a kernel known to contain the 2021-D correction. Record that verification.
The CSV and its .complete SHA-256 sidecar are created exclusively, never
overwritten. The sidecar is written only after a successful capture and CSV
close; compare only traces with a matching sidecar. Abort, interruption or
output failure invalidates the run even if a partial CSV remains.
The operator must physically verify all USB-C devices and chargers are unplugged,
match workload and brightness across OSes, and supervise thermal safety. On
macOS no safe die-telemetry source has been evidenced: the required flag is an
operator declaration that independent, verified die monitoring is running for
ALL die sensors throughout the window. Without it there is no H1 coverage; do
not run. The operator must stop the workload immediately at any die >=100 C,
battery >=45 C, loss of monitoring, or sampler abort. This sampler never starts
or stops a workload and cannot enforce the independent monitor or physical gate.
"""
import argparse
import csv
import hashlib
import pathlib
import platform
import plistlib
import signal
import subprocess
import sys
import time
from decimal import Decimal
from xml.parsers.expat import ExpatError

HEADER = ("time_s", "voltage_uv", "current_ua", "charge_uah", "capacity_pct",
          "battery_c", "external", "charging", "die_c", "system_release", "counter_unit")
DIES = ("CPU Die Max", *(f"E-cluster Tex{x}" for x in "0123"),
        *(f"P-cluster Tpx{x}" for x in "01234589ABCD"),
        *(f"GPU Tg{x}" for x in ("05", "0S", "0Y", "0k", "0z", "1V", "1l")))
BATTERIES = ("Battery 1", "Battery 2")


class Abort(Exception):
    pass


def integer(value, name):
    if type(value) is not int:
        raise Abort(f"{name} missing or not an integer")
    return value


def read_int(path):
    text = path.read_text().strip()
    try:
        return int(text, 10)
    except ValueError:
        raise Abort(f"invalid integer in {path}") from None


def validate(voltage, current, charge, capacity, battery, external, charging, die=None):
    if voltage <= 0 or current > 0 or not 0 <= capacity <= 100:
        raise Abort("invalid voltage, discharge current or capacity")
    if not -40 <= battery < 45:
        raise Abort(f"battery temperature invalid or >=45 C: {battery}")
    if external or charging:
        raise Abort("external power connected or battery charging")
    if die is not None and not -40 <= die < 100:
        raise Abort(f"die temperature invalid or >=100 C: {die}")
    return voltage, current, charge, capacity, battery, int(external), int(charging), die


def macos_sample(data):
    try:
        entries = plistlib.loads(data)
    except (ValueError, plistlib.InvalidFileException, TypeError, OverflowError, ExpatError) as e:
        raise Abort(f"invalid ioreg plist: {e}") from e
    if not isinstance(entries, list) or len(entries) != 1 or not isinstance(entries[0], dict):
        raise Abort("expected exactly one AppleSmartBattery")
    b = entries[0]
    def number(key):
        return integer(b.get(key), key)
    def boolean(key):
        v = b.get(key)
        if type(v) is not bool:
            raise Abort(f"{key} missing or not a boolean")
        return v
    amperage = number("InstantAmperage")
    if not -(1 << 63) <= amperage < (1 << 64):
        raise Abort("InstantAmperage outside 64-bit range")
    if amperage >= 1 << 63:
        amperage -= 1 << 64
    charge = number("AppleRawCurrentCapacity")
    if charge < 0:
        raise Abort("negative AppleRawCurrentCapacity")
    return validate(number("Voltage") * 1000, amperage * 1000,
                    charge * 1000, number("CurrentCapacity"),
                    Decimal(number("Temperature")) / 100,
                    boolean("ExternalConnected"), boolean("IsCharging"))


def linux_sample(sysroot, counter_unit):
    power = sysroot / "class/power_supply"
    b = power / "macsmc-battery"
    ac = read_int(power / "macsmc-ac/online")
    if ac not in (0, 1):
        raise Abort("invalid macsmc-ac online value")
    status = (b / "status").read_text().strip()
    if status != "Discharging":
        raise Abort(f"battery status is {status!r}, not Discharging")
    hwmons = [h for h in (sysroot / "class/hwmon").glob("hwmon*")
              if (h / "name").read_text().strip() == "macsmc_hwmon"]
    if len(hwmons) != 1:
        raise Abort("expected exactly one macsmc_hwmon")
    sensors = {}
    for label in hwmons[0].glob("temp*_label"):
        name = label.read_text().strip()
        if name.startswith(("CPU Die", "E-cluster ", "P-cluster ", "GPU ")) or name in (*BATTERIES, "Battery Hotspot"):
            if name in sensors:
                raise Abort(f"duplicate sensor: {name}")
            sensors[name] = label.with_name(label.name.replace("_label", "_input"))
    missing = set((*DIES, *BATTERIES)) - sensors.keys()
    if missing:
        raise Abort(f"missing thermal sensors: {', '.join(sorted(missing))}")
    dies = [read_int(path) for name, path in sensors.items() if not name.startswith("Battery")]
    for zone in (sysroot / "class/thermal").glob("thermal_zone*"):
        kind = (zone / "type").read_text().strip()
        if kind.startswith(("cpu-", "gpu")):
            dies.append(read_int(zone / "temp"))
    batteries = [read_int(sensors[name]) for name in BATTERIES]
    if "Battery Hotspot" in sensors:
        batteries.append(read_int(sensors["Battery Hotspot"]))
    if any(v < -40000 or v >= 100000 for v in dies):
        raise Abort("die temperature invalid or >=100 C")
    if any(v < -40000 or v >= 45000 for v in batteries):
        raise Abort("battery sensor invalid or >=45 C")
    charge = Decimal(read_int(b / "charge_counter"))
    if counter_unit == "raw-mC":
        charge = charge * 5 / 18
    elif counter_unit != "fixed-uAh":
        raise Abort("unknown charge counter unit")
    battery_temp = read_int(b / "temp")
    if not -400 <= battery_temp < 450:
        raise Abort("battery temperature invalid or >=45 C")
    return validate(read_int(b / "voltage_now"), read_int(b / "current_now"), charge,
                    read_int(b / "capacity"), max(Decimal(battery_temp) / 10,
                                                  Decimal(max(batteries)) / 1000),
                    ac, False, Decimal(max(dies)) / 1000)


def capture(args, output):
    release = platform.release()
    if not release:
        raise Abort("system release unavailable")
    if args.os == "macos":
        version = platform.mac_ver()[0]
        if not version:
            raise Abort("macOS version unavailable")
        release = f"macOS {version}; Darwin {release}"
    writer = csv.writer(output, lineterminator="\n")
    writer.writerow(HEADER)
    output.flush()
    start = None
    while True:
        if args.os == "macos":
            data = subprocess.run(["ioreg", "-a", "-r", "-n", "AppleSmartBattery"],
                                  check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                  timeout=5).stdout
            values = macos_sample(data)
            unit = "macOS-mAh"
        else:
            values = linux_sample(pathlib.Path("/sys"), args.counter_unit)
            unit = args.counter_unit
        now = time.monotonic()
        if start is None:
            start = now
        elapsed = now - start
        writer.writerow((f"{elapsed:.6f}", *values, release, unit))
        output.flush()
        if elapsed >= args.duration or values[3] <= 55:
            return
        time.sleep(min(10, max(0, args.duration - elapsed)))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    subs = parser.add_subparsers(dest="os", required=True)
    linux = subs.add_parser("linux")
    linux.add_argument("--counter-unit", required=True, choices=("raw-mC", "fixed-uAh"))
    macos = subs.add_parser("macos")
    macos.add_argument("--independent-die-monitor", action="store_true", required=True,
                       help="declare continuous independent verified monitoring of all die sensors")
    for sub in (linux, macos):
        sub.add_argument("--output", required=True, help="new CSV path; existing files are never overwritten")
        sub.add_argument("--duration", type=int, default=7200, help="maximum seconds (default 7200)")
    args = parser.parse_args()
    if args.duration <= 0 or args.duration > 7200:
        parser.error("duration must be in 1..7200 seconds")
    def interrupted(signum, frame):
        raise Abort(f"interrupted by signal {signum}")
    signal.signal(signal.SIGTERM, interrupted)
    signal.signal(signal.SIGHUP, interrupted)
    try:
        marker = pathlib.Path(args.output + ".complete")
        if marker.exists() or marker.is_symlink():
            raise Abort(f"completion marker already exists: {marker}")
        with open(args.output, "x", newline="", encoding="utf-8") as output:
            try:
                capture(args, output)
            except (Abort, OSError, ValueError, subprocess.SubprocessError, KeyboardInterrupt) as e:
                csv.writer(output, lineterminator="\n").writerow(["ABORT", str(e)])
                output.flush()
                raise
        digest = hashlib.sha256()
        with open(args.output, "rb") as captured:
            for block in iter(lambda: captured.read(65536), b""):
                digest.update(block)
        completed = marker.open("x", encoding="ascii", newline="\n")
        try:
            with completed:
                completed.write(f"sha256 {digest.hexdigest()}\n")
        except (OSError, KeyboardInterrupt, Abort):
            marker.unlink(missing_ok=True)
            raise
    except (Abort, OSError, ValueError, subprocess.SubprocessError, KeyboardInterrupt) as e:
        print(f"ABORT: {e or 'interrupted'}; STOP THE WORKLOAD. Capture is invalid.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
