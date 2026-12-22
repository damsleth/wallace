# Power states on the M4 Pro under Wallace 7.3 (w1/w2/w4), compared with macOS

What each part of the T6040 (J614s, MacBook Pro 14" M4 Pro) does with power under our daily kernel, how that adds up
to whole-system watts, and how far that is from macOS. Written 2026-11-09 and updated the same night with
6008 stage A and 2023 cycle 1 on w4 (w2 + `&cpuidle`). This is a reference doc, not status.

Tags as in the rest of the repo: **C** = seen in a log or in code, **I** = inferred, **U** = unknown.

## 1. Summary

- **Awake and idle, the M4 draws about 3.4-4.3 W under Linux** (screen on, nothing running). The exact figure
  depends on how it is measured: 3.42 W from the coarse battery gauge on w2 (superseded), about 4.0 W from the SMC's system-power sensor
  (`PSTR`) on both w1 and w2, and **3.66 W on w4** where the `BAAC` coulomb counter and `PSTR` agree (2023). Section 2
  explains the disagreement.
- **Frozen (s2idle) on w4 it draws about 3.26 W**, from the `BAAC` coulomb counter over a 399 s freeze (2023 cycle 2,
  battery, cable out). That is only about 0.4 W less than awake idle. The earlier w2 figure of ~2.1 W came from the
  coarse `energy_now` gauge (17 steps over the interval) and is **superseded** (WALLACE-M1, 2023). On the old 7.1 line,
  freezing saved almost nothing either (~5 W both ways).
- **Why it is not lower:** Linux s2idle only freezes software. The GPU, its power manager (PMP), the NVMe controller
  (ANS) and their power domains are deliberately kept on, the panel is probably still lit (no display driver on
  w1/w2), the CPUs keep waking up for timer ticks (no cpuidle driver on w2), and the SoC never enters Apple's real
  system-sleep state.
- **w4 (w2 + `&cpuidle`), 2026-11-09:** idle cores and clusters power-gate in hardware under the 7.3 WFI (6008 stage
  A), and cpuidle fixes s2idle timekeeping: across a ~906 s freeze MONOTONIC moved +22.5 s against BOOTTIME +928.7 s,
  with no watchdog trip (2023 cycle 1). The ~1 Hz cpu0/cpu1 wakes inside s2idle are the **AOP mailbox** (AIC 713, +439
  on cpu0 over 399 s, with function-call IPIs on cpu1); WiFi (+309) and NVMe (+102) come next (2023 cycle 2). Awake
  idle 3.66 W, frozen ~3.26 W.
- **macOS:** we have **no measured macOS number** for this machine, awake or asleep. In sleep, it powers off the
  GPU, NVMe controller and display coprocessor, puts PCIe links in L2 and lets
  the always-on side keep DRAM in self-refresh. That is a much deeper state than ours, so expect macOS sleep to be far
  below 3.3 W, but the gap is unmeasured.
- **Today in practice:** on the kernels published here, closing the lid does **not** suspend (sleep is masked in the
  root). A newer lab kernel sleeps at about 1.7 W (2026-12-22, 26 minutes on cable power). Shut down before you bag the machine. At ~3.3 W
  a frozen night of 8 hours would cost about 44 % of the battery; awake with the lid shut
  (3.66 W) about 49 %. Today a freeze saves little.

## 2. How we measure power, and how far to trust each method

| Method | What it reads | Works while frozen? | Works on the charger? | Caveats |
|---|---|---|---|---|
| **Battery gauge delta** | `macsmc-battery/energy_now` before and after, divided by the time | **Yes** (the method 5076 used) | No: needs the machine on battery | Coarse: `energy_now` moves in 1 mAh steps, ~11.4 mWh each (`historical records` §2). The 5076 frozen delta (193.8 mWh) is exactly 17 steps and the awake delta (285 mWh) 25 steps, so each figure carries a few percent of quantisation error. Right after leaving 100 % the gauge jumped +0.627 Wh at unplug (58.824 Wh in `c1-pre.txt` → 59.451 Wh in `c2-pre.txt`). A firm number needs a 30-60 min freeze at mid charge (5076 README, NEXT_STEPS). |
| **Battery coulomb counter `BAAC`** | `macsmc-battery/charge_counter`. On w4 the unit is mC; divide by 3.6 for µAh. | **Yes on w4:** 2023 cycle 2 | No: the battery must discharge | Use deltas on the same boot. Subtract awake energy using `CLOCK_BOOTTIME` and `CLOCK_MONOTONIC`. Check the pinned kernel before selecting counter units. `BACC` is the counter's sample count, about one a second: read it next to `BAAC` to see whether the SMC kept integrating through the freeze (it did through macOS sleep, 2026-12-10; untested under Linux s2idle). |
| **SMC energy accumulators, macOS side** | `scripts/t6040-macos-power-sample.sh`: accumulated system load and adapter input with their sample counts (AppleSmartBattery `PowerTelemetryData`, SMC key `zSPp`) | **Through macOS sleep** (inferred: the counts advanced one per second of wall time across 65 min of sleep) | **Yes** | macOS only: Linux does not read `zSPp`. Awake seconds around a short sleep outweigh the sleep; measure over hours. No sudo. |
| **Battery `power_now`** | `macsmc-battery/power_now`, instantaneous | No: Linux is not running to read it | Reads 0 at full charge on AC | One sample, not an average. |
| **SMC power sensors** | `PSTR` (total system), `PDTR` (AC input), `SBAP` (battery), `PHPC`, `PMVR` (3.8 V rail; reads 0 on J614s). On battery `PSTR` = `SBAP` + `PDTR` to within ±3 µW in 30 of 30 samples, so `PSTR` is computed as battery plus DC-in power (`historical records` §1). Read through `macsmc_power.log_power=1` (one dmesg line per second) or through `macsmc_hwmon` (labels "Total System Power", "AC Input Power", "Battery Power", "Heatpipe Power", "3.8 V Rail Power": `dts/t6040-j614s-smc-hwmon.dtsi`) | No: instantaneous, and the AP must be awake to read them | **Yes**: `PSTR` is system power independent of the charger | `log_power` itself wakes the AP every second. Whether `PHPC` is the CPU complex alone is U: the log calls it "CPU", the hwmon label says "Heatpipe Power" (earlier analysis). Boot-to-boot idle varies by ~0.4 W (earlier analysis). |

Two more traps:
- **The DebugUSB cable powers the M4.** With the M1's DebugUSB cable attached, `macsmc-ac` stays online as Mains with
  `input_power_limit` 7.5 W even after the charger is unplugged, the battery reads Full and `power_now` 0
  (`historical records`, `c1-post.txt`). Gauge and `BAAC` measurements need that cable
  pulled too, which also removes the console. Whether `PDTR` meters the cable's power (so that `PSTR` stays valid with
  the cable in) is still unchecked (ticket 2021 part B). All on-battery readings below were taken with the cable out.
