<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="branding/wallace-v0.3/lockups/wallace-lockup-dark.png">
    <img src="branding/wallace-v0.3/lockups/wallace-lockup-light.png" alt="Project Wallace: a Wallace's standardwing beside the Wallace wordmark" width="620">
  </picture>
</p>

# Project Wallace

Project Wallace brings Linux to the 14-inch M4 Pro MacBook Pro: Apple
Mac16,8 / J614s, built around the T6040 "Brava Chop" SoC. This repository is a
public snapshot of the project's build tooling, kernel and m1n1 patches, device
trees, and operating notes.

This is experimental bring-up work, not a ready-to-install distribution. There
is no installer image, and the instructions assume a specific two-Mac lab
setup (an M1 host driving the M4 over DebugUSB).

Nearly all of the work is done by AI coding agents under human direction.
Asahi Linux's [generative-AI policy](https://asahilinux.org/slop/) does not
accept such contributions, so Wallace keeps its own forks and sends nothing
upstream.

## Status

| Component | Status |
|---|---|
| Boot and CPU | Boots on all 14 CPUs; about 3.7 W at idle on battery. |
| Internal SSD | Persistent Arch root on NVMe with write-back and FUA. Power-cut durability is unverified. |
| Keyboard and trackpad | Keyboard (Norwegian layout), touch and haptics work. |
| Wi-Fi and Bluetooth | Wi-Fi works with wpa_supplicant; the Bluetooth controller is up. |
| USB and SD | USB data and SD read/write passed on the 7.1 line; the 7.3 daily leaves USB off. |
| GPU | The driver initializes; no hardware render yet. |
| Display | Boot framebuffer daily; the internal DCP passed a separate 120 Hz panel trial. |
| Audio | The headphone-jack and HPAI sound cards register. Speakers stay gated. |
| Suspend and thermal | s2idle trials passed; sleep stays masked in the daily build. |
| Desktop | Arch root with i3 and stock Mesa; bare-metal acceptance pending. |
| Camera and video | In offline preparation; not enabled. |

## What is here

- `patches/`: kernel and m1n1 patch series. `patches/linux-wallace-7.3/` is
  the current kernel line: Wallace's carries on top of
  [Aurora Silicon's](https://github.com/aurora-silicon/linux) M4 kernel
  `ce759008`, with mainline `v7.3.3` merged in for the daily build.
  [Releases](https://github.com/damsleth/wallace/releases) carry an
  `Image` and the daily DTBs built from this series on Aurora (without the
  `v7.3.3` merge) by the `kernel 7.3 daily` workflow.
- `dts/`: T6040/J614s device-tree sources and their validation checklist.
- `scripts/`: host-side build, boot, image and verification tooling.
- `docs/`: [build recipe](docs/BUILD_RECIPE.md), [runbook](docs/RUNBOOK.md),
  [devlog](docs/DEVLOG.md), [power states](docs/POWER_STATES.md),
  [SPMI safety](docs/SPMI_SAFETY.md) and [roadmap](docs/ROADMAP.md). They are
  written for the agents running the lab, so they are terse and imperative.
- `branding/`: the Wallace mascot identity pack (v0.3, concept stage).

Wallace builds directly on the [Asahi Linux](https://asahilinux.org/)
project's kernel, bootloader and reverse-engineering work, and on Aurora
Silicon's M4 kernel work.

## License

The scripts, documentation, and other original content in this repository are
MIT licensed (see [LICENSE](LICENSE)). Patches under `patches/` and
device-tree sources under `dts/` are derived from and destined for the trees
they modify, and carry those trees' licenses: GPL-2.0 for Linux, MIT for
m1n1.
