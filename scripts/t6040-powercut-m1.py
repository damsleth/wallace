#!/usr/bin/env python3
"""Power-cut durability kit, M1 side. Pairs with scripts/t6040-powercut-device.py (copied to the M4 as
/root/t6040-powercut-device.py).

  run --arm wt|wb0|wb1000 --tag T   ssh to the M4, apply the arm, start the writer, and log every ACK/META/BULK line
                                    with the M1 receive time to powercut-<T>.acks. CJ then cuts power (hold the power
                                    button) at a random moment; the ssh dies and the log ends.
  check --tag T                     after the M4 is back: ssh the device verifier, save powercut-<T>.verify.json, and
                                    compare with the ack log. PASS = no acknowledged record, metadata file or bulk file
                                    is missing or corrupt. Prints the verdict.

A received ACK can only lag the device, so any acked record missing after the cut is a real durability violation.
The run directory on the M4 is /mnt/powercut/<T>: a 1 GiB ext4 scratch image on the exFAT partition
(/mnt/linux/powercut.img), never the daily root. check also runs e2fsck -fn on it (unmounted) after the journal replay. Logs go to --out (default
powercut-logs/).
"""
import argparse
import json
import re
import subprocess
import sys
import time
from pathlib import Path

SSH = ["ssh", "-o", "IdentitiesOnly=yes", "-i", str(Path.home() / ".ssh/id_ed25519"), "-o", "BatchMode=yes",
       "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=2", "-o", "ServerAliveCountMax=3"]
DEV = "/root/t6040-powercut-device.py"
META_KEEP, BULK_SLOTS = 16 * 32, 8


def valid_tag(tag):
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]{0,63}", tag):
        raise argparse.ArgumentTypeError("tag must be 1-64 letters, digits, underscores or hyphens")
    return tag


def run(a):
    valid_tag(a.tag)
    out = a.out / f"powercut-{a.tag}.acks"
    with out.open("x", buffering=1) as f:
        f.write(f"# arm={a.arm} tag={a.tag} started {time.strftime('%Y-%m-%dT%H:%M:%S')}\n")
        r = subprocess.run(SSH + [a.host, f"python3 {DEV} scratch-setup && python3 {DEV} arm {a.arm}"],
                           capture_output=True, text=True)
        print(r.stdout.strip(), r.stderr.strip())
        if r.returncode:
            raise SystemExit("scratch setup or arm failed")
        p = subprocess.Popen(SSH + [a.host, f"python3 -u {DEV} write --tag {a.tag}"],
                             stdout=subprocess.PIPE, text=True, bufsize=1)
        n = 0
        for line in p.stdout:
            f.write(f"{time.time():.6f} {line}")
            n += 1
            if n % 2000 == 0:
                print(f"\r{line.strip():<24} ({n} lines)", end="", flush=True)
        p.wait()
    print(f"\nstream ended after {n} lines; log {out}")


