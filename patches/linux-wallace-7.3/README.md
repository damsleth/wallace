# Wallace Linux 7.3 carries

These patches apply in order with `git am` to Aurora commit [`ce759008`](https://github.com/aurora-silicon/linux). The daily kernel additionally merges mainline `v7.3.3`.

| Patch | Subject | Author |
|---|---|---|
| 0001 | Skip locked EL2 guest-timer and vGIC writes | CJ Damsleth |
| 0002 | Stop inherited non-adoptable ANS before booting | CJ Damsleth |
| 0003 | Allow WAKEUP as the only bare SPMI command | CJ Damsleth |
| 0004 | Keep cpu@10105 as a disabled placeholder | CJ Damsleth |
| 0005 | Report ANS crashes on NVMe root | CJ Damsleth |
| 0006 | Bind sn201202x only on request | CJ Damsleth |
| 0007 | Admit the 26.5.2 GPU firmware | CJ Damsleth |
| 0008 | Match macOS fast-die caps | CJ Damsleth |
| 0009 | Expose read-only fast-die limiter state | CJ Damsleth |
| 0010 | Keep sleep-retained PMP entries on | CJ Damsleth |
| 0011 | Refuse conflicting PMP sleep policies | CJ Damsleth |

## Not published here yet

These carries are the 7.3 daily line. Some features that work in the lab need changes that are not in this repository.

From a newer branch, based on Aurora's `aurora-edge-20261217-1238` tag:

- internal speakers (the J614 speaker-protection interface and its -30 dB ceiling);
- camera, hardware video decoding, sleep and thermal policy, and headphone playback, which has only been tested there;
- USB 3 host on the right-hand port;
- HDMI output (it also needs an m1n1 change).

Their device trees are left out too, because they build only on that branch.

On top of the daily line: the native internal display (3024x1890 at 120 Hz) needs three more kernel patches and an m1n1
change. Without them the panel stays on the boot framebuffer, which is the driver's fallback.

The one edge patch published so far is
[`wallace73-edge-adt-sysfs-seed-copy.patch`](../wallace73-edge-adt-sysfs-seed-copy.patch), a boot fix for the driver on
that tag. It is optional: the build script keeps `APPLE_ADT_SYSFS` off.
