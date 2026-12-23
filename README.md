<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="branding/wallace-v0.4/lockups/wallace-lockup-dark.png">
    <img src="branding/wallace-v0.4/lockups/wallace-lockup-light.png" alt="Project Wallace: a Wallace's standardwing beside the Wallace wordmark" width="416">
  </picture>
</p>

# Project Wallace

Linux on the 14-inch MacBook Pro with M4 Pro (Mac16,8, board J614s), beside macOS. Experimental. No other Mac works, not even with another M4.

<!-- A photo of the Mac running Wallace goes here. -->

[Install](docs/install.md) · [Use](docs/using.md) · [Update](docs/updating.md) · [Known issues](docs/known-issues.md) ·
[Safety](docs/safety.md) · [Build](docs/building.md) · [Get help](#get-help)

## Can I install it?

**Not yet.** There is nothing to download. Our installer put Wallace on its first Mac, ours, on 2026-12-23. It starts there by itself.
The installer will be in the [releases](https://github.com/damsleth/wallace/releases); [this is how it goes](docs/install.md).

## What Wallace is

Arch Linux ARM packages with the niri desktop, on the work of the [Asahi Linux](https://asahilinux.org),
[Aurora](https://github.com/aurora-silicon) and [Arch Linux ARM](https://archlinuxarm.org) projects. It belongs to none of them.

## What works

As of 2026-12-23. Everything is on. "Works" means on our Mac, where Wallace is installed, or on [another one like it](https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/j614s.md)
with Aurora's kernel.

| Component | |
|---|---|
| Processor | Works, all 14 cores |
| Internal SSD | Works. Sudden power loss is not tried yet |
| Graphics (OpenGL ES, Vulkan) | Works. Two programs in one group of Vulkan tests crash |
| Built-in display | Works, 120 and 60 Hz |
| Keyboard, its light, and trackpad | Work |
| Touch ID | Works on another Mac like ours, with Aurora's kernel. Not tried on ours yet: `wallace setup fingerprint` |
| Wi-Fi, Bluetooth | Work. A mouse and a keyboard that were paired in macOS connect by themselves |
| Speakers | Work, at normal volume, after a check at the first start |
| Headphones, microphones | Headphones with a cable and the built-in microphones work. Bluetooth headphones and a headset's microphone are not tried yet |
| Camera | Works |
| Video decoding | Works: H.264, HEVC, VP9 and AV1. Videos play in Firefox |
| Sleep | Works when you close the lid; Wi-Fi comes back. The power key, and sleep with an HDMI monitor, a USB stick or the camera on, worked on an older kernel. A whole night is not tried yet |
| Battery | Works, with a charge limit |
| HDMI monitor | Worked on an older kernel, 3440x1440 at 60 Hz. On, not tried since. Sound is not tried yet |
| USB-C monitor | Works, 4K at 60 Hz |
| USB-C, all three ports | USB sticks work in all three, monitors and charging in the two on the left. On, not tried yet: docks, hubs, Thunderbolt |
| SD card | Worked on an older kernel. On, not tried since |

The rest: [known issues](docs/known-issues.md). The older kernel in the releases has the processor, SSD, graphics, keyboard, trackpad, Wi-Fi,
Bluetooth, headphones and SD card, and shows a plain picture on the built-in display.

## Safety

A wrong driver or setting can damage the Mac. Read [docs/safety.md](docs/safety.md) before you run any of this on one.

## What is here

- `patches/`: our changes to Aurora's kernel, for [the image](patches/linux-wallace-beta3.3/README.md) and
  [the releases](patches/linux-wallace-7.3/README.md). `dts/aurora/`: device trees
- `scripts/`: kernel build and tests; the [system image](scripts/image/README.md) in `image/`, the packages in `pkg/`
- `docs/`: the guides above, and [Darwin beside Linux](docs/xnu.md), not released
- `branding/`: logo and mascot
- [Releases](https://github.com/damsleth/wallace/releases): a kernel and device trees for developers, built automatically. They do not start by
  themselves, and nobody has run these exact files on the Mac

## Get help

[Known issues](docs/known-issues.md), then the [issues on GitHub](https://github.com/damsleth/wallace/issues).
[CONTRIBUTING.md](CONTRIBUTING.md) says how Wallace is made, how to take part, and what to leave out of a report.

## Licence

Our own scripts, texts and artwork: MIT, see [LICENSE](LICENSE). Kernel patches: GPL-2.0. Device trees: GPL-2.0 or later, or
MIT, as each file says. Package recipes from others keep their authors' licences: [THIRD-PARTY.md](THIRD-PARTY.md).
