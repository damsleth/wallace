<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="branding/wallace-v0.4/lockups/wallace-lockup-dark.png">
    <img src="branding/wallace-v0.4/lockups/wallace-lockup-light.png" alt="Project Wallace: a Wallace's standardwing beside the Wallace wordmark" width="416">
  </picture>
</p>

# Project Wallace

Project Wallace brings Linux to the 14-inch M4 Pro MacBook Pro (Mac16,8 / J614s, T6040 SoC). This repository is a public
snapshot of its build tooling, kernel and m1n1 patches, device trees and operating notes.

This is experimental work, not a ready-to-install distribution. There is no installer, and the instructions assume a second
Mac that starts the M4 over a debug cable.

## Status

As of 2026-12-22, the lab machine starts from its internal SSD to a graphical login and a GPU-accelerated desktop (niri), on the
internal display and an external HDMI monitor. A second Mac still has to start it.

The table describes that machine. Speakers, headphones, USB, HDMI, sleep, camera, video decoding, thermal policy and the native
120 Hz display driver run on newer kernels that are **not published here yet**. The patches in this repository boot the machine,
bring up the GPU and show the screen through the boot framebuffer.

| Component | Status |
|---|---|
| Boot and CPU | 3.4 s from kernel start to a running system; 14 CPUs. About 3.7 W at idle on battery, on an older kernel. |
| Internal SSD | Persistent Arch root on NVMe. Power-cut durability is unverified. |
| Keyboard and trackpad | Keyboard, touch and haptics work. Laptop function keys are open. |
| Wi-Fi and Bluetooth | Wi-Fi works; the Bluetooth controller is up, devices untested. |
| GPU | OpenGL ES and Vulkan 1.4 work; conformance subsets and long runs passed, except a crash in one Vulkan test group. |
| Display | Internal panel at 120 and 60 Hz; HDMI at 3440x1440@60 with replug. USB-C displays untested. |
| Speakers | Music plays clearly at a capped level. Long playback untested. |
| Headphone jack, microphones | Headphones play and switch by themselves. Microphones untested. |
| USB | USB 3 stick on the right-hand port, 296 MB/s read and 112 MB/s write. USB 2 devices, hubs, docks and the left ports untested. |
| SD | Read and write passed on the older 7.1 kernel; not yet repeated on 7.3. |
| Sleep | Lid, power key and HDMI passed with the right USB-C port switched off. With the port on, one test with nothing attached passed. Battery use asleep is unmeasured. |
| Camera | 1080p at 30 fps; off at boot. Browser use untested. |
| Hardware video decode | H.264, HEVC, VP9 and AV1. Browser use untested. |
| Touch ID, Thunderbolt | Not tested. |
| Thermal policy | Built in; not checked on the machine. |

## What is here

- `patches/`: kernel and m1n1 patches. [linux-wallace-7.3](patches/linux-wallace-7.3/README.md) is the current kernel series;
  [Releases](https://github.com/damsleth/wallace/releases) carry a kernel image and device trees built from it.
- `dts/`: device-tree sources and their validation checklist.
- `scripts/`: build, boot, image and test tooling, and package recipes.
- `docs/`: [build recipe](docs/BUILD_RECIPE.md), [runbook](docs/RUNBOOK.md), [devlog](docs/DEVLOG.md),
  [power states](docs/POWER_STATES.md), [SPMI safety](docs/SPMI_SAFETY.md) and [roadmap](docs/ROADMAP.md). They are written for
  the agents running the lab, so they are terse.
- `branding/`: logo and mascot (v0.4 is current).

## License

The scripts, documentation, and other original content in this repository are
MIT licensed (see [LICENSE](LICENSE)). Patches under `patches/` and
device-tree sources under `dts/` are derived from and destined for the trees
they modify, and carry those trees' licenses: GPL-2.0 for Linux, MIT for
m1n1. Third-party package recipes and patches under `scripts/pkg/` keep their
authors and licenses.
