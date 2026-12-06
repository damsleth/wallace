#!/usr/bin/env python3
"""5015 step 4: one line per kernel fault in a dcuart console log, placed against the CTRR windows and the
boot's own reserved-memory spans.

  t6040-fault-205-parse.py <dcuart-console.log> [...]

Per fault: boot time, CPU, PID/comm, read/write, VA, PA (linear-map VAs only:
PA = VA - 0xffff800000000000 + DRAM base 0x10000000000, valid for the nokaslr 16K kernels), ESR, EC, FSC, pc,
then where the PA falls: inside C or D, within 16 KiB of a C/D edge (the 0001 ALIGN_UP edge), inside or
directly after an "OF: reserved mem" span of that boot, and its 16K page (to compare across boots).
"""
import re
import sys

LINEAR = 0xFFFF800000000000
DRAM = 0x10000000000
CTRR = {"C": (0x100060E4000, 0x100060EF000 + 0x1000), "D": (0x10005880000, 0x10005973000 + 0x1000)}
SZ16K = 0x4000

TS = r"\[\s*([0-9.]+)\]\s*"


def where(pa, reserved):
    tags = []
    for n, (lo, hi) in CTRR.items():
        if lo <= pa < hi:
            tags.append(f"IN_{n}")
        elif lo - SZ16K <= pa < hi + SZ16K:
            tags.append(f"NEAR_{n}_EDGE")
    for lo, hi, name in reserved:
        if lo <= pa <= hi:
            tags.append(f"in_resv:{name}")
        elif hi < pa <= hi + SZ16K:
            tags.append(f"after_resv:{name}")
    return tags or ["outside_all"]


def parse(path):
    text = open(path, "rb").read().decode("latin-1").replace("\r", "")
    reserved = [(int(a, 16), int(b, 16), n) for a, b, n in
                re.findall(r"OF: reserved mem: 0x([0-9a-f]+)\.\.0x([0-9a-f]+) .*? (\S+)$", text, re.M)]
    lines = text.split("\n")
    faults = []
    for i, l in enumerate(lines):
        m = re.search(TS + r"Unable to handle kernel (.*?) at virtual address ([0-9a-f]+)", l)
        if not m:
            continue
        f = {"t": m.group(1), "what": m.group(2), "va": int(m.group(3), 16)}
        for l2 in lines[i + 1:i + 40]:
            for key, rx in (("esr", r"ESR = (0x[0-9a-f]+)"), ("ec", r"EC = (0x[0-9a-f]+)"),
                            ("fsc", r"FSC = (0x[0-9a-f]+: [^\n]*)"), ("wnr", r"WnR = (\d)"),
                            ("cpu", r"CPU: (\d+) UID: \d+ PID: (\d+) Comm: (\S+)"), ("pc", r"pc : (\S+)")):
                mm = re.search(rx, l2)
                if mm and key not in f:
                    f[key] = mm.groups() if key == "cpu" else mm.group(1)
            if "end trace" in l2 or "Kernel panic" in l2:
                break
        faults.append(f)
    print(f"== {path}: {len(faults)} fault(s); reserved spans: {len(reserved)}")
    for f in faults:
        va = f["va"]
        pa = va - LINEAR + DRAM if LINEAR <= va < LINEAR + (1 << 46) else None
        cpu = f.get("cpu", ("?", "?", "?"))
        rw = {"1": "WRITE", "0": "read"}.get(f.get("wnr"), "?")
        loc = " ".join(where(pa, reserved)) if pa is not None else "non-linear VA"
        print(f"t={f['t']} cpu={cpu[0]} pid={cpu[1]} comm={cpu[2]} {rw} va={va:#x} "
              f"pa={pa:#x} page16k={pa & ~(SZ16K - 1):#x} " if pa is not None else
              f"t={f['t']} cpu={cpu[0]} pid={cpu[1]} comm={cpu[2]} {rw} va={va:#x} pa=? ", end="")
        print(f"esr={f.get('esr')} ec={f.get('ec')} fsc='{f.get('fsc')}' pc={f.get('pc')} [{loc}] ({f['what']})")


for p in sys.argv[1:]:
    parse(p)
