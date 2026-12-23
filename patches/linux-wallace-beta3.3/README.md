# Wallace kernel patches for Aurora's 7.3.0-beta3.3

This is the kernel of the system image. The patches apply in order with `git am` to Aurora's tag
[`aurora-7.3.0-beta3.3`](https://github.com/aurora-silicon/linux/commit/ad6dc4f47178648360be068abb3b4529fc669796).
`scripts/image-kernel.sh` does that and compiles: [docs/building.md](../../docs/building.md).

| Patches | What they do | Author |
|---|---|---|
| 0001, 0002 | Allow only two commands on the power chip bus: wake up, and sleep for a USB-C controller | CJ Damsleth |
| 0003, 0004, 0019, 0020, 0040 | USB-C: no unlocking of the port controller, no change of power direction where the device tree says so, less action on a doubtful liquid warning | CJ Damsleth |
| 0005, 0006 | Speakers: only with the protection program, and only root changes the route | CJ Damsleth |
| 0007, 0008, 0016–0018 | Displays: the built-in one with newer firmware, and HDMI and USB-C monitors | CJ Damsleth |
| 0009–0011, 0014, 0015, 0042–0046, 0050 | Sleep: what must stay on stays on, the display processors too; the Mac resets itself when a sleep test hangs; a sleep that would cut a running display processor is refused, and a refused sleep says who refused it | CJ Damsleth |
| 0012 | Reads Apple's hardware description without writing to it | CJ Damsleth |
| 0013 | Reports a crash of the SSD controller when the system runs from it | CJ Damsleth |
| 0021–0023 | The options that a distribution needs | CJ Damsleth |
| 0024–0036, 0047–0049 | Fixes for the video decoder, camera, Wi-Fi, display, graphics, processor speed and trackpad, taken from Aurora's later work | AxxzyWasTaken, Gleb Boushev, Ryan Murray, Nick, DjDeveloperr, VeVeeS, shaxhub |
| 0037, 0038, 0041 | Thunderbolt: stops in the same order as macOS | CJ Damsleth |
| 0039 | Video decoder: does not reset itself after a fault | CJ Damsleth |
| 0051 | Touch ID: writes only its own records on the disk, not their neighbours, and reads them back | CJ Damsleth |
| 0052–0054 | The keyboard light stops at Apple's limit, no sensors that this Mac lacks, and a USB-C monitor comes back after a quick replug, taken from Aurora's later work | Ryan Murray, Temidaradev |

Everything that Aurora has for this Mac is on in the image, but for its deep sleep: Wallace has its own, lighter one. The device tree:
[`t6040-j614s-wallace-beta31-public.dts`](../../dts/aurora/t6040-j614s-wallace-beta31-public.dts).
