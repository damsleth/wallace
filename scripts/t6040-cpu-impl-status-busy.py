#!/usr/bin/env python3
"""5015 idle run-state control (2026-11-02): busy cpu1 with m1n1 B's own udelay via smp_call and sample impl+0x100 of cpu1/cpu2/cpu4 from cpu0. Reads only; B f3437ab7 must be the running m1n1."""
# Is impl+0x100 bits 14/15/24/37 a run-state (WFE-parked) flag? Busy cpu1 with m1n1's own udelay and sample.
import sys, time, struct
sys.path.insert(0, "~/code/m1n1/proxyclient")
from m1n1.setup import *
from m1n1.proxy import GUARD
BIN = "~/code/linux-build-out/m1n1-5015-mac-20261101/m1n1-5015b-build1.bin"
UDELAY = 0x2fc74
want = open(BIN, "rb").read()[UDELAY:UDELAY + 32]
have = iface.readmem(u.base + UDELAY, 32)
assert want and have == want, f"udelay bytes differ: live {have.hex()} elf {want and want.hex()}"
print("udelay verified at", hex(u.base + UDELAY))
IMPL = {n.name: n.cpu_impl_reg[0] for n in u.adt["/cpus"]}
watch = ["cpu1", "cpu2", "cpu4"]
for a in IMPL.values(): assert 0x210000000 <= a < 0x213000000
def snap(tag):
    print(tag, " ".join(f"{n}={p.read64(IMPL[n] + 0x100):#x}" for n in watch), flush=True)
snap("before")
p.smp_call(1, u.base + UDELAY, 3000000)   # 3 s busy wait on m1n1 index 1 (MPIDR 0x1 = ADT cpu1)
t0 = time.time()
while time.time() - t0 < 2.5:
    snap(f"t={time.time()-t0:.1f}")
    time.sleep(0.3)
p.smp_wait(1)
snap("after")