- **The methods disagree on awake idle, and that is not resolved.** On w2, on battery, awake:
  - gauge delta: **3.42 W** (285 mWh over 300 s, `idle-baseline.txt`);
  - `power_now` sampled at the start and end of that same 300 s: **3.92 W** and **3.83 W** (`idle-baseline.txt`),
    and 4.40 W just after a resume (`c2-post.txt`);
  - SMC `PSTR`, read separately on w2 on battery: **4.04-4.26 W**, with `SBAP` ≈ `PSTR` and `PDTR` ≈ 0
    (`historical records`); a 30 s mean of **4.019 W** (`PHPC` 1.604 W), matching `power_now` −4.019 W
    (`historical records` §1).

  So the SMC sensors and `power_now` agree with each other at ~3.8-4.3 W, and the gauge delta is the odd one out. It
  was taken just after the gauge left 100 % and is only 25 coarse steps (the caveats above); the readings were also
  minutes apart under different load, so this is not proof the gauge is wrong. A `BAAC` delta over the same interval
  as a `PSTR` average would settle it; ticket 2021 part A (compare `PSTR` with macOS `powermetrics`) checks the sensor
  itself.
  Until then, treat awake idle on w2 as "3.4-4.3 W".

## 3. Whole-system numbers

| State | Object / kernel | Watts | Method | Conditions | Source |
|---|---|---|---|---|---|
| Awake idle, `idle=nop` (CPUs spin) | 7.1 bundle-1, 14 CPUs | 15.19 (CPU 9.84) | SMC `PSTR` median, 5 min | AC, 100 % | `historical records` (table), from `historical records` |
| Awake idle, `maxcpus=1 idle=rwfi` | 7.1 bundle-1 | 7.33 (CPU 4.03) | `PSTR` | AC | same table (5047) |
| Awake idle, `idle=wfe` | 7.1 bundle-1, 14 CPUs | 5.68 (CPU 2.63) | `PSTR` | AC | same table |
| Awake idle, `idle=rwfi` | 7.1 bundle-1b-smp | 4.76 (CPU 1.90) | `PSTR`, n=293 | AC, NVMe root | same file |
| Awake idle, `idle=rwfi` | 7.1 2g-rwfi `7a325c66` | **4.53** (CPU 1.69) | `PSTR`, n=293 | AC | same file; `docs/DEVLOG.md` chronology 2026-11-03 |
| s2idle (frozen) | 7.1 2g-rwfi (ticket 5045) | **4.78-5.21** (CPU 1.62-1.75) | `PSTR` while frozen, 64 samples | AC at 78 %, charging ~42 W, `log_power` on | earlier analysis §1; `historical records` §3 |
| Awake idle | **w1** `790aa23f` (7.3) | **4.07** (CPU 1.71) | `PSTR` median, n=293 | AC (In = Sys, Batt 0), 100 % | `historical records`, `window.log`, `w73w1-power.dmesg` |
| Awake idle, **superseded** | w2 `99af69b5` (7.3) | 3.42 (coarse gauge; w4 `BAAC`/`PSTR` say 3.66, 2023) | gauge delta, 300 s | battery, just off 100 % | `historical records` |
| Awake idle | w2 | 4.04-4.26; 30 s mean 4.019 (`PHPC` 1.604) | SMC `PSTR` | battery, cable out | `historical records`; `historical records` |
| s2idle (frozen), **superseded** | w2 | ~2.14 (gauge artefact, see 2023) | gauge delta, 311 s frozen | battery, just off 100 %, `log_power` off | `historical records`, `c2-pre.txt`, `c2-post.txt` |
| Awake idle | **w4** `e98fcaed` (w2 + `&cpuidle`) | **3.66** | `BAAC` delta and `PSTR` agree | battery, cable out | `historical records`, `idle-pstr.txt`, `idle-*-snap.txt` |
| **s2idle (frozen)** | **w4** | **~3.26** (`energy_now` says 2.92 over the whole interval) | `BAAC` −104 273 mC × 12.767 V = 1331 J over 407.7 s, minus ~8.8 s awake at 3.66 W | battery, cable out, 399 s frozen | `historical records`, `c2-*.txt` |

