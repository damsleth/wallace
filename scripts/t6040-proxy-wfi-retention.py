#!/usr/bin/env python3
"""5015 / 5039 proxy-only WFI retention experiment.

Question: does WFI on an m1n1-started M4 secondary enter retention and lose its GPRs,
or does it wake with state intact?

On the target secondary (smp_call, MMU off, EL2), a stub:
  saves x19-x30, sp, DAIF, TPIDR_EL0/TPIDRRO_EL0 to area A; masks DAIF;
  dumps the system registers in SYSREGS (probed on cpu0 first; UNDEF ones are dropped) to B;
  arms the EL2 physical timer (CNTP_* under E2H) --ms out; sets sp = B;
  fills x0-x30 with sentinels 0x5Exx..10nn (and v0/v1/v31 with --fp); dsb sy; wfi;
  then stores x0-x30, sp, TPIDR_EL2, SP_EL0 (FPCR, q regs with --fp), CNTP_CTL, the
  elapsed counter and SYSREGS again to B, disables the timer, writes a completion marker,
  writes back TPIDR_EL2, SP_EL0 and VBAR_EL2 from their pre-WFI values, and restores.
After the WFI the stub relies on nothing but the PC: it stashes x0 in TPIDR_EL0 and
rebuilds B's address from movz/movk immediates assembled into the code (5039: rwfi, which
keeps x18-x30/q0-q31 on the stack, still dies, so sp and system registers are suspects;
the old TPIDRRO_EL0 anchor would have spun silently if those were lost). TPIDRRO_EL0 is
still set to B before the WFI and read back after, as one more retention canary.
By default the stub also seeds SP_EL0, SP_EL1, TPIDR_EL1 and (secondary, SCTLR_EL2.M == 0 only)
MAIR_EL2 with distinct sentinels after the pre-WFI dump, since they read 0 under the MMU-off m1n1
and a loss to 0 was invisible (5015 A run 2); --no-seeds turns that off. PSTATE fields and
ISR_EL1/DISR_EL1 are read too: XNU masks SError (A) before idle, Linux does not.
--pac-sentinels (CJ's go) also writes sentinels to the APDB and APGA keys (used by neither
m1n1 nor Linux pac-ret) so a key loss is visible even if the keys read 0; restored after.

cpu0 polls B for the marker (it never calls smp_wait, so a lost core costs that core,
not the proxy) and samples the target's cpu-impl-reg+0x100 (ADT-derived, read-only).
A control run with NOP in place of WFI runs first; the WFI runs only if it passes.

--cpu0 also runs the stub on the boot core through p.call. If cpu0 loses state there,
the proxy dies and the rig needs a reboot; it needs --cpu0-accept-proxy-loss.
--spin-table-off (from `nm` of the RUNNING m1n1 ELF) dumps every spin_table flag before
and after, so a core re-entering m1n1 through RVBAR (reset, not retention) shows up.

Writes: heap buffers only, the target core's own CNTP_CTL/CVAL, TPIDR_EL0/TPIDRRO_EL0
(both restored), TPIDR_EL2/SP_EL0/VBAR_EL2 rewritten with their own pre-WFI values (a no-op
unless the WFI lost them); the default seeds in SP_EL0/SP_EL1/TPIDR_EL1/MAIR_EL2 (restored); with --pac-sentinels the APDB/APGA keys (restored); with --cyc-ovrd-mode2 (CJ's go only) also that core's CYC_OVRD, restored after. No MMIO write, no SMC, no SPMI. Hold the rig lease; the proxy m1n1
(rollback 1394c345) must be running with secondaries started by this script.
"""
from __future__ import annotations

import argparse
import hashlib
import struct
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, "~/code/m1n1/proxyclient")
from m1n1.setup import *  # noqa: E402,F403  (u, p, iface)
from m1n1.asm import ARMAsm  # noqa: E402

