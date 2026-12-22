# T6040 SPMI safety policy

> **2026-11-11 (CJ): the hardware floor supersedes the approval gates here.** SPMI writes
> outside the floor are allowed to an ADT-verified endpoint once the register is identified and recorded. The
> "Absolute prohibitions" rail/OTP line below is floor class 2a and stands. The rest is engineering reference.

Current policy as of 2026-08-19; maintainer approval last changed 2026-08-19
(CJ: abbey-pmic bounded NVMEM allowed; the tps6598x hpm2 driver envelope signed
off — see the two new allowlist entries below).

SPMI is a transport, not a single risk class. Transactions are deny-by-default,
but an exact, ADT-verified endpoint may be approved when its controller, SID,
operation, bounds, fixture, and recovery behavior are all explicit.

## Absolute prohibitions

- **The one permanent-brick vector:** never write a **voltage-rail / regulator
  control register or an OTP/fuse** on the abbey PMIC (or any PMU), through SPMI
  or any other transport. An out-of-range rail write is permanent silicon
  damage, not a recoverable state — it is the only SPMI operation that cannot be
  undone by DFU or a power cycle. Nothing in the Linux tree issues such a write
  (the sole abbey driver is nvmem-only, below), which is exactly why the rest of
  the PMU surface is low-risk; this one line keeps it that way. A deliberate
  rail/OTP write needs a fresh, exact-register, maintainer-signed exception.
- Never issue transactions to an unknown endpoint, scan SIDs, blind-probe
  logical registers, or derive a controller address from another SoC.
- Never issue SPMI `RESET` to a PMU SID (it hard-resets the PMU — a power
  event), or an HPM firmware/update/unlock/flash command. `SLEEP`/`SHUTDOWN` to
  a PMU SID need an exact restoration contract first.
- Never treat a controller-command MMIO write as harmless merely because the
  requested slave operation is a read. Every SPMI read is initiated by a write
  to the controller command FIFO.

The PMU SPMI controllers are **enabled** (CJ, 2026-08-19, risk accepted as
extremely low). The captured J614s ADT keeps the system PMUs on `nub-spmi0`,
`nub-spmi1`, and `nub-spmi2` (children `spmi-abbeyL1`/`F1`/`F2`, `pmu,abbey`,
SID `0x0e`; plus a `btm` child on `nub-spmi0`, SID `0x0b`). These controllers
and their abbey children are **in scope**: they may be described in the DT and
addressed over SPMI for reads and for the boot-policy/RTC/NVMEM writes the
standard drivers perform (allowlist entry 2). The bright line is the first
prohibition above — no rail/OTP register writes. `aop-spmi0`, `nub-spmi3`, and
`nub-spmi4` remain prohibited unless a future policy revision names an exact
endpoint; the `btm` child has no Linux driver, so nothing binds it (leave it
undescribed rather than guess its function).

Why this changed (2026-08-19): the earlier blanket "PMUs completely out of
scope" was written during blind bring-up, before the transport was understood.
The abbey PMU is exposed to Linux **only** as an NVMEM provider
(`drivers/nvmem/apple-spmi-nvmem.c` is the sole binder of `apple,spmi-nvmem`;
it is not a regulator and has no voltage path), bound to a fixed cell layout
(`rtc_offset`, `boot_stage`, `boot_error_count`, `panic_count`, `shutdown_flag`,
`pm_setting`) that only the standard SMC RTC/reboot drivers consume. That is the
same stack production Asahi runs on every M1/M2 boot. CJ's risk acceptance rests
on that: with no rail-writing code in the tree, enabling the PMU buses adds no
brick path; the residual severity lives entirely in the one prohibited class of
register, which is called out above precisely so it stays that way.

## Current allowlist

### Entry 1 — right-side Type-C manager (hpm2)

```text
controller path: /arm-io/nub-spmi-a1
compatible:      aapl,spmi
generation:      3
controller raw /arm-io reg0: 0x309198000 / 0x4000
controller CPU physical:    0x509198000 / 0x4000
sole child:      /arm-io/nub-spmi-a1/hpm2
child compatible: usbc,sn201202x,spmi
SID:             0x0c
rid:             2
port-number:     3
port-location:   right
```

An experiment must fail closed unless every property above matches. It must
address the path directly; generic HPM iteration is not an allowlist.