def check(a):
    valid_tag(a.tag)
    fails = []
    last_ack, meta, bulk, start = -1, [], [], None
    try:
        lines = (a.out / f"powercut-{a.tag}.acks").read_text().splitlines()
        header = re.fullmatch(r"# arm=(wt|wb0|wb1000) tag=([A-Za-z0-9_-]+) started \S+", lines[0])
        if not header or header[2] != a.tag:
            raise ValueError("missing or mismatched run header")
        for line in lines[1:]:
            timestamp, kind, value = line.split(" ", 2)
            float(timestamp)
            if kind == "START" and start is None and last_ack == -1:
                start = json.loads(value)
                continue
            if kind not in ("ACK", "META", "BULK") or start is None or not value.isdecimal():
                raise ValueError("invalid stream line")
            s = int(value)
            if kind == "ACK":
                if s != last_ack + 1:
                    raise ValueError("non-contiguous ACK stream")
                last_ack = s
            else:
                entries, interval = (meta, 16) if kind == "META" else (bulk, 64)
                if s > last_ack or s % interval or s != (entries[-1] + interval if entries else 0):
                    raise ValueError(f"invalid {kind} sequence")
                entries.append(s)
        arm = header[1]
        expected_cache = "write through" if arm == "wt" else "write back"
        if (not isinstance(start, dict) or start.get("start_seq") != 0
                or start.get("write_cache") != expected_cache
                or (arm != "wt" and start.get("flush_interval") != {"wb0": "0", "wb1000": "1000"}[arm])
                or not start.get("uname") or last_ack < 0 or not meta or not bulk):
            raise ValueError("incomplete run or arm evidence")
    except (OSError, ValueError, IndexError, TypeError) as e:
        fails.append(f"invalid ACK evidence: {e}")

    fsck_rc, v = None, None
    if not fails:
        fsck = subprocess.run(SSH + [a.host, f"python3 {DEV} scratch-check"], capture_output=True, text=True)
        (a.out / f"powercut-{a.tag}.fsck.json").write_text(fsck.stdout)
        (a.out / f"powercut-{a.tag}.fsck.stderr").write_text(fsck.stderr)
        try:
            stages = json.loads(fsck.stdout)
            fsck_rc = stages["e2fsck_fn"]["rc"]
            if fsck.returncode or any(type(stages[k]["rc"]) is not int or stages[k]["rc"] != 0
                                      for k in ("umount", "e2fsck_fn", "mount2")):
                raise ValueError("scratch-check command or stage failed")
        except (ValueError, KeyError, TypeError) as e:
            fails.append(f"invalid or failed scratch-check: {e}")
    if not fails:
        r = subprocess.run(SSH + [a.host, f"python3 {DEV} verify --tag {a.tag}"], capture_output=True, text=True)
        (a.out / f"powercut-{a.tag}.verify.json").write_text(r.stdout)
        (a.out / f"powercut-{a.tag}.verify.stderr").write_text(r.stderr)
        try:
            if r.returncode:
                raise ValueError(f"verify failed: {r.stderr}")
            v = json.loads(r.stdout)
            if (not isinstance(v, dict) or any(type(v[k]) is not int for k in
                    ("records_in_file", "last_contiguous_valid", "bad_count", "tail_partial_bytes"))
                    or v["records_in_file"] < 0 or not -1 <= v["last_contiguous_valid"] < v["records_in_file"]
                    or v["bad_count"] < 0 or not 0 <= v["tail_partial_bytes"] < 4096
                    or not isinstance(v["bad_records"], list) or not isinstance(v["meta_files"], list)
                    or not isinstance(v["meta_bad"], list) or not isinstance(v["bulk"], dict)
                    or not isinstance(v["dmesg_fs"], list) or not all(isinstance(x, str) for x in v["dmesg_fs"])):
                raise ValueError("malformed verifier fields")
            lost = last_ack - v["last_contiguous_valid"]
            if lost > 0:
                fails.append(f"{lost} acknowledged log records lost")
            if v["bad_count"] and min(v["bad_records"]) <= last_ack:
                fails.append(f"corrupt acknowledged records: {v['bad_records'][:10]}")
            # A later durable record may have allowed an unreceived unlink.
            for s in meta:
                name = f"m-{s:012d}"
                if s + META_KEEP > v["last_contiguous_valid"] and name not in v["meta_files"]:
                    fails.append(f"acknowledged metadata file {name} missing")
            if v["meta_bad"]:
                fails.append(f"metadata files with bad content: {v['meta_bad'][:5]}")
            newest = {}
            for s in bulk:
                newest[f"b-{(s // 64) % BULK_SLOTS}"] = s
            for slot, s in sorted(newest.items()):
                b = v["bulk"].get(slot)
                ok_seq = b and b["seq"] is not None and b["seq"] >= s and (b["seq"] - s) % (64 * BULK_SLOTS) == 0
                if not ok_seq or not b["uniform"] or b["size"] != 1 << 20:
                    fails.append(f"acknowledged bulk {slot} (seq {s}) not intact: {b}")
            if any(re.search(r"error|corrupt|abort|fail", line, re.I) for line in v["dmesg_fs"]):
                fails.append("filesystem errors in dmesg")
        except (ValueError, KeyError, TypeError, IndexError) as e:
            fails.append(f"invalid verifier evidence: {e}")
    verdict = {"tag": a.tag, "last_ack_received": last_ack, "device": v,
               "e2fsck_fn_rc": fsck_rc, "PASS": not fails, "failures": fails}
    (a.out / f"powercut-{a.tag}.verdict.json").write_text(json.dumps(verdict, indent=1) + "\n")
    print(json.dumps(verdict, indent=1))
    return 0 if not fails else 1


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="root@192.0.2.12")
    ap.add_argument("--out", type=Path, default=Path("powercut-logs"))
    sp = ap.add_subparsers(dest="cmd", required=True)
    p = sp.add_parser("run"); p.add_argument("--arm", required=True, choices=["wt", "wb0", "wb1000"])
    p.add_argument("--tag", required=True, type=valid_tag)
    p = sp.add_parser("check"); p.add_argument("--tag", required=True, type=valid_tag)
    a = ap.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    return {"run": run, "check": check}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main())
