#!/usr/bin/env python3
"""5015 idle: per-core power status reads over the m1n1 proxy (READ ONLY).

For every CPU in the live ADT this reads, with addresses taken only from the ADT:
  - cpu-impl-reg + 0x0    RVBAR (bit 0 lock, [47:12] reset address): where a power-gated core restarts
  - cpu-impl-reg + 0x100  core status; m1n1 smp.c smp_stop_cpu() polls `& 0xff` (0 = stopped)
  - PMGR PS register of the ECPU_n / PCPUc_n device (pmgr_dev_get_addr): [3:0] target, [7:4] actual,
    bit 8 was-power-gated (W1C -- never written here), bit 9 was-clock-gated, [27:24] auto PS, bit 28 auto.

No writes of any kind. Each address is checked against the expected block before it is read, so a
misparsed ADT aborts instead of probing elsewhere. Hold the rig lease; run over a chainloaded m1n1 proxy.
"""
from __future__ import annotations

import argparse
import json
import sys
import time

sys.path.insert(0, "~/code/m1n1/proxyclient")
from m1n1.setup import *  # noqa: E402,F403  (u, p)
from m1n1.proxy import GUARD  # noqa: E402

IMPL_LO, IMPL_HI = 0x210000000, 0x213000000      # per-core impl blocks seen in the J614s ADT
PMGR_PS_LO, PMGR_PS_HI = 0x502800000, 0x502800100  # PMGR reg[0]: the CPU PS registers


def cpu_rows():
    rows = []
    for node in u.adt["/cpus"]:
        impl = node.cpu_impl_reg[0] if hasattr(node, "cpu_impl_reg") else None
        rows.append({"name": node.name, "cpu_id": getattr(node, "cpu_id", None), "impl": impl})
    return rows


def ps_rows():
    out = {}
    pmgr = u.adt["/arm-io/pmgr"]
    for dev in pmgr.devices:
        # PCPU0_5 / PCPU1_5 are the fused-off core 5 of each P cluster (no cpu9/cpu15 node): skip them.
        if dev.name.startswith(("ECPU_", "PCPU")) and not dev.name.endswith("_5"):
            out[dev.name] = u.adt.pmgr_dev_get_addr(dev)
    return out


def rd(width, addr):
    p.set_exc_guard(GUARD.SKIP | GUARD.SILENT)
    try:
        v = p.read64(addr) if width == 64 else p.read32(addr)
        return None if p.get_exc_count() else v
    finally:
        p.set_exc_guard(GUARD.OFF)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", required=True)
    ap.add_argument("--samples", type=int, default=1)
    ap.add_argument("--interval", type=float, default=0.5)
    ap.add_argument("--dry-run", action="store_true", help="print the addresses, read nothing")
    a = ap.parse_args()

    cpus, ps = cpu_rows(), ps_rows()
    for c in cpus:
        if c["impl"] is None or not (IMPL_LO <= c["impl"] < IMPL_HI):
            sys.exit(f"ABORT: {c['name']} cpu-impl-reg {c['impl']} outside the expected impl window")
    for n, addr in ps.items():
        if not (PMGR_PS_LO <= addr < PMGR_PS_HI) or addr % 4:
            sys.exit(f"ABORT: PS register {n} at {addr:#x} outside the expected PMGR window")
    for c in cpus:
        print(f"{c['name']}: cpu_id={c['cpu_id']} impl={c['impl']:#x}")
    for n, addr in sorted(ps.items(), key=lambda kv: kv[1]):
        print(f"PS {n}: {addr:#x}")
    if a.dry_run:
        return 0

    samples = []
    for s in range(a.samples):
        snap = {"t": time.time(), "cpus": {}, "ps": {}}
        for c in cpus:
            rv, st = rd(64, c["impl"]), rd(64, c["impl"] + 0x100)
            snap["cpus"][c["name"]] = {"rvbar": rv, "status": st}
            print(f"[{s}] {c['name']}: RVBAR={rv if rv is None else hex(rv)} "
                  f"status={st if st is None else hex(st)}", flush=True)
        for n, addr in sorted(ps.items(), key=lambda kv: kv[1]):
            v = rd(32, addr)
            snap["ps"][n] = v
            if v is None:
                print(f"[{s}] PS {n}: <fault>", flush=True)
            else:
                print(f"[{s}] PS {n}: {v:#010x} target={v & 0xf} actual={(v >> 4) & 0xf} "
                      f"pwr_gated={(v >> 8) & 1} clk_gated={(v >> 9) & 1} auto_ps={(v >> 24) & 0xf} "
                      f"auto_en={(v >> 28) & 1}", flush=True)
        samples.append(snap)
        if s + 1 < a.samples:
            time.sleep(a.interval)
    json.dump({"cpus": cpus, "ps_addr": ps, "samples": samples}, open(a.out, "w"), indent=1)
    print(f"wrote {a.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