The superseded w2 frozen figure, step by step (cycle 2 of 5076), kept for the record. The gauge moves in 1 mAh steps,
so a 5 min freeze spans only a few steps; 2023's `BAAC` figure replaces it:
- energy 59.451 Wh (`c2-pre.txt`) → 59.2572 Wh (`c2-post.txt`) = **193.8 mWh**;
- wall time 319 s (Unix stamps 1794176687 → 1794177006); frozen 310.95 s (dmesg `suspend entry` 812.67 → `Restarting
  tasks` 1123.62);
- the ~8 s spent awake around the freeze at ~4 W is ~8.9 mWh; (193.8 − 8.9) mWh × 3.6 J/mWh ÷ 310.95 s ≈ **2.14 W**.
  Without that correction the whole interval averages 193.8 × 3.6 ÷ 319 ≈ 2.19 W.

### Chart: whole-system watts by state

Bars mix methods: the 7.1 bars and "w1 idle" are SMC `PSTR` on AC; "w2 idle" is a battery-gauge delta; the two w4 bars
are `BAAC` coulomb-counter deltas on battery, cable out (2023). The superseded w2 frozen gauge figure (2.14 W) is left
out. "7.1 frozen" is the middle of the 4.78-5.21 W range (the 5060 ticket rounds it to ~5.0 W).

```mermaid
xychart-beta
    title "Whole-system power by state (W)"
    x-axis ["7.1 nop", "7.1 wfe", "7.1 rwfi", "7.1 frozen", "w1 idle", "w2 idle", "w4 idle", "w4 frozen"]
    y-axis "Watts" 0 --> 16
    bar [15.19, 5.68, 4.53, 5.0, 4.07, 3.42, 3.66, 3.26]
```

### Chart: where w1's awake 4.07 W goes (as far as the SMC splits it)

