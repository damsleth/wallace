# Third-party work in this repository

Everything not listed here is Wallace's own and MIT licensed ([LICENSE](LICENSE)).

| Where | From | Licence |
|---|---|---|
| `patches/linux-wallace-7.3/` | Changes to the Linux kernel, on top of [Aurora's kernel](https://github.com/aurora-silicon/linux), which itself builds on Asahi Linux | GPL-2.0, or what the changed file says |
| `patches/linux-wallace-beta3.3/` | The same, for a newer version of Aurora's kernel. Patches 0024 to 0036, 0047 to 0049 and 0052 to 0054 are Aurora's own; each names its author | GPL-2.0, or what the changed file says |
| `dts/aurora/` | Wallace device trees that include and change Aurora's | GPL-2.0 or later, or MIT; see the first line of each file |
| `scripts/pkg/av/`, except the two below | Recipes, patches and helper files from [Aurora's Arch Linux ARM packages](https://github.com/aurora-silicon/alarm-aurora), changed as [the README there](scripts/pkg/av/README.md) says | MIT, [LICENSE.alarm-aurora](scripts/pkg/av/LICENSE.alarm-aurora) |
| `scripts/pkg/av/pipewire/` | Arch Linux's and Arch Linux ARM's recipe, by way of Aurora. Its patches change PipeWire and name their authors | Recipe: 0BSD, [LICENSE](scripts/pkg/av/pipewire/LICENSE). Patches: MIT, as PipeWire |
| `scripts/pkg/av/python-cryptography/` | Arch Linux's recipe | 0BSD |
| `scripts/image/`: `build-image`, `check-basics.py`, `fetch-base.py`, `prepare-ctxr-stage2.py`, `stop-image-key-agents.py`, `diagnose-image-mounts.py`, `testlib.sh`, `finalize-image.patch`, `base.json`, `keys/` | [Aurora's Arch Linux ARM packages](https://github.com/aurora-silicon/alarm-aurora), changed as [the README there](scripts/image/README.md#where-the-code-comes-from) says | MIT, [LICENSE.alarm-aurora](scripts/image/LICENSE.alarm-aurora) |
| `scripts/pkg/mesa-aurora/`, `scripts/pkg/mesa-aurora-edge/` | Arch Linux ARM's Mesa recipe, cut down | 0BSD |
| `scripts/containers/seccomp-podman344-fchmodat2.json` | The default profile of [containers/common](https://github.com/containers/common), with one system call added | Apache-2.0 |
| `scripts/pkg/wallace-release/root/usr/share/kbd/keymaps/xkb/` | Mac keyboard layouts of [xkeyboard-config](https://gitlab.freedesktop.org/xkeyboard-config/xkeyboard-config), turned into console keymaps with `ckbcomp` | MIT and similar X11 licences, see its `COPYING` |
| `branding/wallace-v0.4/wordmarks/`, `branding/wallace-wordmark-dark.svg` | Letter shapes from the Inter typeface, as outlines. The font file is not included | Inter is under the SIL Open Font License 1.1 |

The recipes download the software they build. That software has its own licences, and each package installs them.

No Apple firmware, Apple code or data from macOS is in this repository, and none may be added.
