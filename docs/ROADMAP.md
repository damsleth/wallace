# T6040 / J614s Linux roadmap

This roadmap defines the stages and completion criteria (updated 2026-12-22).

## A. Proxy and recovery

Keep the DebugUSB proxy and lease discipline as the recovery path. The proxy remains enrolled.

## B. Boot chain

A self-contained raw m1n1 object has booted without a tether. Enrollment is a 1TR step, not a prerequisite
for each trial. The removable stage-2 design is deferred; the NVMe root replaced the SD-root track.

## C. Kernel and board description

Wallace 7.3 derives from Aurora plus local carries, including an edge track on newer Aurora display, GPU and
audio code. The edge track runs everything in section G; its kernel, m1n1 and device-tree changes are
not published here yet, and neither are the last changes for the native internal display. The 7.1 line is frozen. kexec and crash-kernel support on 7.3 remain open. Keep the local
J614s DT and split NVMe contract.

The separate 7.3.3/tip trial remains blocked on an ANS and APCIE power-domain review, and a stable-only 7.3.7
candidate remains unbooted on hold.

## D. Local usable machine

Keyboard, trackpad, haptics, Norwegian layout and the internal DCP display (3024x1890 at 120 Hz and 60 Hz) work.
USB 3 host works on the right-hand port with one stick (5 Gbps, read/write, replug) and comes up at every boot, on a
kernel not published here yet. Remaining work: USB 2 devices, hubs, docks and the left ports, panel brightness, and 7.3 SD
acceptance (SD read/write passed on 7.1).

## E. WiFi and Bluetooth

WiFi works through NetworkManager and the Bluetooth controller is up. Bluetooth devices are untested.

## F. GPU

G16S renders OpenGL ES and Vulkan with Aurora's Mesa, including Vulkan 1.4 on a Mesa 27 development build
(`vulkan-aurora`). Vulkan CTS subsets ran without failures except a crash in one cooperative-matrix
group on Mesa 27, GPU memory-ladder tests passed, `niri` (Wayland) runs GPU-accelerated on
the internal display, and a spinning Vulkan cube was shown on screen. The Mesa packages live in the Arch root with
`IgnorePkg` keeping stock Mesa out (stock Mesa cannot drive the `aurora` DRM name). Heavier qualification,
sustained load under a live session, and concurrent-render testing remain.

## G. Power and peripherals

Working on lab kernels that are not published here yet:
- **HDMI:** one 3440x1440 monitor at 60 Hz as an extended niri desktop, by itself, replug included. Open: the picture drops for
  about 1 s at each plug-in; HDMI audio, 4K, other monitors, idle screen-off and USB-C displays.
- **Audio:** music on the internal speakers, amps capped at -30 dB, and headphones with automatic switching. Open: long
  playback and microphones.
- **Camera:** 1080p at 30 fps, off at boot. **Hardware video decoding:** H.264, HEVC, VP9 and AV1 at 1080p. Browser use of both is
  open.
- **Sleep (s2idle):** 30 s tests passed with HDMI, with an unmounted USB stick and with the camera on. Lid and power key work.
  About 1.7 W asleep over 26 minutes, on cable power. Open: a mounted stick and a night on battery.

Built in but not checked on the machine: thermal policy. Not tested: Touch ID, Thunderbolt, chargers, docks and powered hubs, the left USB-C ports, two external displays.

## H. Persistent distro

Arch Linux ARM is the chosen base; Alpine remains a variant. The root is an ext4 image on the exFAT `linux`
partition, with a shared home image. NVMe writes stay within that verified partition; APFS remains untouched.
Power-cut durability remains unverified. Userland is authored in QEMU on macOS (or on the running Linux root) and
persisted in the root build script.

## I. Arch + niri desktop

Wayland (`niri`) now runs GPU-accelerated on the internal display at 3024x1890 and 120 Hz with a smooth pointer, and
displayed a spinning Vulkan cube on screen (2026-12-21). The machine boots to a graphical login. Xorg + i3 also ran with GPU
acceleration via glamor, but
Xorg has only a software pointer on `apple-drm` (no cursor plane), making `niri` the target desktop. Remaining
desktop work covers longer daily-use testing, Bluetooth devices, brightness and power use asleep.

## Completion criteria

The daily-driver milestone requires a reliable enrolled boot to the persistent NVMe root, a working panel, keyboard,
trackpad, network, power telemetry, stable 14-CPU execution with low idle power, and clean shutdown.

The desktop milestone adds GPU-accelerated niri at 120 Hz, brightness, audio, Bluetooth audio, useful suspend and
laptop keys. More USB devices and displays, longer speaker playback, browser use of the camera and video decoder, and the
fingerprint reader
follow as each track is verified, with unverified items kept explicit.