Medians of 293 one-second `log_power` samples (computed from `historical records`):
`PSTR` 4.07 W, `PHPC` ("CPU") 1.71 W, `PPMC` (MPMU) 0.46 W, `PPSC` (SPMU) 0.78 W. The PMU readings are not shown as
slices because we do not know whether they overlap `PHPC` or each other (U). The "rest" slice is everything outside
`PHPC`: panel and backlight, DRAM, NAND, PCIe endpoints, the coprocessors and conversion losses (I, the same split as
the earlier power budget).

```mermaid
pie showData
    title "w1 awake idle, PSTR 4.07 W"
    "PHPC (CPU / heatpipe)" : 1.71
    "Everything else" : 2.36
```

### Thermals and fans (5064)

- A 14-way CPU spin on w1 took the die from 52.2 to **88.8 °C in 60 s with both fans at 0 rpm** in every sample (the fans
  report a range of 2317-7826 rpm). Whether the SMC really kept them off or the rpm read is wrong is U
  (`historical records`).
- In the 2015 window the same spin reached **100.17 °C** after ~110 s, which tripped the window's 100 °C stop. 15 s
  later the die was at 61 °C with fans 0/0 rpm. The P clusters stayed at 4.512 GHz requested: the only live cap is the PMP fast-die limit, which acts above a
  110 °C hot spot (effort 0 in every sample), and there are no Linux thermal zones (5064)
  (`historical records`, `window.log`).
- After the load, a 10 min idle soak cooled the die from 56.0 to 48.0 °C (`w73w1-soak-die.txt`).

## 4. Component power states

What each block does awake and idle on w1/w2, while frozen on w2, and what macOS does. "Domain" means a Linux genpd
power domain; the domain states are from `pm_genpd_summary` before and after each freeze in 5076 (`a0-readonly.txt`,
`c1-post.txt`, `c2-func.txt`, `c2-post.txt`), identical in all four. Note that those dumps list only ten domains. All
other domains that iBoot or m1n1 left on also stay on, because the bootargs carry `pd_ignore_unused
clk_ignore_unused` ("PM: genpd: Not disabling unused power domains" in `c1-post.txt`).