WALLACE = Path(__file__).resolve().parent.parent
PAIRS = [(19, 20), (21, 22), (23, 24), (25, 26), (27, 28), (29, 30)]
MARKER = 0x600DF00D
B_SIZE = 0x800
PRE, POST = 0x400, 0x600   # SYSREGS dumps in B, 8 bytes each, at most 64
TPIDRRO_POST = 376
PAC_SENT = {(3, 0, 2, 2, 2): 0xDB10_0000_0000_0001, (3, 0, 2, 2, 3): 0xDB11_0000_0000_0002,
            (3, 0, 2, 3, 0): 0x6A10_0000_0000_0003, (3, 0, 2, 3, 1): 0x6A11_0000_0000_0004}
# Default-on seeds (no CJ go: registers a parked m1n1 secondary does not use, the same class as
# TPIDRRO_EL0). Under the MMU-off m1n1 these read 0 before the WFI, so a loss to 0 was invisible
# (5015 A run 2); SP_EL0 is `current` under Linux VHE. Written after the pre-WFI dump, compared
# after the WFI, restored from the pre-WFI values. MAIR_EL2 is seeded only when the stub sees
# SCTLR_EL2.M == 0 (stage 1 off, so MAIR is not consulted) and never on cpu0 (proxy MMU on).
SP_EL0 = (3, 0, 4, 1, 0)
MAIR_EL2 = (3, 4, 10, 2, 0)
SEEDS = {SP_EL0: 0x5E0E_0000_0000_E0E0, (3, 4, 4, 1, 0): 0x5E1E_0000_0000_E1E1,
         (3, 0, 13, 0, 4): 0x7D1E_0000_0000_D1D1, MAIR_EL2: 0x0000_BB44_040C_FF08}
