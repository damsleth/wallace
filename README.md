<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="branding/wallace-v0.4/lockups/wallace-lockup-dark.png">
    <img src="branding/wallace-v0.4/lockups/wallace-lockup-light.png" alt="Project Wallace: a Wallace's standardwing beside the Wallace wordmark" width="416">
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

As of 2026-12-21, a GPU-accelerated Wayland desktop (niri) runs on the internal
display at 3024x1890 and 120 Hz. The same day, three things worked for the
first time on Linux 7.3: the internal speakers played protected test sounds, a
USB 3 stick read and wrote at 5 Gbps, and the HDMI port drove an external
monitor as an extended desktop. All three are lab results. USB and HDMI are
switched on by hand at each boot, and the speakers are off by default.

Suspend is prepared but has not run on the newest kernel branch. The camera,
hardware video decode, the fingerprint reader and a thermal policy are not
working or not enabled.

**Not all of the code is here yet.** Speakers, USB host and HDMI run on a
newer development ("edge") kernel branch, and the native internal display
driver (120 Hz, niri) needs a few kernel and m1n1 changes on top of the
published ones. None of these are in this repository yet. The published kernel
patches boot the machine, bring up the GPU and show the screen through the
boot framebuffer. The desktop also needs Aurora's Mesa, whose build recipe is
here.

| Component | Status |
|---|---|
| Boot and CPU | Boots on all 14 CPUs; about 3.7 W at idle on battery. |
| Internal SSD | Persistent Arch root on NVMe with write-back and FUA. Power-cut durability is unverified. |
| Keyboard and trackpad | Keyboard (Norwegian layout on console, X and niri), touch and haptics work; local password login works. |
| Wi-Fi and Bluetooth | Wi-Fi works with wpa_supplicant; the Bluetooth controller is up. Bluetooth devices are untested on this line. |
| SD | SD read/write passed on the 7.1 line; not yet accepted on 7.3. |
| GPU | Renders OpenGL ES and Vulkan 1.4 (Aurora's Mesa 27 development build). Smoke tests, soaks and memory-ladder tests passed. Vulkan CTS subsets ran without failures, except a crash in one cooperative-matrix group. |
| Display | Internal panel at 3024x1890, 120 Hz and 60 Hz, with clean blank/unblank cycles. Needs kernel changes not published here yet; without them the panel runs on the boot framebuffer. |
| Desktop | Arch root with niri on the GPU: login, browser, terminal and a Vulkan cube worked. Xorg + i3 also runs, but its pointer lags because apple-drm has no cursor plane. |
| Speakers | Edge kernel only. Noise bursts played cleanly at six levels under speakerguardd, with the amps capped at -30 dB. Music, long playback and higher levels are untested. Off by default. |
| Headphone jack and microphones | The sound cards register. Playback and recording are untested on the edge kernel. |
| USB host | Edge kernel only, right-hand port only, switched on by hand at each boot. One USB 3 stick: 5 Gbps, read and write, 5 of 5 replugs. USB 2 devices, hubs, docks and the left ports are untested. |
| External display | Edge kernel only, HDMI port only, switched on by hand at each boot. One monitor at 3440x1440 and 60 Hz as an extended niri desktop; replug works. HDMI audio, 4K and USB-C displays are untested. The machine must not suspend with this build. |
| Suspend | Not usable. Early freeze trials on the 7.3 base saved little power; the next tests are prepared but have not run. Sleep stays masked. |
| Camera and video decode | Not working; both stay disabled. |
| Fingerprint reader | Not working; Touch ID stays disabled. |
| Thermal policy | Not enabled in Linux; hardware limits stay in force. |

## What is here

- `patches/`: kernel and m1n1 patch series. `patches/linux-wallace-7.3/` is
  the current kernel line: Wallace's carries on top of
  [Aurora Silicon's](https://github.com/aurora-silicon/linux) M4 kernel
  `ce759008`, with mainline `v7.3.3` merged in for the daily build.
  [Releases](https://github.com/damsleth/wallace/releases) carry an
  `Image` and the daily DTBs built from this series on Aurora (without the
  `v7.3.3` merge) by the `kernel 7.3 daily` workflow. This series has no
  speaker, USB host, HDMI or native internal display support.
- `dts/`: T6040/J614s device-tree sources and their validation checklist.
- `scripts/`: host-side build, boot, image and verification tooling, and the
  [Mesa](scripts/pkg/mesa-aurora-edge/README.md) and
  [audio](scripts/pkg/av/README.md) package recipes. Test scripts that only
  make sense on the project's own machines are left out.
- `docs/`: [build recipe](docs/BUILD_RECIPE.md), [runbook](docs/RUNBOOK.md),
  [devlog](docs/DEVLOG.md), [power states](docs/POWER_STATES.md),
  [SPMI safety](docs/SPMI_SAFETY.md) and [roadmap](docs/ROADMAP.md). They are
  written for the agents running the lab, so they are terse and imperative.
- `branding/`: the Wallace mascot identity packs (v0.4 is current; v0.3 is kept
  for its sources; concept stage).

Wallace builds directly on the [Asahi Linux](https://asahilinux.org/)
project's kernel, bootloader and reverse-engineering work, and on Aurora
Silicon's M4 kernel work.

## License

The scripts, documentation, and other original content in this repository are
MIT licensed (see [LICENSE](LICENSE)). Patches under `patches/` and
device-tree sources under `dts/` are derived from and destined for the trees
they modify, and carry those trees' licenses: GPL-2.0 for Linux, MIT for
m1n1. Third-party package recipes and patches under `scripts/pkg/` keep their
authors and licenses.