**Signed-off driver envelope (CJ, 2026-08-19, ticket 305).** The reviewed
`tps6598x` SPMI transport may drive hpm2 within exactly this envelope:
probe-time `WAKEUP` + logical-register reads + `SSPS` to S0, the `INT_MASK1`
(`0x16`) write at probe, and the W1C `INT_CLEAR1` (`0x18`) per event. This is
the approved concrete R1/R2 instance for hpm2 — it supersedes, for this driver
and endpoint only, the earlier R2 note that mask/clear handling "is not
approved." No role-swap 4CC (`SWDF`/`SWUF`/`SWSr`/`SWSk`) is in this envelope;
those remain R3 and separately gated.

### Entry 2 — abbey PMU boot-policy/RTC NVRAM, bounded NVMEM only (CJ, 2026-08-19)

```text
controller path: /arm-io/nub-spmi0   (DT: nub_spmi0 / spmi@509014000)
child:           spmi-abbeyL1  (DT: pmic@e, "apple,abbey-pmic","apple,spmi-nvmem")
SID:             0x0e
access:          the upstream apple,spmi-nvmem driver ONLY, through the DT
                 nvmem-layout cells, consumed by apple,smc-rtc + apple,smc-reboot
cells in scope:  rtc_offset, boot_stage, boot_error_count, panic_count,
                 shutdown_flag  (pm_setting has no consumer and must stay unread)
```

The abbey PMU is in scope (CJ, 2026-08-19). The standard-driver path — the
upstream `apple,spmi-nvmem` provider with the boot-policy/RTC scratch cells,
consumed by `apple,smc-rtc`/`apple,smc-reboot` — is the immediately-used case
and is exactly the production Asahi RTC/clean-reboot mechanism; its worst-case
failure (a corrupt boot_stage/shutdown_flag) is DFU-recoverable, not permanent.
Bounds that still apply:

- **The one hard line:** no voltage-rail/regulator or OTP/fuse register write
  (first prohibition, top of doc). Everything else on the abbey — reads, and
  the NVMEM/boot-policy writes — is permitted. Nothing in the tree issues a rail
  write today; keep it that way.
- **Read-before-write validation (required for the write path).** The cell
  *offsets* were project-measured on this PMIC generation, not inherited from
  M1/M2. Before a Linux-initiated write path (an `apple,smc-reboot`
  shutdown/reboot) is first exercised, the attended operator must confirm the
  probe-time **reads** are sane (`boot_stage` a small integer, `panic_count`
  small, `rtc_offset` plausible). A wrong offset means a write would poke an
  unknown abbey register; the reads validate the offsets, and only then may the
  write path be trusted. `pm_setting` has no consumer — leave it unread/unwritten.
- `nub-spmi1`/`nub-spmi2` (`abbeyF1`/`abbeyF2`) are in scope on the same terms
  but have no Linux DT node or driver today, so nothing reaches them; describe
  them in the DT only if a real consumer needs them.

### The two captured ADTs (topology verified identical)

Both are 606,208 bytes and enumerate an **identical** SPMI topology (verified
2026-08-19):

```text
7a92e6e4d16cb1b5a5858beb22b22acc8e5ed4b36ed5d5ccde9b251f1da55c84  j614s-usb-port-map-20260721.adt (policy-pinned)
2fe477c613c67e44...                                               j614s-full-20260728.adt (this revision's enumeration)
```

An experiment must fail closed unless the endpoint properties above match.

`nub-spmi-a0` is not allowlisted. It contains HPM0 (left-back/DebugUSB), HPM1
(left-front), and HPM5 (class 11/port type 17). Touching it risks the recovery
tether or an unidentified function and provides no value to the right-port
test.

## Operation classes

### Class R0: reads — ANY logical register on the allowlisted endpoint

**Reads are broadly permitted.** Any logical register of the allowlisted
right-port HPM may be read, at its natural length, using the SN201202x selector
protocol:

1. SPMI Register-0 Write to select the logical register.
2. Bounded polling of selector register `0x00`.
3. Read `0x1f`, the actual register length (macOS `AppleHPMARMSPMI::readRegs`
   does this between the poll and the window read, and logs a short length).
4. Bounded extended read from data window `0x20`.

