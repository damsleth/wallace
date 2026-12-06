#!/usr/bin/env python3
"""Program the /arm-io/dart-aop DAPF from the m1n1 proxy before chainloading aurp3 (opus, 2026-11-07; NOT RUN).

Why: aurp3 (2003/5044) on 2026-11-07 failed with "apple_aop: RTKit: endpoint discovery failed: -62". The AOP never sent
HELLO. The failure was traced to m1n1 skipping the
dart-aop DAPF ("async L2C SError on this M4 SoC"). Without the DAPF the AOP firmware's own accesses to its pmgr/GPIO/SMC
windows fault, the same failure the dart-mtp DAPF fixed on 2026-07-11. Aurora's m1n1 programs dart-aop on T6040/T6041.
The SError we bisected in July is most likely dart-pmp's, whose second reg is not a DAPF.

STATUS: needs review and CJ's go. It is a new rig MMIO write. It gives Apple's AOP firmware the
PMGR/GPIO/SMC windows it has under macOS and Aurora. The host does no SMC, PMU or SPMI write.

Modes:
  --peek    read-only (default). ADT gates, then entry 0 of the DAPF read with guarded p.read32 (r0/r4/r20) and
            p.read64 (start/end), exception count checked. "unprogrammed" = start == end == 0; "programmed-as-adt";
            "other".
  --write   gates, the peek, then p.dapf_init("/arm-io/dart-aop") (P_DAPF_INIT -> dapf_init(path, 1), which bypasses
            dapf_skip_entry). Then the proxy must answer p.nop() twice, 5 s apart, and entry 0 must read back as the ADT
            values for all 12 entries (start/end, read64; r0 logged, not compared). Refuses unless all 12 entries read
            r20 bit 0 clear and none holds its ADT (start, end) (revised 2026-11-08; was: entry 0 start/end zero) (programmed by iBoot would weaken the theory: stop and rethink). The dapf_init call itself sits inside
            the proxy-loss try (an async SError can land before the reply). Residual risk: if the AOP/DART domain
            power-cycles before apple_aop probes, the DAPF could reset; check that first if aurp3 still shows -62.
            The chainloaded m1n1 still skips dart-aop, so it leaves these registers alone.

Writes (from the ADT, t8110a layout): for each of the 12 entries i, r4, start, end, r0 and r20 at 0x510F10000 + 0x40*i.
That is 0x510F10000..0x510F102FF, inside reg[1] (0x510F10000, 0x4000). Nothing else.

Exit 0 = done as asked. 1 = refused by a gate. 2 = proxy lost or readback wrong after the write (STOP the stage; a
DebugUSB reboot follows).

  M1N1DEVICE=/tmp/m1n1 ~/code/m1n1/venv/bin/python scripts/t6040-proxy-dapf-aop.py [--peek | --write] [--json out.json]
"""
import argparse
import json
import sys
import time

PATH = "/arm-io/dart-aop"
BASE, SIZE = 0x510F10000, 0x4000
N_ENTRIES = 12
FIRST_START, LAST_START = 0x5081E4020, 0x50801C000


def _s(v):
    return (v.decode("latin-1") if isinstance(v, (bytes, bytearray)) else str(v)).replace("\x00", "")


def gate(adt):
    chosen = adt["/chosen"]
    if chosen.chip_id != 0x6040 or "J614s" not in _s(adt.target_type):
        raise SystemExit(f"refusing: chip {chosen.chip_id:#x} target {adt.target_type!r}")
    node = adt[PATH]
    compat = node.compatible if isinstance(node.compatible, list) else [node.compatible]
    if "dart,t8110" not in [_s(c) for c in compat]:
        raise SystemExit(f"refusing: {PATH} compatible {compat!r}")
    inst = bytes(node.instance)
    if len(inst) < 32 or inst[16:20] != b"FPAD" or inst[24:28] != b"DAPF":
        raise SystemExit(f"refusing: {PATH} instance entry 1 is not FPAD/DAPF ({inst[16:32]!r})")
    ents = list(node.dapf_instance_0)
    if len(ents) != N_ENTRIES or ents[0].start != FIRST_START or ents[-1].start != LAST_START:
        raise SystemExit(f"refusing: dapf-instance-0 has {len(ents)} entries, first {ents[0].start:#x}, "
                         f"last {ents[-1].start:#x}")
    if tuple(node.get_reg(1)) != (BASE, SIZE):
        raise SystemExit(f"refusing: reg[1] {node.get_reg(1)} != ({BASE:#x}, {SIZE:#x})")
    return [{"r0": (e.r0h << 4) | e.r0l, "r4": e.r4, "start": e.start, "end": e.end, "r20": e.r20} for e in ents]


def guarded(p, fn):
    exc = p.get_exc_count()
    v = fn()
    if p.get_exc_count() != exc:
        raise SystemExit("refusing: a guarded read raised an exception")
    return v