MAIR_SEEDED = 368   # B offset: 1 if the stub seeded MAIR_EL2
# Read before and after the WFI. Architectural ones are probed on cpu0 (UNDEF -> dropped);
# the IMPDEF ones were already read on secondaries by t6040-cpu-sysreg-diff.py (5015 step 2/run3).
# "vol" = expected to change on its own (exception or timer state), shown but not a loss.
SYSREGS = [
    ("SP_EL1", (3, 4, 4, 1, 0), ""), ("TPIDR_EL1", (3, 0, 13, 0, 4), ""),
    ("VBAR_EL2", (3, 4, 12, 0, 0), "restore"), ("SCTLR_EL2", (3, 4, 1, 0, 0), ""),
    ("ACTLR_EL2", (3, 4, 1, 0, 1), ""), ("HCR_EL2", (3, 4, 1, 1, 0), ""),
    ("CPTR_EL2", (3, 4, 1, 1, 2), ""), ("TCR_EL2", (3, 4, 2, 0, 2), ""),
    ("TTBR0_EL2", (3, 4, 2, 0, 0), ""), ("TTBR1_EL2", (3, 4, 2, 0, 1), ""),
    ("MAIR_EL2", (3, 4, 10, 2, 0), ""), ("CNTHCTL_EL2", (3, 4, 14, 1, 0), ""),
    ("CNTVOFF_EL2", (3, 4, 14, 0, 3), ""), ("SCTLR_EL12", (3, 5, 1, 0, 0), ""),
    ("TTBR0_EL12", (3, 5, 2, 0, 0), ""), ("VBAR_EL12", (3, 5, 12, 0, 0), ""),
    ("ELR_EL2", (3, 4, 4, 0, 1), "vol"), ("SPSR_EL2", (3, 4, 4, 0, 0), "vol"),
    ("ESR_EL2", (3, 4, 5, 2, 0), "vol"), ("FAR_EL2", (3, 4, 6, 0, 0), "vol"),
    ("CNTV_CTL_EL0", (3, 3, 14, 3, 1), "vol"),
    ("APIAKEYLO_EL1", (3, 0, 2, 1, 0), "pac"), ("APIAKEYHI_EL1", (3, 0, 2, 1, 1), "pac"),
    ("APIBKEYLO_EL1", (3, 0, 2, 1, 2), "pac"), ("APIBKEYHI_EL1", (3, 0, 2, 1, 3), "pac"),
    ("APDAKEYLO_EL1", (3, 0, 2, 2, 0), "pac"), ("APDAKEYHI_EL1", (3, 0, 2, 2, 1), "pac"),
    ("APDBKEYLO_EL1", (3, 0, 2, 2, 2), "pac"), ("APDBKEYHI_EL1", (3, 0, 2, 2, 3), "pac"),
    ("APGAKEYLO_EL1", (3, 0, 2, 3, 0), "pac"), ("APGAKEYHI_EL1", (3, 0, 2, 3, 1), "pac"),
    # PSTATE fields and pending exceptions (2026-11-02): XNU masks A|I|F before idle
    # Linux masks only I|F, so a pending SError at wake
    # (ISR_EL1.A, bit 8) would kill Linux and stay hidden under the stub's DAIF mask.
    ("ISR_EL1", (3, 0, 12, 1, 0), "vol"), ("DISR_EL1", (3, 0, 12, 1, 1), "vol"),
    ("DAIF", (3, 3, 4, 2, 1), ""), ("SPSel", (3, 0, 4, 2, 0), ""),
    ("CurrentEL", (3, 0, 4, 2, 2), ""), ("PAN", (3, 0, 4, 2, 3), ""),
    ("UAO", (3, 0, 4, 2, 4), ""), ("DIT", (3, 3, 4, 2, 5), ""),
    ("SSBS", (3, 3, 4, 2, 6), ""), ("SVCR", (3, 3, 4, 2, 2), ""),
    ("SIQ_CFG_EL1", (3, 4, 15, 10, 4), "impdef"), ("CYC_OVRD", (3, 5, 15, 5, 0), "impdef"),
    ("ACC_OVRD", (3, 5, 15, 6, 0), "impdef"), ("S3_1_C15_C7_4", (3, 1, 15, 7, 4), "impdef"),
    ("S3_1_C15_C0_5", (3, 1, 15, 0, 5), "impdef vol"), ("S3_1_C15_C13_4", (3, 1, 15, 13, 4), "impdef"),
    ("S3_1_C15_C1_5", (3, 1, 15, 1, 5), "impdef"), ("S3_4_C15_C14_6", (3, 4, 15, 14, 6), "impdef"),
    # Per-core FIQ/IPI routing (2026-11-02, read only, probed on cpu0 like the architectural set):
    # the stub wakes by the EL2 timer only, so a retention reset of the fast-IPI or FIQ controls
    # would stay hidden, and in Linux a lost or deferred IPI is a silent hang.
    # IPI_SR_EL1 is write-1-to-clear: read it, never write it.
    ("IPI_CR_EL1", (3, 5, 15, 3, 1), "impdef probe"), ("IPI_SR_EL1", (3, 5, 15, 1, 1), "impdef probe vol"),
    ("PMCR0_EL1", (3, 1, 15, 0, 0), "impdef probe"),
    ("VM_TMR_FIQ_ENA_EL2", (3, 5, 15, 1, 3), "impdef probe"),
]
ST_SIZE, ST_FLAG, ST_TARGET = 64, 8, 16


def sentinel(n: int) -> int:
    return (0x5E00 | n) << 48 | (0x1000 + n)


def enc(e: tuple) -> str:
    return "s{}_{}_c{}_c{}_{}".format(*e)


def mov64(r: str, v: int) -> list[str]:
    return [f"movz {r}, #{v & 0xffff:#x}"] + [
        f"movk {r}, #{(v >> s) & 0xffff:#x}, lsl #{s}" for s in (16, 32, 48)]