For reference only (it grants nothing): macOS writes by staging the payload at
window `0xa0`, not `0x20`, then selecting the same register again and polling
`0x00` (`AppleHPMARMSPMI::writeRegs`). Whether the second select commits the
staged bytes is inferred, not shown. Wallace's live-proven write form (ticket
095: 1-byte DATA1, 4-byte CMD1) writes `0x20` directly with no re-select. Source:
`historical records` §3.0, §8 item 2.

Revised 2026-07-29: the previous text permitted *only* logical `0x20`, one byte.
That was too narrow — it forced a policy amendment for every new observation and
left us proposing experiments (e.g. reading Status `0x1a`) that the document did
not cover. Reading cannot change PMU state, cannot request a USB-C power/role
transition, and cannot alter persistent state, so the register number is not the
thing worth gating. Useful examples now explicitly in scope: Mode `0x03`,
CMD1 `0x08` (reading it returns command status; reading never executes a
command), DATA1 `0x09`, `IntEvent1` `0x14`, `IntMask1` `0x16`, Status `0x1a`,
system power state `0x20`, and port/role status registers.

A read is still not literally write-free — the selector is transient HPM state
and the controller command FIFO is written — so R0 keeps these bounds:

- The allowlisted endpoint only (`/arm-io/nub-spmi-a1/hpm2`, SID `0x0c`), with
  the full fail-closed ADT identity gate. Reads do not license SID scanning or
  a second endpoint.
- **Never write the data window `0x20`.** Selecting a register is permitted;
  writing its contents is R1 or higher.
- **Never W1C.** Reading `0x14`/`0x18` is fine; writing them destroys event
  state and is explicitly not R0.
- Bounded polls with an explicit timeout, and no escalation: an R0 failure must
  not retry into a write, a command, or a different register.

**The `WAKEUP` preamble is part of R0.** A bare read of most registers returns
`0x00` while the HPM is inactive (live evidence, ticket 093), so an R0 candidate
may send one SPMI `WAKEUP` to the allowlisted SID, wait a bounded delay, and then
read. `WAKEUP` is live-proven twice (tickets 094 and 095), changes no persistent
state, and a reboot restores the prior condition. Without this, a read-only
experiment is likely to return nothing and burn a rig cycle for no information.

### Class R1: HPM operating-state changes

The HPM `SSPS` command targeting S0 is low physical-risk but state-changing, and
requires its own exact ticket and artifact review. It must not be silently added
as fallback behaviour to an R0 test.

(`WAKEUP` moved to R0 on 2026-07-29: it is live-proven, non-persistent, and
without it most reads return `0x00`. It remains a deliberate, logged step, not an
implicit retry.)

SPMI `SLEEP` and `SHUTDOWN` remain prohibited until a test proves the prior
state and an exact restoration contract. A reboot is recovery, not proof of an
inverse.

Live evidence on 2026-07-24: exact right-HPM2 WAKEUP activated the selector
window and exposed power state `0x07`; the separately reviewed DATA1 `00` +
CMD1 `SSPS` sequence then produced state `0x00`. This proves only HPM S0.
It does not authorize role/VBUS/config, interrupt handling, PHY, or storage.

### Class R2: interrupt/event handling

Saving/restoring an interrupt mask can be reviewed, but clearing W1C event
registers destroys information and is not automatically reversible. The
existing generic path's all-ones `IntClear1` plus zero `IntMask1` sequence is
not approved. Any R2 candidate must name each register, preserve the original
mask, avoid broad event clear, and describe handoff to Linux.

On this part the registers are `IntEvent1` = `0x14` (9 bytes, read),
`IntMask1` = `0x16` (8 bytes on class 10), and `IntClear1` = `0x18` (9 bytes,
W1C). Note that the class-10 host-transition path in R3 below reaches `0x18`
and `0x16` on its own, so an R3 candidate inherits these R2 requirements
whether or not it is labelled an interrupt experiment.

No standalone R2 interrupt-mask *experiment* has run. **However**, CJ signed
off (2026-08-19, ticket 305) the `tps6598x` driver's own use of `INT_MASK1`
(`0x16`) write at probe and W1C `INT_CLEAR1` (`0x18`) per event, as part of the
Entry-1 driver envelope above — that is the approved R2 instance for hpm2 via
the reviewed driver. The "not approved" text here refers to the *generic
hand-rolled* all-ones-clear / zero-mask sequence, which remains unapproved.