| Block | Awake idle (w1/w2) | Frozen (s2idle, w2) | macOS | Sources |
|---|---|---|---|---|
| **CPUs** (14: 4 E + 2 × 5 P) | All 14 online. No `idle=` argument; Aurora's register-saving WFI (`wfi-save=1` marker). **No cpuidle driver**: the DTB has `cpuidle { compatible = "apple,t6041-cpuidle"; status = "disabled"; }`, so idle is the kernel's plain default WFI. `PHPC` ~1.7 W. **w4** adds `&cpuidle` (driver `apple_idle`, governor menu; both states are WFI). **6008 stage A on w4 (C):** idle cores and clusters power-gate in hardware under the 7.3 WFI: per-core actual=0 in ~99 % of idle samples, `ECPM` 0 in 96 % and `PCPM1` 0 in 98 %; `PCPM0` and `PCPU0_0` (the boot core) always 0xF; a 14-way load reads 0xF everywhere. On the 7.1 line the same hardware showed that WFI on the m1n1-started secondaries is a retention state (registers lost), while cpu0's WFI keeps state. | The same WFI. Because there is no cpuidle driver, s2idle never runs `tick_freeze`, `sched_clock_suspend` or `timekeeping_suspend`: frozen CPUs keep taking tick wakeups and CLOCK_MONOTONIC keeps running (the cause of the userdbd watchdog trip in 5076). A likely part of w2's frozen power. **w4 (2023 cycle 1, C):** every CPU enters state1 for s2idle; MONOTONIC +22.5 s vs BOOTTIME +928.7 s over a ~906 s freeze, so timekeeping is suspended and the watchdog no longer trips. But cpu0 and cpu1 re-entered s2idle ~929 times (~1 Hz), cpu2 3 times, the other 11 once: something wakes cpu0/cpu1 at ~1 Hz without being a wakeup source (candidates: the GPU mailbox, AIC 1504, or the AOP mailbox, AIC 713; `historical records`). | Idle: only WFE or retention WFI; no idle path powers a core off. Cluster power-gating in idle is done by hardware (ACC); under Linux we get it too, except the boot core's cluster `PCPM0` (6008 stage A on w4). Sleep: every core goes through deep power-down. | `historical records`; `a0-readonly.txt` (cmdline); earlier analysis; ticket 2022; `docs/DEVLOG.md` (CPU, Corrections); `historical records`; earlier analysis; ticket 6008; `historical records`; `historical records` (2023) |
| **cpufreq / CLPC** | P cores up to 4.512 GHz; PMP fast-die cap is active but did not engage up to 100.17 °C | CLPC's control loop is halted in suspend and restarted on resume | U for idle; in sleep the cores are powered down | `historical records` §1; `window.log`; DEVLOG corrections |
| **GPU** (`gfx`, `afr`) | Driver up (Aurora drm, 26.5.2 firmware); firmware running. `gfx` is `apple,always-on` in the daily DT, `afr` is its parent. The GPU device's runtime PM is "unsupported" | **On** (deliberately). The GPU driver has no system-sleep callbacks, so the firmware keeps running through the freeze | Sleep: RTKit SLEEP to the GPU coprocessor, its CPU stopped, domains off | `w73w1` README; `historical records`; `historical records` (earlier reconcile); 5060 plan §1; earlier analysis |
| **PMP GPU request** (`pmp-gfx`) | On (the GPU claims it) | **On, by design.** Without the 2019 fix, genpd would power `pmp-gfx` off at `suspend_noirq` and withdraw the PMP's GPU request under a running GPU. 2019 makes pmp-report honour `apple,sleep-retained` (power-off returns -EBUSY during system sleep); boot line "pmp-report: pmp-gfx kept on for system sleep" | n/a (macOS gates the whole GPU instead) | ticket 2019; `a0-readonly.txt`; NEXT_STEPS 3a-SAFETY |
| **PMP** (`pmp`) | Always-on, firmware running ("PMP running (status 0x1), requests 0x3c00") | On, keeps running; no PMP write on the sleep path | Sleep: PMP v2 gets a power-state change at sleep and back on wake; its exact effect is U. The survey lists PMP among the coprocessors that keep running | `a0-readonly.txt`; 5060 plan §1; system-sleep survey and its correction |
| **PMP CPU-cluster entries** (`pmp-eacc0`, `pmp-pacc0`, `pmp-pacc1`) | **Off** (`off-0`), never claimed. In the ADT's PMP device list these are the E cluster and the two P clusters (EACC0, PACC0, PACC1) | Off | U | genpd dumps; earlier analysis |
| **NVMe / ANS** (`ans`) | Always-on domain; ANS firmware running; write-back on | **On.** nvme-apple clears CC.EN but keeps the ANS RTKit session and CPU running; queues are rebuilt on resume. NVMe sha check passed after every freeze | Idle: no NVMe power states beyond on (no APST). Sleep: I/O queues deleted, CC.SHN = 11b, RTKit SLEEP, domain off | 5060 plan §1; 5076 README; earlier analysis §3; system-sleep survey §3 |
| **ANS link domains** (`apcie_sys_st0`, `apcie_sys_st1`) | Always-on in the daily DT, grouped with the ANS domains | **On** | Off with ANS in sleep (I) | 5060 plan §1 (`t604x-pmgr.dtsi`); genpd dumps |
| **WiFi** (BCM4388, brcmfmac, PCIe) | Associated (wpa_supplicant). PCIe ASPM L1 only, no L1 substates | brcmfmac's own suspend; pcie-apple leaves the radio port as it is; the link stays up. Ping 0 % loss after every wake | Idle: L1 substates (L1.1/L1.2 in the ADT). Sleep: port suspended, link to L2 | `c1-post.txt` ("ASPM: default states L1"); 5060 plan §1; power budget §2-3; system-sleep survey §2 |
| **Bluetooth** (same chip) | `hci0` up | Soft-blocked by rfkill for freeze cycle 1, unblocked afterwards | U | `c1-prep.txt`; 5076 README |
| **SD reader** (PCIe, behind `pci@1,0`) | Link up, sdhci-pci bound (on 7.1; I that w1/w2 match) | Up (I) | Port off: link status 65535, ASPM 0 | power budget §2 (ioreg) |
| **Display: DCP + panel** | DCP not driven: Linux uses simplefb on iBoot's framebuffer; the panel stays lit at iBoot's brightness | **Probably still lit** (I): nothing blanks it. Likely the largest single item, unmeasured | Display sleep: DCP set to display-off, DCP CPU stays up. System sleep: also eDP link shutdown and DCP driver power off | earlier analysis; power budget §2; NEXT_STEPS capability table |
| **Keyboard / trackpad** (MTP, dockchannel-hid) | Running; AFE reset via the `gp1c` exception | Running. Only key or button reports wake the system (filtered); keyboard wake is configurable | MTP keeps running; gets an "AP asleep" message only | 5060 plan §1; 5076 README (k1-k3); system-sleep survey §2 |
| **Audio** (AOP, jack + HPAI cards) | AOP firmware running | Running; no driver pm ops. Both ALSA cards present after every wake | AOP keeps running; AP-state message only; wake source | 5060 plan §1; `c1-func.txt`; system-sleep survey §2 |
| **SMC** | Running; battery, power, temperature and RTC reads; lid and power button | Running. Wake source for power button and lid open (macsmc-input). Linux writes no SMC sleep keys in these tests | Running; writes its own sleep/wake keys (MBSE, WKTP) before real SoC sleep | 5076 README; system-sleep survey §4; AGENTS.md rules 2 and 4 |
| **Watchdog** | Running | Stopped in suspend, restarted on resume | n/a | 5060 plan §1 |
| **USB / Type-C** | Off in w1/w2 | Off | ATC PHY power-down in sleep | NEXT_STEPS; power budget §3 |
| **DRAM** | Normal operation | Normal operation (I): s2idle never enters SoC sleep | Self-refresh, handled by iBoot's reconfig engine and the always-on side (I) | system-sleep survey §1 |