def stub(fp: bool, do_wfi: bool, cyc: bool, Baddr: int, regs: list, pac_sent: bool,
         seeds: dict) -> str:
    """x0 = A (save area), x1 = B (dump, 16-aligned, also at Baddr), x2 = timer ticks.
    regs = the probed SYSREGS entries; seeds = the SEEDS to plant (may include MAIR_EL2,
    which the stub plants only if SCTLR_EL2.M == 0). Returns 0x600d."""
    assert len(regs) <= 64
    L = ["mrs x9, daif", "msr daifset, #0xf"]
    L += [f"stp x{a}, x{b}, [x0, #{i * 16}]" for i, (a, b) in enumerate(PAIRS)]
    L += ["mov x10, sp", "stp x10, x9, [x0, #96]",
          "mrs x10, tpidr_el0", "mrs x11, tpidrro_el0", "stp x10, x11, [x0, #112]",
          "str x0, [x1, #512]",
          "mrs x10, tpidr_el2", "mrs x11, sp_el0", "str x10, [x1, #520]", "str x11, [x1, #528]",
          "msr tpidrro_el0, x1"]
    for i, (_, e, _) in enumerate(regs):
        L += [f"mrs x10, {enc(e)}", f"str x10, [x1, #{PRE + i * 8}]"]
    if pac_sent:
        L += [x for e, v in PAC_SENT.items() for x in mov64("x10", v) + [f"msr {enc(e)}, x10"]]
        L += ["isb"]
    for e, v in seeds.items():
        if e == MAIR_EL2:
            L += ["mrs x11, sctlr_el2", "tbnz x11, #0, 2f"] + mov64("x10", v) + [
                  f"msr {enc(e)}, x10", "mov x11, #1", f"str x11, [x1, #{MAIR_SEEDED}]", "2:"]
        else:
            L += mov64("x10", v) + [f"msr {enc(e)}, x10"]
    L += ["isb"]
    if cyc:
        # m1n1 init_cpu on M1-M3 (chickens.c): FIQ/IRQ mode 0, WFI mode 2 ("up"), retention on.
        L += ["mrs x10, s3_5_c15_c5_0", "str x10, [x1, #544]",
              "movz x12, #0x3f0, lsl #16", "orr x12, x12, #1", "bic x11, x10, x12",
              "orr x11, x11, #0x2000000", "msr s3_5_c15_c5_0, x11", "isb",
              "mrs x11, s3_5_c15_c5_0", "str x11, [x1, #552]"]
    if fp:
        L += ["mrs x10, fpcr", "str x10, [x1, #536]",
              "movz x10, #0xF00D, lsl #48", "movk x10, #0x0001", "dup v0.2d, x10",
              "add x10, x10, #1", "dup v1.2d, x10", "add x10, x10, #1", "dup v31.2d, x10"]
    L += ["isb", "mrs x10, cntpct_el0", "str x10, [x1, #296]",
          "add x10, x10, x2", "msr cntp_cval_el0, x10", "mov x10, #1", "msr cntp_ctl_el0, x10",
          "mov sp, x1"]
    for n in range(31):
        L += [f"movz x{n}, #{0x5E00 | n:#x}, lsl #48", f"movk x{n}, #{0x1000 + n:#x}"]
    L += ["dsb sy", "wfi" if do_wfi else "nop"]
    # From here only the PC is trusted: x0 -> TPIDR_EL0, B rebuilt from immediates.
    L += ["msr tpidr_el0, x0"] + mov64("x0", Baddr)
    L += [f"str x{n}, [x0, #{n * 8}]" for n in range(1, 31)]
    L += ["mrs x1, tpidr_el0", "str x1, [x0, #0]",
          "mov x1, sp", "str x1, [x0, #248]",
          "mrs x1, tpidr_el2", "str x1, [x0, #256]",
          "mrs x1, sp_el0", "str x1, [x0, #264]",
          "mrs x1, tpidrro_el0", f"str x1, [x0, #{TPIDRRO_POST}]"]
    for i, (_, e, _) in enumerate(regs):
        L += [f"mrs x1, {enc(e)}", f"str x1, [x0, #{POST + i * 8}]"]
    if fp:
        L += ["mrs x1, fpcr", "str x1, [x0, #272]",
              "str q0, [x0, #320]", "str q1, [x0, #336]", "str q31, [x0, #352]"]
    if cyc:
        L += ["ldr x1, [x0, #544]", "msr s3_5_c15_c5_0, x1", "isb",
              "mrs x1, s3_5_c15_c5_0", "str x1, [x0, #560]"]
    L += ["mrs x1, cntp_ctl_el0", "str x1, [x0, #280]",
          "isb", "mrs x1, cntpct_el0", "str x1, [x0, #288]",
          "msr cntp_ctl_el0, xzr", "isb",
          f"movz x1, #{MARKER >> 16:#x}, lsl #16", f"movk x1, #{MARKER & 0xffff:#x}",
          "str x1, [x0, #384]", "dsb sy",
          # Write back what m1n1 needs to survive the return, from the pre-WFI values.
          "ldr x10, [x0, #520]", "msr tpidr_el2, x10", "ldr x10, [x0, #528]", "msr sp_el0, x10"]
    for i, (_, e, flags) in enumerate(regs):
        if "restore" in flags or (pac_sent and e in PAC_SENT) or (e in seeds and e != MAIR_EL2):
            L += [f"ldr x10, [x0, #{PRE + i * 8}]", f"msr {enc(e)}, x10"]
        elif e == MAIR_EL2 and e in seeds:
            L += [f"ldr x10, [x0, #{MAIR_SEEDED}]", "cbz x10, 3f",
                  f"ldr x10, [x0, #{PRE + i * 8}]", f"msr {enc(e)}, x10", "3:"]
    L += ["isb",
          "ldr x9, [x0, #512]",
          "ldp x10, x11, [x9, #112]", "msr tpidr_el0, x10", "msr tpidrro_el0, x11",
          "ldp x10, x11, [x9, #96]", "mov sp, x10"]
    L += [f"ldp x{a}, x{b}, [x9, #{i * 16}]" for i, (a, b) in enumerate(PAIRS)]
    L += ["msr daif, x11", "mov x0, #0x600d", "ret"]
    return "\n".join(L)