def read_entry(p, i):
    """Entry i: r0/r4/r20 with read32, start/end with read64 (the C writer uses write64 there)."""
    b = BASE + 0x40 * i
    return guarded(p, lambda: {"r0": p.read32(b + 0x00), "r4": p.read32(b + 0x04), "start": p.read64(b + 0x08),
                               "end": p.read64(b + 0x10), "r20": p.read32(b + 0x20)})


def read_range(p, i):
    b = BASE + 0x40 * i
    return guarded(p, lambda: (p.read64(b + 0x08), p.read64(b + 0x10)))


def classify(cur, want):
    """Entry-level state (logged only). The write gate is classify_all."""
    if cur["start"] == want["start"] and cur["end"] == want["end"]:
        return "programmed-as-adt"
    if not cur["r20"] & 1:
        return "unprogrammed"
    return "other"


def classify_all(cur_all, want):
    """Revised gate. The 2026-11-08 peek read entry 0 as r0 0x232, start 0, end 0x3,
    r20 0x100: reset contents with the enable bit clear, like dart-mtp before it was programmed (2026-07-11). So
    "unprogrammed" = every entry has (r20 & 1) == 0 and none has (start, end) equal to its ADT pair."""
    if any(c["start"] == w["start"] and c["end"] == w["end"] for c, w in zip(cur_all, want)):
        return "programmed-as-adt"
    if all(not c["r20"] & 1 for c in cur_all):
        return "unprogrammed"
    return "other"


def hx(d):
    return {k: hex(v) for k, v in d.items()}


def main():
    ap = argparse.ArgumentParser()
    g = ap.add_mutually_exclusive_group()
    g.add_argument("--peek", action="store_true")
    g.add_argument("--write", action="store_true")
    ap.add_argument("--json")
    a = ap.parse_args()

    sys.path.insert(0, "~/code/m1n1/proxyclient")
    from m1n1.setup import u, p  # noqa: E402  (u sets p.heap, which the str path argument needs)

    want = gate(u.adt)
    rep = {"adt": want, "mode": "write" if a.write else "peek"}
    cur_all = [read_entry(p, i) for i in range(N_ENTRIES)]  # read-only, guarded, all inside reg[1]
    cur = cur_all[0]
    rep["before"], rep["before_all"] = cur, cur_all
    rep["state_before"] = classify_all(cur_all, want)
    for i, c in enumerate(cur_all):
        print(f"dapf-aop: entry {i:2d} before: {classify(c, want[i]):17s} {hx(c)}")
    print(f"dapf-aop: all entries: {rep['state_before']} (ADT r0 would be {want[0]['r0']:#x}, r20 {want[0]['r20']:#x})")

    rc = 0
    if a.write:
        if rep["state_before"] != "unprogrammed":
            print("dapf-aop: REFUSING the write: not every entry has the enable bit (r20 bit 0) clear, or one already "
                  "holds its ADT range (iBoot or an earlier run programmed it, or an unknown state): stop and rethink")
            rc = 1
        else:
            try:  # an async SError can land during the dapf_init request itself: any exception here = STOP
                ret = p.dapf_init(PATH)
                rep["dapf_init_ret"] = ret
                print(f"dapf-aop: dapf_init({PATH}) returned {ret:#x}")
                p.nop()
                time.sleep(5)
                p.nop()
            except Exception as e:
                rep["proxy_lost"] = repr(e)
                print(f"dapf-aop: STOP: proxy lost during or after the write: {e!r}")
                rc = 2
            if rc == 0:
                try:  # a fault or proxy loss during the readback is a write-side failure: rc 2, JSON still written
                    rep["after0"] = read_entry(p, 0)
                    print(f"dapf-aop: entry 0 after: {hx(rep['after0'])} (wrote r0 {want[0]['r0']:#x}; r0 not compared)")
                    bad = []
                    for i, w in enumerate(want):
                        st, en = read_range(p, i)
                        # end[1:0] read back as 1s (inclusive 4-byte granule; reset value end = 0x3): entry 1's
                        # ADT end 0x5081E4C50 reads 0x5081E4C53 (2026-11-08). Compare end | 3.
                        if (st, en) != (w["start"], w["end"] | 3):
                            bad.append((i, hex(st), hex(en), hex(w["start"]), hex(w["end"])))
                    rep["readback_mismatch"] = bad
                    if ret != 0 or bad:
                        print(f"dapf-aop: STOP: dapf_init ret {ret:#x}, readback mismatches {bad}")
                        rc = 2
                    else:
                        print(f"dapf-aop: all {len(want)} entries read back as the ADT ranges")
                except (Exception, SystemExit) as e:
                    rep["readback_error"] = repr(e)
                    print(f"dapf-aop: STOP: readback failed after the write: {e!r}")
                    rc = 2
    if a.json:
        with open(a.json, "w") as f:
            json.dump(rep, f, indent=1, default=hex)
    sys.exit(rc)


if __name__ == "__main__":
    main()