## 5. The s2idle path on w2

How a freeze runs today (attended, under a ticket only; see §8) and which domains stay on. Wake latency in 5076 cycle
1 was 57 ms from the power-button press to "PM: suspend exit".

```mermaid
flowchart TD
    A["Awake idle, about 3.4-4.3 W"] -->|"echo freeze, attended, ticket only"| B["Freeze user space and freezable tasks"]
    B --> C["Device suspend: nvme-apple clears CC.EN but keeps ANS running, brcmfmac suspends, dockchannel-hid filters wakes, watchdog stopped, CLPC loop halted"]
    C --> D["noirq phase: genpd tries to power domains off"]
    D --> E["Stay ON: pmp-gfx (sleep-retained, 2019), gfx, afr, pmp, ans, apcie_sys_st0, apcie_sys_st1, plus every domain kept by pd_ignore_unused"]
    D --> F["Already OFF: pmp-eacc0, pmp-pacc0, pmp-pacc1"]
    E --> G["Frozen, about 3.3 W on w4: CPUs in WFI with ticks still running (no cpuidle on w2, 2022; w4 adds cpuidle and suspends timekeeping, but cpu0/cpu1 still wake at ~1 Hz). SMC, MTP, AOP, PMP and GPU firmware running. Panel probably lit"]
    G -->|"power button tap or lid open (macsmc-input), key press (dockchannel-hid)"| H["Resume: devices resume, NVMe queues rebuilt, tasks thawed"]
    H --> A
```

## 6. macOS: what it does, and what we know about its power

**No macOS power number has been measured on this machine**, awake or asleep. Ticket 5060 lists macOS sleep power as U,
and ticket 2021 part A (compare `PSTR` with
`powermetrics` under macOS) has not run yet. A method for the sleep figure that needs no sudo exists since 2026-12-10
(§2, SMC energy accumulators); the measurement itself has not been taken.

What we do know is the mechanism (C/I):
- **Awake idle:** cores idle in WFE or retention WFI only; cluster gating is left to hardware; long idle is handled by
  CLPC taking cores offline through the scheduler. PCIe links use L1 substates. The SD reader's port is off. NVMe has no
  idle power states.
- **Sleep is S2R / "DeepIdle"** (`IOPMSystemSleepType` 7, no hibernate). The GPU and ANS coprocessors are put into RTKit
  SLEEP with their domains off (NVMe after deleting its queues and a CC.SHN suspend); the DCP shuts the display, the eDP
  link and its own driver power down; SEP sleeps; PCIe ports go to L2 or off; PMGR quiesces clusters and clocks; every
  core is powered down; DRAM goes to self-refresh under the always-on side; the SMC writes its sleep keys. SMC, MTP,
  AOP (and the PMP, see §4) stay running as wake sources.