def q(addr: int) -> int:
    return struct.unpack("<Q", iface.readmem(addr, 8))[0]


def spin_flags(base: int | None, n: int) -> list[int] | None:
    if base is None:
        return None
    return [q(base + i * ST_SIZE + ST_FLAG) for i in range(n)]


def report(B: bytes, fp: bool, tag: str, cyc: bool, regs: list, Baddr: int,
           pac_sent: bool, seeds: dict) -> str:
    """Returns "kept", or "LOST:" + what changed (GPRs, sp, system registers)."""
    w = lambda o: struct.unpack_from("<Q", B, o)[0]  # noqa: E731
    if cyc:
        print(f"[{tag}] CYC_OVRD before={w(544):#x} written-readback={w(552):#x} restored={w(560):#x} "
              f"WFI mode {(w(552) >> 24) & 3} ({'STUCK' if (w(552) >> 24) & 3 == 2 else 'NOT applied'})",
              flush=True)
    lost = [n for n in range(31) if w(n * 8) != sentinel(n)]
    print(f"[{tag}] GPRs kept: {31 - len(lost)}/31; changed: "
          + (", ".join(f"x{n}={w(n * 8):#x}" for n in lost) or "none"), flush=True)
    print(f"[{tag}] sp={w(248):#x} TPIDR_EL2 {w(520):#x}->{w(256):#x} "
          f"SP_EL0 {w(528):#x}->{w(264):#x} CNTP_CTL={w(280):#x} "
          f"elapsed={w(288) - w(296)} ticks", flush=True)
    if fp:
        qs = [B[o:o + 16].hex() for o in (320, 336, 352)]
        print(f"[{tag}] FPCR {w(536):#x}->{w(272):#x} q0={qs[0]} q1={qs[1]} q31={qs[2]}", flush=True)
    bad = [f"x{n}" for n in lost]
    if fp:
        # The stub fills v0/v1/v31 (both lanes) with 0xF00D_0000_0000_0001/2/3 and saves FPCR first.
        for qn, off, v in (("q0", 320, 0xF00D_0000_0000_0001), ("q1", 336, 0xF00D_0000_0000_0002),
                           ("q31", 352, 0xF00D_0000_0000_0003)):
            if B[off:off + 16] != struct.pack("<QQ", v, v):
                bad.append(qn)
        if w(272) != w(536):
            bad.append("FPCR")
    if w(248) != Baddr:
        bad.append("sp")
    if w(256) != w(520):
        bad.append("TPIDR_EL2")
    sp0_want = seeds.get(SP_EL0, w(528))
    if w(264) != sp0_want:
        bad.append("SP_EL0")
    if SP_EL0 in seeds:
        print(f"[{tag}] SP_EL0 seeded {sp0_want:#x}, after the WFI {w(264):#x}", flush=True)
    if w(TPIDRRO_POST) != Baddr:
        bad.append("TPIDRRO_EL0")
    print(f"[{tag}] TPIDRRO_EL0 after={w(TPIDRRO_POST):#x} (set to B={Baddr:#x})", flush=True)
    for i, (name, _, flags) in enumerate(regs):
        pre, post = w(PRE + i * 8), w(POST + i * 8)
        e = SYSREGS[[r[0] for r in SYSREGS].index(name)][1]
        want = PAC_SENT[e] if pac_sent and e in PAC_SENT else pre
        if e in seeds and (e != MAIR_EL2 or w(MAIR_SEEDED) == 1):
            want = seeds[e]
        mark = "same" if post == want else ("changed (volatile)" if "vol" in flags else "CHANGED")
        if post != want and "vol" not in flags:
            bad.append(name)
        print(f"[{tag}] {name:15s} {pre:#018x} -> {post:#018x}  {mark}"
              + (f" (sentinel {want:#x})" if want != pre else ""), flush=True)
    if MAIR_EL2 in seeds and w(MAIR_SEEDED) != 1:
        print(f"[{tag}] note: SCTLR_EL2.M was 1, MAIR_EL2 not seeded", flush=True)
    pac_pre = [w(PRE + i * 8) for i, r in enumerate(regs) if "pac" in r[2]]
    if not pac_sent and pac_pre and not any(pac_pre):
        print(f"[{tag}] note: all PAC keys read 0 before the WFI; a loss to 0 is invisible "
              "(--pac-sentinels, CJ's go)", flush=True)
    return "kept" if not bad else "LOST:" + ",".join(bad)


