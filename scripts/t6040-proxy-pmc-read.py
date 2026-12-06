#!/usr/bin/env python3
"""Read-only PMC rail/voter snapshot at the m1n1 proxy (CJ allowed 2026-11-03 ~22:50, "Allow after ADT check").

Question: do the PMC rail enables, agent floors and agent states that
Aurora's APPLE_PMC/CLPC drivers set survive the DebugUSB reset into the proxy? Aurora's probe saves exactly these values
as "saved" (pmc.c:1023), so this reads the same registers at the same point a later Linux probe would, without Linux.

READ ONLY: 32-bit MMIO loads (p.read32), nothing else. No write, no power-domain change, no SMC/SPMI. Twelve registers,
each read twice, from the Aurora t6040 layout (pmc.c apple_pmc_hw_t6040: rails=4, agents=4, rail_enable 0x2000,
agent_state 0x0, agent_stride 0x4000) and the Aurora DT node power-management@5048aa000 (reg "rails" 0x5_048aa000+0x3000,
"voters" 0x5_04800000+0x10000, no power-domains, nonposted-mmio):
  rail%d enable  = rails  + 0x2000 + 4*rail    (0x5048ac000..0x5048ac00c)
  agent%d state  = rails  + 0x0    + 4*agent   (0x5048aa000..0x5048aa00c)
  agent%d floor  = voters + 0x4000 * agent     (0x504800000, 0x504804000, 0x504808000, 0x50480c000)
The order is rail enables first (the main answer), then states, then floors; it stops at the first exception.

ADT gate (fail closed): chip-id 0x6040, target J614s, /arm-io/pmgr compatible pmgr1,t6041 with reg[60] translating to
0x504000000+0x1000000 (contains every address), and /arm-io/disp0 reg[4] == 0x504800000+0xbc000 (contains the voters).
Aurora's driver treats an all-ones read as "PMC not powered" (pmc.c:1024); this script reports that, it does not fault.

  M1N1DEVICE=/tmp/m1n1 ~/code/m1n1/venv/bin/python scripts/t6040-proxy-pmc-read.py --out <file.json>
How to read it: the 0826 GPU trial and aura/aurb ran Aurora's PMC (static voters 0, 1, 3; enables on rails 0-1, floors
on agent 3). Nonzero agent floors, or rail enables with agent bits that iBoot does not set, mean PMC state survived.
"""
import argparse
import json
import sys

RAILS = 0x5048AA000
VOTERS = 0x504800000
REGS = (
    [(f"rail{r} enable", RAILS + 0x2000 + 4 * r) for r in range(4)]
    + [(f"agent{a} state", RAILS + 4 * a) for a in range(4)]
    + [(f"agent{a} floor", VOTERS + 0x4000 * a) for a in range(4)]
)


def _s(v):
    return (v.decode("latin-1") if isinstance(v, (bytes, bytearray)) else str(v)).replace("\x00", "")


def gate(adt):
    chosen = adt["/chosen"]
    if chosen.chip_id != 0x6040 or "J614s" not in _s(adt.target_type):
        raise SystemExit(f"refusing: chip {chosen.chip_id:#x} target {adt.target_type!r}")
    pmgr = adt["/arm-io/pmgr"]
    if "pmgr1,t6041" not in _s(pmgr._properties.get("compatible")):
        raise SystemExit(f"refusing: /arm-io/pmgr compatible {pmgr._properties.get('compatible')!r}")
    if len(pmgr.reg) <= 60 or tuple(pmgr.get_reg(60)) != (0x504000000, 0x1000000):
        raise SystemExit("refusing: /arm-io/pmgr reg[60] is not 0x504000000+0x1000000")
    disp0 = adt["/arm-io/disp0"]
    if len(disp0.reg) <= 4 or tuple(disp0.get_reg(4)) != (0x504800000, 0xBC000):
        raise SystemExit("refusing: /arm-io/disp0 reg[4] is not 0x504800000+0xbc000")
    for name, addr in REGS:
        if not 0x504000000 <= addr < 0x505000000:
            raise SystemExit(f"refusing: {name} {addr:#x} outside pmgr reg[60]")
        if "floor" in name and not 0x504800000 <= addr < 0x5048BC000:
            raise SystemExit(f"refusing: {name} {addr:#x} outside disp0 reg[4]")
    print("ADT gate OK: J614s, pmgr reg[60] 0x504000000+0x1000000, disp0 reg[4] 0x504800000+0xbc000")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--label", default="")
    a = ap.parse_args()
    sys.path.insert(0, "~/code/m1n1/proxyclient")
    from m1n1.setup import u, p  # noqa: E402

    gate(u.adt)
    res = {"label": a.label, "regs": {}}
    for name, addr in REGS:
        v1 = p.read32(addr)
        v2 = p.read32(addr)
        res["regs"][name] = {"addr": f"{addr:#x}", "read1": f"{v1:#010x}", "read2": f"{v2:#010x}",
                             "unpowered": v1 == 0xFFFFFFFF}
        print(f"{name:14s} @ {addr:#x}: {v1:#010x} {v2:#010x}{'  (all-ones: PMC not powered)' if v1 == 0xFFFFFFFF else ''}",
              flush=True)
    with open(a.out, "w") as f:
        json.dump(res, f, indent=1)
    print(f"saved {a.out}")


if __name__ == "__main__":
    main()
