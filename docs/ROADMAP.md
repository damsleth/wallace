# T6040 / J614s Linux roadmap

This roadmap defines the stages and completion criteria. NEXT_STEPS.md holds live status,
order and safety rules; tickets hold the work and its exact gates.

## A. Proxy and recovery

Keep the DebugUSB proxy and lease discipline as the recovery path. The proxy remains enrolled.

## B. Boot chain

A self-contained raw m1n1 object has booted without a tether. Enrollment is CJ's 1TR step, not a prerequisite
for each trial. The removable stage-2 design
and tickets 3010-3020 are deferred; the NVMe root replaced the SD-root track.

## C. Kernel and board description

Wallace 7.3 derives from Aurora plus local carries. The 7.1 line is frozen. Ticket 2017 covers kexec on 7.3;
5070 covers the crash kernel. 3022's Asahi carry map
is complete; keep the local J614s DT and split NVMe contract.

The 5079 trial remains blocked on the ANS and APCIE power-domain review. 3021
built and preflighted a separate stable-only 7.3.7 candidate. Its 16 KiB QEMU runtime testing is on hold. Any rig trial needs a separate ticket.

## D. Local usable machine

Keyboard, trackpad, haptics and framebuffer work on w1. Remaining work includes panel brightness (5043),
right-port USB (2016 and 305), and the 7.3 SD check (2001). USB work stays on hpm2; `nub_spmi_a0` stays off.

## E. WiFi and Bluetooth

WiFi and Bluetooth are functional. NetworkManager/iwd and bluez have separate desktop trials (5073 and 5074).

## F. GPU

The GPU and PMP initialized on w1; G16 Mesa packages are built. First render (5050) follows 5072 and independent
artifact review. Ticket 3024 plans a concurrent-render test after 5050 and 5053 pass; it does not change 5050.

## G. Power and peripherals

The w4 suspend tests saved little power; the root keeps sleep masked. Suspend (5060), thermal policy (5064),
audio, camera and video remain separate work. The thermal stops and other hardware rules are in
NEXT_STEPS.md and AGENTS.md.

External displays need a firmware-paired J614s route and write review (5068). Static reads of macOS (2026-12-10,
hypotheses until the rig confirms them) say the display pipe is assigned at connect time (one external display takes
`dcpext0`, a second takes `dcpext1`) and that the DCP firmware programs the HDMI converter over DPCD, so no host
driver for the converter is expected. Rule 2e holds both PMP target assumptions until identified; the converter
GPIOs remain identified. Ticket 3023 audits Thunderbolt picture and PCIe-C after 5068.

## H. Persistent distro

Arch Linux ARM is the chosen base; Alpine remains a variant. The root is an ext4 image on the exFAT `linux`
partition, with a shared home image. NVMe writes stay within that verified partition; APFS remains untouched.
Ticket 2002 covers power-cut durability. Userland is authored in QEMU on the M4's macOS and persisted in the build script.

## I. Arch + niri desktop

The desktop root is placed with i3 and stock Mesa as defaults. The next attended window is 5072, including password
persistence. First render (5050) and niri (5053) retain their own gates. The w3 display trial (5077) is separate.
The desktop gap analysis records the wider scope.

## Completion criteria

The daily-driver milestone requires a reliable enrolled boot to the persistent NVMe root, a working panel, keyboard,
trackpad, network, power telemetry, stable 14-CPU execution with low idle power, and clean shutdown. Ticket 2001
checks the six requested capabilities on one object.

The desktop milestone adds GPU-accelerated niri at 120 Hz, brightness, audio, Bluetooth audio, useful suspend and
laptop keys. Camera, speakers and external displays can follow, but their absence must remain explicit.