```mermaid
flowchart LR
    subgraph MAC["macOS sleep (S2R)"]
        M1["CPUs: deep power-down"]
        M2["GPU, ANS: RTKit SLEEP, domains off"]
        M3["DCP: display, eDP link and driver off"]
        M4["PCIe: L2 or off"]
        M5["DRAM: self-refresh"]
        M6["SMC, MTP, AOP: running, wake sources"]
    end
    subgraph LNX["Linux s2idle on w2"]
        L1["CPUs: WFI, ticks running"]
        L2["GPU, ANS, PMP: running, domains on"]
        L3["DCP not driven, panel probably lit"]
        L4["PCIe: WiFi link up in L1, SD port up"]
        L5["DRAM: normal operation"]
        L6["SMC, MTP, AOP: running, wake sources"]
    end
```

**Public ballpark (an estimate, not a measurement, and not from any repo file):** Apple's published specification for
the 14-inch MacBook Pro with M4 Pro lists, as we recall it, a 72.4 Wh battery, up to 22 hours of video playback and up
to 14 hours of wireless web browsing. Verify these against Apple's page before quoting them. Converted:
72.4 Wh ÷ 22 h ≈ 3.3 W and 72.4 Wh ÷ 14 h ≈ 5.2 W, average whole-system power **while awake with the screen on** under
Apple's test conditions. So macOS doing light work with the display on sits in the same few-watt range as our awake
idle. We have found no published Apple figure for sleep power, so there is nothing to convert. Note also that our gauge reads only
58.4-59.5 Wh at "100 %" (`a0-readonly.txt`, `c2-pre.txt`, `final.txt`); `energy_full` was never captured, so the gap
to the 72.4 Wh spec (wear, or how the gauge reports) is unexplained.

## 7. Why Linux draws more, and what closes the gap

The stack-up, with sizes where anyone has estimated them (I unless marked; most come from the earlier power budget for the
7.1 freeze, which had the same unmanaged panel and domains):

These are proposals from the 5060 plan, not permission to run them. Current dependencies, safety rules and exact
review gates are in NEXT_STEPS.md and the tickets.

| What stays powered in s2idle on w2 | Why | Estimated cost | What would change it |
|---|---|---|---|
| Panel and backlight, lit at iBoot's brightness | No DCP driver on w1/w2 (simplefb) | Likely the largest single item; U | **w3** = DCP on the daily (5052, brightness 5043). The earlier delta review found a w3 freeze is a DPMS off with the DCP CPU still up, i.e. macOS display sleep, not system sleep; gate it on 5052 item 3 (20 DPMS cycles) |
| CPUs waking for ticks; timekeeping running | `cpuidle` node disabled, so no `tick_freeze` | U; "a likely contributor" (earlier) | Enable `&cpuidle` (WFI-only states on T604x, but it reaches `tick_freeze` and `timekeeping_suspend`); also fixes the monotonic/watchdog issue (**2022**; 5060 plan §4 step C1). **Done on w4 (2023 cycle 1, 2026-11-09):** timekeeping suspended, no watchdog trip. What remains is the ~1 Hz cpu0/cpu1 wake (next row). w4 frozen ~3.26 W vs awake 3.66 W |
| GPU firmware, `gfx`/`afr`/`pmp-gfx` | Held on: the GPU driver cannot suspend, and cutting the PMP GPU request under a live GPU is unsafe | U; "about 0" on 7.1 with no GPU driver (earlier) | **2019** is the safe hold. A GPU sleep handshake needs a separate design and review |
| ANS (NVMe) running, `ans`, `apcie_sys_st0/1` | The tested path retains the ANS session and domains | 0.05-0.15 W (earlier) | ANS sleep or domain power-off needs separate storage safety and hardware-floor review; 5079 remains blocked on its ANS/APCIE recovery path |
| Every domain iBoot/m1n1 left on | `pd_ignore_unused clk_ignore_unused` | 0.1-0.5 W (earlier) | Drop both flags after giving simplefb its domains and protecting firmware-running domains (5060 plan §4 step C5; medium risk) |
| SD reader PCIe port | Enabled in the DT | 0.05-0.2 W (earlier) | 5060 proposes disabling `pci@1,0`; SD runtime PM first needs the 2028 card-event trace |
| WiFi PCIe link in L1 only | No L1 substates on Linux | 0.05-0.3 W (earlier, WiFi/BT together) | L1.1/L1.2 (`pcie_aspm.policy=powersupersave`), CLKREQ# U (5060 step C6) |
| Mailbox traffic waking the AP | No `apple,hold-rx-in-sleep` on any T604x node | U (on J713 it was 1472 wakeups in 938 s). **On w4: ~929 cpu0/cpu1 wakeups in ~906 s (2023 cycle 1); the line is the AOP mailbox, AIC 713 (2023 cycle 2)** | Hold AOP and GPU mailbox RX in sleep (5060 step C2). Offline analysis: `historical records` (AP side loses no message; firmware behaviour on a full FIFO or ring is U) |
| No SoC-level sleep: DRAM not in self-refresh, no PMGR system-sleep state, cores never powered down | s2idle is a software freeze; true S2R needs SEP and DCP down, MBSE/WKTP SMC keys and a PMGR warm entry | Large (I); unmeasured | Not on the roadmap. Any proposed path needs target identification and hardware-floor review |

