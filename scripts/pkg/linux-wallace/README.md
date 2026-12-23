# linux-wallace

The Wallace kernel, its modules and its headers as pacman packages, and the script that packs the same build as a boot
object. The commands are at the top of [PKGBUILD](PKGBUILD).

| File | What |
|---|---|
| `build.sh` | build directory to packages |
| `object.sh`, `bootargs/`, `test-init.sh` | build directory to one boot file with its arguments, for test boots. Only `build.sh` is needed for the image. Not in the public repository, like the pins of kernels that are not for the image. |
| `pins/<name>` | version, release and input hashes of each kernel line: `linux-wallace` (stable), `linux-wallace-full`, and `image`: the `linux-wallace` of the public image (`PINS=image`), on Aurora's beta3.3, with the public device tree and what Aurora's boot packages ask of a kernel |
| `common/` | `linux-wallace-common`, needed once per root: the check at boot that the modules belong to the running kernel, and which GPU driver loads |
| `common/test-check.sh`, `test-qemu.sh` | self-tests on an Apple silicon Mac |

## What a loader or a root can rely on

- `/usr/lib/modules/<release>/`: `vmlinuz` (the uncompressed Image), `dtbs/apple/t6040-j614s.dtb` (the daily tree),
  `dtbs/source` (its name in `dts/aurora/`), `config`, `System.map`, `pkgbase`, `kernel-notes.sha256` (the build ID as
  `/sys/kernel/notes` shows it), and the modules with depmod data.
- In the image, `vmlinuz` and the device tree are started from here. On the maintainer's older roots the kernel comes from a boot object, and the package
  brings the modules.
- `<release>` is `7.3.0-wallace-<hash of the config>-g<commit>`. The kernel refuses modules of another release, so a root and an
  object that do not match lose the modules, never load wrong ones. What boots the machine, storage, keyboard and
  screen, is built in; Wi-Fi, Bluetooth, USB adapters, VPN and firewall are modules.
- `/usr/lib/wallace/modules/<release>/` is the module set of `wallace-usb`, on the maintainer's older roots. Each kernel package owns it for its own
  kernel; the `wallace-usb` package ships sets only for kernels without a package.
- The image's kernel is built with `WALLACE_IMAGE=1` (`scripts/t6040-kbuild-aurora.sh`): HDMI sound, and smaller: headers archive as a module, no `KALLSYMS_ALL`, no ACPI. Kernel and initramfs together may
  not pass 64 MiB, the installer's limit; `scripts/image/check-basics.py` stops the image above it.
- Two kernel lines install side by side; they share only `linux-wallace-common`.
- Update both together: the new package on the root, then the new object. For one boot in between, the check unit fails and says so.