def probe_sysregs(pac_sent: bool) -> list:
    """Architectural SYSREGS that read on cpu0 without UNDEF (proxy guard); IMPDEF as listed."""
    ok = []
    for r in SYSREGS:
        if "impdef" not in r[2] or "probe" in r[2]:
            try:
                u.mrs(r[1], silent=True)
            except Exception:  # noqa: BLE001  (UNDEF under the guard)
                print(f"sysreg {r[0]} {r[1]} UNDEF on cpu0; dropped", flush=True)
                continue
        ok.append(r)
    if pac_sent and not all(any(r[1] == e for r in ok) for e in PAC_SENT):
        raise SystemExit("--pac-sentinels: APDB/APGA keys not readable on cpu0; refusing")
    return ok


def run(cpu: int, build, fp: bool, ticks: int, timeout: float, impl: int | None, tag: str):
    """build(B) -> stub bytes. Returns (completed, dump bytes, B)."""
    A = p.memalign(0x40, 0x100)
    B = p.memalign(0x40, B_SIZE)
    C = p.memalign(0x4000, 0x4000)
    code = build(B)
    assert len(code) <= 0x4000, len(code)
    print(f"[{tag}] stub {len(code)} B sha256 {hashlib.sha256(code).hexdigest()[:16]} B={B:#x}",
          flush=True)
    iface.writemem(A, bytes(0x100))
    iface.writemem(B, bytes(B_SIZE))
    iface.writemem(C, code)
    p.dc_cvac(A, 0x100)
    p.dc_cvac(B, B_SIZE)
    p.dc_cvau(C, len(code))
    p.ic_ivau(C, len(code))
    p.dc_cvac(C, len(code))   # secondaries fetch MMU-off: clean to PoC
    if cpu == 0:
        ret = p.call(C, A, B, ticks)
        print(f"[{tag}] cpu0 returned {ret:#x}", flush=True)
    else:
        p.smp_call(cpu, C, A, B, ticks)
    t0 = time.time()
    done = False
    while time.time() - t0 < timeout:
        p.dc_civac(B, B_SIZE)
        if q(B + 384) == MARKER:
            done = True
            break
        if impl is not None:
            print(f"[{tag}] t={time.time() - t0:.2f}s impl+0x100={q(impl + 0x100):#x}", flush=True)
        time.sleep(0.05 if ticks < 24_000_000 else 0.3)
    p.dc_civac(B, B_SIZE)
    return done, iface.readmem(B, B_SIZE), B


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--cpu", type=int, default=1, help="m1n1 secondary index (default 1)")
    ap.add_argument("--ms", type=int, default=10, help="timer wake after this many ms")
    ap.add_argument("--fp", action="store_true", help="also check FPCR and q0/q1/q31 (traps if FP is off)")
    ap.add_argument("--cpu0", action="store_true", help="afterwards run the WFI stub on the boot core")
    ap.add_argument("--impl-sample", action="store_true",
                    help="poll the target's cpu-impl-reg+0x100 while waiting (OFF by default: on 2026-11-02 this MMIO read\n                    took a SYNC abort on cpu0 and an L2C SError while cpu1 sat in WFI, and m1n1 rebooted)")
    ap.add_argument("--cpu0-accept-proxy-loss", action="store_true")
    ap.add_argument("--cyc-ovrd-mode2", action="store_true",
                    help="IMPDEF WRITE, needs CJ's go: on the target core set "
                         "CYC_OVRD WFI mode 2 as m1n1 does on M1-M3, around both runs; restored after")
    ap.add_argument("--pac-sentinels", action="store_true",
                    help="SYSREG WRITE, needs CJ's go: put sentinels in the target core's APDB/APGA "
                         "keys before the WFI (neither m1n1 nor Linux pac-ret uses them); restored after")
    ap.add_argument("--no-seeds", action="store_true",
                    help="do not plant the default SP_EL0/SP_EL1/TPIDR_EL1/MAIR_EL2 sentinels")
    ap.add_argument("--spin-table-off", type=lambda s: int(s, 0),
                    help="spin_table offset from `nm` of the RUNNING m1n1 ELF")
    a = ap.parse_args()
    st = subprocess.run([str(WALLACE / "scripts/rig-lease.sh"), "status"], capture_output=True, text=True)
    if "HELD by" not in st.stdout:
        print("no rig lease held; refusing", file=sys.stderr)
        return 2
    if a.cpu0 and not a.cpu0_accept_proxy_loss:
        print("--cpu0 needs --cpu0-accept-proxy-loss", file=sys.stderr)
        return 2
    print(f"target-type={u.adt.target_type!r} chip-id={u.adt['/chosen'].chip_id:#x}", flush=True)
    if u.adt["/chosen"].chip_id != 0x6040:
        print("not T6040; refusing", file=sys.stderr)
        return 2
    freq = u.mrs((3, 3, 14, 0, 0))   # CNTFRQ_EL0
    regs = probe_sysregs(a.pac_sentinels)
    names = {r[1] for r in regs} | {SP_EL0}
    seeds = {} if a.no_seeds else {e: v for e, v in SEEDS.items() if e in names}
    seeds0 = {e: v for e, v in seeds.items() if e != MAIR_EL2}   # cpu0: proxy MMU is on
    print(f"seeds: {[f'{enc(e)}={v:#x}' for e, v in seeds.items()]}", flush=True)
    print(f"sysregs dumped around the WFI: {len(regs)}/{len(SYSREGS)}", flush=True)
    ticks = freq * a.ms // 1000
    impl_by_name = {n.name: n.cpu_impl_reg[0] for n in u.adt["/cpus"]}
    for v in impl_by_name.values():
        assert 0x210000000 <= v < 0x213000000, hex(v)
    p.smp_start_secondaries()
    print(f"CNTFRQ={freq} ticks={ticks} ({a.ms} ms); alive(cpu{a.cpu})={p.smp_is_alive(a.cpu)}", flush=True)
    # m1n1 index i is not the ADT name in general; use the ADT node whose reg matches the core's MPIDR.
    tgt_mpidr = None
    if a.spin_table_off is not None:
        tgt_mpidr = q(u.base + a.spin_table_off + a.cpu * ST_SIZE)
    impl = None
    for n in u.adt["/cpus"]:
        try:
            if tgt_mpidr is not None and (n.reg & 0xffffff) == (tgt_mpidr & 0xffffff):
                impl = n.cpu_impl_reg[0]
        except AttributeError:
            pass
    if impl is None and a.cpu == 1:
        impl = impl_by_name.get("cpu1")   # 5015 runs: m1n1 index 1 = MPIDR 0x1 = ADT cpu1
    st_base = None if a.spin_table_off is None else u.base + a.spin_table_off
    ncpu = len(list(u.adt["/cpus"]))
    print(f"spin flags before: {spin_flags(st_base, ncpu)}", flush=True)

    results = {}
    for tag, do_wfi in (("control-nop", False), ("wfi", True)):
        build = lambda Ba, w=do_wfi: ARMAsm(  # noqa: E731
            stub(a.fp, w, a.cyc_ovrd_mode2, Ba, regs, a.pac_sentinels, seeds), 0).data
        done, B, Ba = run(a.cpu, build, a.fp, ticks, max(3.0, 3 * a.ms / 1000 + 2),
                          impl if a.impl_sample else None, tag)
        if not done:
            print(f"[{tag}] NO COMPLETION on cpu{a.cpu}: state lost (or never woke). "
                  f"Do not call cpu{a.cpu} again; spin flags now: {spin_flags(st_base, ncpu)}", flush=True)
            results[tag] = "no-completion"
            break
        results[tag] = report(B, a.fp, tag, a.cyc_ovrd_mode2, regs, Ba, a.pac_sentinels, seeds)
        if tag == "control-nop" and results[tag] != "kept":
            print("control failed: plumbing is wrong; not running WFI", flush=True)
            break
        if tag == "control-nop" and a.cyc_ovrd_mode2 and (struct.unpack_from("<Q", B, 552)[0] >> 24) & 3 != 2:
            results["cyc_ovrd"] = "write-not-applied"
            print("CYC_OVRD WFI mode 2 did not stick; the WFI run would equal the plain one, skipping", flush=True)
            break
    if a.cpu0 and results.get("wfi", "no-completion") != "no-completion":
        build0 = lambda Ba: ARMAsm(stub(a.fp, True, False, Ba, regs, a.pac_sentinels, seeds0),  # noqa: E731
                                   0).data
        done, B, Ba = run(0, build0, a.fp, ticks, 5.0, None, "cpu0-wfi")
        results["cpu0-wfi"] = (report(B, a.fp, "cpu0-wfi", False, regs, Ba, a.pac_sentinels, seeds0)
                               if done else "no-completion")
    print(f"spin flags after: {spin_flags(st_base, ncpu)}", flush=True)
    print(f"WFI-RETENTION RESULT cpu={a.cpu} ms={a.ms} fp={a.fp} cyc_mode2={a.cyc_ovrd_mode2} "
          f"pac_sentinels={a.pac_sentinels} seeds={not a.no_seeds} {results}",
          flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