### Class R3: connector role, VBUS, and PHY transition

HPM logical addresses `0x14`, `0x16`, `0x18`, `0x23`, `0x24`, `0x50`, and
`0x55`, Type-C role/source policy, VBUS/VCONN, eUSB2 repeater, and ATC PHY
writes require a complete host-transition and detach/rollback design. They are
not permanently banned, but each exact sequence is separately gated.

Keep direct right-port USB3 (2016,
305) separate from the offline
Thunderbolt/PCIe-C audit.
A tunneled accessory result does not qualify direct USB3, DP alt mode, or
VBUS/VCONN sourcing on Wallace.

The data-control, interrupt-clear and interrupt-mask registers require special care:
`0x50` must be read and saved before mutation, and bit 13's W1C-vs-RW semantics remain
unproven; `0x18` consumes event state irreversibly; and `0x16` needs a restoration
contract. Registers `0x23`, `0x24`, and `0x55` remain gated because their behavior
and recovery path on this endpoint are unproven.

This remains an explicit R3 no-go. Ticket 096 records the proposed R3 sequence
as withdrawn because it only selected data role and lacked a complete
rollback. No VBUS-off
operation exists in either direction (macOS has no VBUS primitive at all on this
port); the `0x18` W1C consumption is irreversible; and there is no restoration
for the interrupt mask, the detect state, or the observed pre-SSPS state `0x07`.
Apple performs no cross-layer teardown on detach, so there is no composition
order to copy for HPM <-> eUSB2 repeater <-> ATC PHY <-> ACIO/DWC3 either. Do
not build or run tickets 102–108 until new primary evidence closes those
boundaries.

R3 tests may use only a known passive sink such as the bus-powered USB memory
stick. Never attach a charger, powered dock, another host, or any externally
powered source during an unproven source-role/VBUS experiment.

## Requirements for every live SPMI experiment

- Hold the Wallace rig lease and obtain explicit maintainer approval for the
  exact artifact hash.
- Pin and verify the m1n1 commit, binary hash, ADT identity, controller path,
  generation, base, child compatible, SID, and port location.
- Address only `nub-spmi-a1/hpm2`; do not iterate buses, HPMs, or SIDs.
- Bound every FIFO wait, selector poll, command poll, and retry. Fail closed on
  any unexpected reply, value, timeout, or leftover FIFO entry.
- Log the exact SPMI opcode, SID, logical register, length, data (for writes),
  response, and stop boundary.
- Change one operation class per experiment. Reading several registers in one
  R0 candidate is fine — that is one class. An R0 failure must not fall
  through to WAKEUP, SSPS, IRQ, VBUS, or PHY actions.
- Keep DebugUSB on left-back/HPM0 and the test device on right/HPM2.
- Stop on SError, timeout, unexpected reset, loss of recovery transport, or any
  access outside the manifest. Recover with the documented warm reboot, then a
  power cycle if necessary.

Ticket 118 completed a healthy proxy control after the earlier post-095
recovery failure. The transient remains unattributed; every later SPMI
experiment still requires a fresh healthy proxy check and normal recovery
gate.

## Right-port USB host (2026-12-21)

The right-hand port (`hpm2`) has run as a USB 3 host with VBUS from the Mac, with one bus-powered memory stick, on a
kernel that is not published here yet, where the PD driver now binds at every boot. Once it is bound, the port controller takes the
source role on its own toward whatever is plugged in. Chargers, docks, powered hubs, other hosts and Thunderbolt devices
are untested: do not attach them. The left ports and `nub_spmi_a0` stay off.

## Current implementation lead

upstream `tps6598x-spmi` branch at
`dcc5f1bccbbe986099f218e9057f7fa99a0b1fe2` matches the
Gen3/SN201202x topology but is not an approved live artifact. Its generic
iteration, automatic power-state commands, interrupt mutation, and recovery
behavior exceed this allowlist.

Wallace has an offline, uncalled port of the transport. It deliberately does not run
from `usb_init()` and does not expose a proven VBUS-enable path. Any future
candidate must select only HPM2 and implement only the operation class named by
its ticket.

