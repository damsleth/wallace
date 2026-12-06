#!/usr/bin/env python3
"""6008 stage A: sample the PMGR PS registers of the CPU clusters and cores under Linux (READ ONLY).

Runs ON THE M4 as root, under the running kernel, through /dev/mem (DEVMEM=y, STRICT_DEVMEM=y,
IO_STRICT_DEVMEM unset on this lineage, so MMIO outside System RAM is readable). It never stores to the mapping:
- the mapping is PROT_READ / O_RDONLY;
- each register is read with exactly one aligned 32-bit load (ctypes.c_uint32.from_address), never through
  bytes/memcpy, which can split or widen loads on device memory.

Address table: /arm-io/pmgr devices, computed offline with m1n1 proxyclient adt.py pmgr_dev_get_addr
(group-and-offset mode, ps_groups[dev.group].reg = pmgr reg[0] = 0x502800000 + 0x1e0000 for every row) from the
J614s ADT. The fused core 5 of each P cluster (PCPU0_5, PCPU1_5) is left out. So are
the *_SRAM entries, whose ADT offsets are unaligned (0x28-0x2a) and are not PS registers.

PS field layout (m1n1): [3:0] target, [7:4] actual, bit 8 was-power-gated (W1C,
NEVER written here), bit 9 was-clock-gated, [19:16] auto min level, [27:24] auto PS, bit 28 auto-enable.

Usage (6008 stage A):
  t6040-pmgr-ps-sample.py --list                        # print the table, touch nothing
  t6040-pmgr-ps-sample.py --cpu 0 --seconds 30 --interval-ms 10 --out /root/6008-cpu0.txt
  t6040-pmgr-ps-sample.py --cpu 1 --seconds 30 --interval-ms 10 --out /root/6008-cpu1.txt
"""
from __future__ import annotations

import argparse
import ctypes
import ctypes.util
import os
import sys
import time

PMGR_REG0 = 0x502800000      # /arm-io/pmgr reg[0], already translated by arm-io ranges
PMGR_REG0_SIZE = 0x1E0000
PAGE = 0x4000                 # 16 KiB pages on this kernel

# name -> offset inside pmgr reg[0]
TABLE = {
    "ECPU_0": 0x00, "ECPU_1": 0x08, "ECPU_2": 0x10, "ECPU_3": 0x18,
    "PCPU0_0": 0x20, "PCPU0_1": 0x28, "PCPU0_2": 0x30, "PCPU0_3": 0x38, "PCPU0_4": 0x40,
    "PCPU1_0": 0x50, "PCPU1_1": 0x58, "PCPU1_2": 0x60, "PCPU1_3": 0x68, "PCPU1_4": 0x70,
    "ECPM": 0x80, "PCPM0": 0x88, "PCPM1": 0x90,
}
CLUSTERS = ("ECPM", "PCPM0", "PCPM1")


def check_table() -> None:
    for name, off in TABLE.items():
        if off % 4 or not 0 <= off <= PMGR_REG0_SIZE - 4:
            sys.exit(f"abort: {name} offset {off:#x} outside pmgr reg[0] or unaligned")
        if off >= PAGE:
            sys.exit(f"abort: {name} offset {off:#x} beyond the single mapped page")


def map_ro() -> int:
    libc = ctypes.CDLL(ctypes.util.find_library("c"), use_errno=True)
    libc.mmap.restype = ctypes.c_void_p
    libc.mmap.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_long]
    fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
    PROT_READ, MAP_SHARED = 0x1, 0x01
    addr = libc.mmap(None, PAGE, PROT_READ, MAP_SHARED, fd, PMGR_REG0)
    os.close(fd)
    if addr in (None, ctypes.c_void_p(-1).value):
        sys.exit(f"abort: mmap /dev/mem failed, errno {ctypes.get_errno()}")
    return addr


def rd32(base: int, off: int) -> int:
    return ctypes.c_uint32.from_address(base + off).value  # one aligned 32-bit load


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--list", action="store_true", help="print the address table and exit (no /dev/mem)")
    ap.add_argument("--cpu", type=int, help="pin the reader to this CPU")
    ap.add_argument("--seconds", type=float, default=30.0)
    ap.add_argument("--interval-ms", type=float, default=10.0)
    ap.add_argument("--out", help="raw sample log (default stdout)")
    a = ap.parse_args()

    check_table()
    if a.list:
        for name, off in TABLE.items():
            print(f"{name:8s} PA {PMGR_REG0 + off:#x}")
        return 0
    if a.cpu is not None:
        os.sched_setaffinity(0, {a.cpu})
    base = map_ro()

    names = list(TABLE)
    hist = {n: {} for n in names}
    out = open(a.out, "w") if a.out else sys.stdout
    print("# t_s " + " ".join(names), file=out)
    t0 = time.monotonic()
    n = 0
    while time.monotonic() - t0 < a.seconds:
        vals = [rd32(base, TABLE[nm]) for nm in names]
        print(f"{time.monotonic() - t0:.4f} " + " ".join(f"{v:08x}" for v in vals), file=out)
        for nm, v in zip(names, vals):
            act = (v >> 4) & 0xF
            hist[nm][act] = hist[nm].get(act, 0) + 1
        n += 1
        time.sleep(a.interval_ms / 1000.0)
    if a.out:
        out.close()

    print(f"samples {n} cpu {a.cpu} uptime {open('/proc/uptime').read().split()[0]}", file=sys.stderr)
    for nm in names:
        h = " ".join(f"actual={k:x}:{c}" for k, c in sorted(hist[nm].items()))
        mark = "  <- cluster" if nm in CLUSTERS else ""
        print(f"{nm:8s} {h}{mark}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
