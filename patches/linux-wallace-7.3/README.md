# Wallace kernel patches for Linux 7.3: the kernel in the releases

These patches apply in order with `git am` to commit
[`ce759008`](https://github.com/aurora-silicon/linux/commit/ce759008810c67190920e0aa617b3c5f26098cb2) of Aurora's kernel. How to build
it: [docs/building.md](../../docs/building.md).

| Patch | What it does | Author |
|---|---|---|
| 0001 | Skips timer and interrupt registers that are locked on this chip | CJ Damsleth |
| 0002 | Stops an SSD controller that the boot loader left running, before Linux starts it again | CJ Damsleth |
| 0003 | Allows only the wake-up command on the power chip bus | CJ Damsleth |
| 0004 | Keeps a processor core that this Mac does not have in the device tree, switched off | CJ Damsleth |
| 0005 | Reports a crash of the SSD controller when the system runs from it | CJ Damsleth |
| 0006 | Starts the USB-C port driver only when asked to | CJ Damsleth |
| 0007 | Accepts the graphics firmware of macOS 26.5.2 | CJ Damsleth |
| 0008 | Uses the same graphics temperature limits as macOS | CJ Damsleth |
| 0009 | Shows the state of those limits (read only) | CJ Damsleth |
| 0010 | Keeps parts that must stay on during sleep switched on | CJ Damsleth |
| 0011 | Refuses contradictory sleep settings for such parts | CJ Damsleth |

A kernel built from these commits has run on our Mac. The files attached to the releases have not.

The speakers, camera, video decoder, sleep, USB, HDMI and the driver for the built-in display need more patches than these. They are in
[linux-wallace-beta3.3](../linux-wallace-beta3.3/README.md), the kernel of the system image.