Other tickets on the way to a sleep CJ can use daily:
- **2021** (SMC power sensors): `BAAC` was measured on w4 during 2023. Still open: part B, whether `PDTR` meters
  the DebugUSB cable, and part A, `PSTR` against macOS `powermetrics`. A DC-in energy accumulator is not known.
- **2022**: the monotonic/watchdog fix, required before sleep is unmasked. The cpuidle change fixed it on w4 (2023 cycle 1).
- **2016 item 4**: s2idle aborts while `sn201202x` (the USB-PD chip on hpm2) is bound, because SLEEP is refused. A lab
  kernel that allows it slept with the port empty and with a USB stick in it (2026-12-22); it is not published here yet.
- **5060**: the suspend plan lists candidate experiments. Use `BAAC` for frozen power and check the counter units
  for the selected kernel. A longer mid-charge freeze needs its own ticket gates and review.
- **6008**: stage A answered it on w4: idle cores and clusters are hardware-gated under our WFI, except `PCPM0`.
- **5064**: thermal policy (passive cpufreq cooling on the SMC sensors; the fans read 0 rpm up to 88.8 °C).

## 8. Practical: what this means today

- **Lid close does not suspend** on the kernels published here. The Arch root makes logind ignore the lid and sleep keys and masks
  the sleep targets
  (see 3a-SAFETY). A closed, bagged M4 stays awake: shut it down first.
- **Manual s2idle (`echo freeze`) requires an approved attended ticket and its exact-object review.** The current
  w2/w4 exceptions and the prohibition for w1 are in NEXT_STEPS.md 3a-SAFETY. Wake it with a short
  power-button tap, lid open, or a key. A charger plug does not wake it.
- **Expected drain, using the w4 `BAAC` frozen figure** (3.26 W, 2023 cycle 2) against the ~59.45 Wh the gauge
  reported at 100 % (5076 `c2-pre.txt`):
  - 8 h frozen: 3.26 × 8 = 26.1 Wh ≈ **44 %** of 59.45 Wh;
  - 10 h frozen: 3.26 × 10 = 32.6 Wh ≈ **55 %**;
  - from full to empty frozen: 59.45 ÷ 3.26 ≈ **18 h**.
  - The earlier 2.14 W (w2, gauge) figures (29 %, 36 %, 28 h) are superseded.
- **For comparison, awake with the lid shut** (what happens today if you just close it), at the measured awake idle of
  3.42-4.07 W: 8 h costs 27.4-32.6 Wh ≈ **46-55 %**. Whether a closed lid changes awake power (for example by turning
  the panel off) is U.
- These are planning numbers from one 5-minute freeze taken just off 100 %; the gauge caveats in §2 apply.

## 9. Numbers we do not have yet

- Any macOS power figure on this machine (idle, display sleep, system sleep). Ticket 2021 part A; 5060. The sleep
  figure has a method (§2) and waits for one overnight run.
- A long (≥1 h), mid-charge frozen measurement by `BAAC` delta (2023 cycle 2 was 399 s).
- The panel's share, and whether it was lit during the 5076 freezes (inferred lit, not recorded).
- What `PHPC` covers, and whether the PMU readings overlap it.
- Frozen power with the AOP mailbox held in sleep (`apple,hold-rx-in-sleep` on `&aop_mbox`), and with WiFi traffic
  reduced during the freeze.
- The battery's full and design capacity as the gauge sees them (`energy_full`, `energy_full_design` not captured).
- Whether `PDTR` meters the DebugUSB cable (2021 part B).

