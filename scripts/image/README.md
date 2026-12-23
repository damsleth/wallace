# The Wallace image

Builds a root image in Aurora's shared disk layout, tests it in QEMU, and refuses to let a public one out with personal data or
Apple's files in it. No Mac is needed for any of this.

**State (2026-12-23): all three images build and pass the test in QEMU. `public` has been installed on our Mac; the newest build has only run in QEMU.**

| File | What it is |
|---|---|
| `build-image` | `public`, `cj` (`public` plus a folder of your own files) or stock `arch-minimal`; output for the installer in `$WORK/out` |
| `finalize-image.patch` | our change to Aurora's `finalize-image`, which `build-image` downloads by commit and SHA-256 |
| `check-basics.py`, `fetch-base.py`, `prepare-ctxr-stage2.py`, `stop-image-key-agents.py`, `diagnose-image-mounts.py`, `testlib.sh`, `base.json`, `keys/` | Aurora's helpers for it |
| `leak-check.py`, `leak_check_selftest.py` | the leak check and its proof |
| `test-image.sh`, `test_image_vm.py` | the QEMU test |
| `check-boot-files.py` | whether the finished EFI partition carries our device tree and kernel. `build-image` runs it for `public` and `cj`, and deletes the image if it does not pass |
| `Containerfile` | the container all three use |

## Build

Needs a rootful podman, on an Apple silicon Mac or AArch64 Linux. On Linux use `P="sudo podman"` (and `--network host` for the build and `podman build`, if a firewall cuts off podman's own network).

`--hostname` matters: GnuPG writes the machine's name into a lock file, and the deleted name stays in `root.img`.

```sh
P="podman --connection podman-machine-default-root"
R=$PWD                                 # the root of this repository
$P build -t localhost/wallace-image-builder:44 $R/scripts/image
$P volume create wallace-image
TAG=$(gh api repos/aurora-silicon/alarm-aurora/releases --jq '[.[] | select(.tag_name | startswith("testing-"))] | max_by(.published_at).tag_name')   # GitHub's order is not by date

# 1. Stock Aurora, to prove the builder and the test
$P run --rm --name wallace-image-build --hostname wallace-build --privileged --ipc=host -v /dev:/dev -v /run/udev:/run/udev:ro \
    -v $R:/src:ro -v wallace-image:/work -e WORK=/work \
    localhost/wallace-image-builder:44 bash /src/scripts/image/build-image arch-minimal "$TAG"

# 2. Our packages; <kernel> is the output of PINS=image scripts/pkg/linux-wallace/build.sh
IMAGE=1 EXTRA_DIRS=<kernel> scripts/pkg/wallace-repo.sh <repo>

# 3. Wallace: as 1, with the package repository in it
#    -v <repo>:/repo:ro -e WALLACE_REPO=/repo                       ... build-image public "$TAG"
#    and for cj also -v <overlay>:/overlay:ro -e CJ_OVERLAY=/overlay ... build-image cj "$TAG"

# Bring it to the Mac
N=arch-minimal; mkdir -p ~/wallace-build/image/$N
$P run --rm -v wallace-image:/work:ro localhost/wallace-image-builder:44 cat /work/out/$N-filesystems.tar.zst \
    | tar -xf - -C ~/wallace-build/image/$N
```

`WORK` must be on the machine's own disk (a volume), not a folder of the Mac: the build punches holes in its images.

| Space | |
|---|---|
| `WORK`, `arch-minimal` | 9 GB at the peak (measured); 2.5 GB of it stays: the base and the 1.7 GB bundle |
| `WORK`, `public` or `cj` | 6 GB each when done, base and 1.4 GB bundle included (measured) |
| Unpacked image | 3.3 GB `arch-minimal`, 2.7 GB `public` (measured) |
| QEMU test | 5.2 GB `arch-minimal`, 18.3 GB `public` or `cj` (measured): one disk at a time, written full by the encryption |

`arch-minimal` has 413 packages: `esp/` 579 MB, `boot.img` 1.07 GB (88 MB used), `root.img` 4.8 GB (2.8 GB used). `esp/` holds a
Stage 2 for every Mac (458 MB); the installer picks one. Two busy cores need 8 minutes for the build, and 1 for the base.
`public` has 682 packages: `esp/` 144 MB, `root.img` 15 GB (2.3 GB used). It needs 10 minutes, then 12 for the leak check.

The installer takes no file over 64 MiB (67,108,864 bytes) on the EFI partition; `check-basics.py` stops the build above that. The
largest is the one-file kernel (UKI): 61,905,920 bytes in `arch-minimal`, 61,741,568 in `public`. A Mac under aura needs that file, so both parts have
to stay small: the image has its own build of our kernel, and an initramfs without udev's hardware database.

**The update key.** An installed system takes updates signed with `keys/wallace.gpg` only. While that key is missing,
both steps stop. For a test: `TEST_KEY=<throwaway public key>` for `wallace-repo.sh`, and `-e TEST_KEY=1` for the build. The
output then has a file `TEST-KEY`: it is not for release, and it can never take a real update.

`origins.txt` in `$WORK/out/<profile>/` says which repository each package came from. The first snapshot must hold them all.

**`public` and `cj`** have the same packages. `cj` also gets the files in `CJ_OVERLAY`, laid out as in the root, for a system of your
own: for example `etc/sudoers.d/` or `etc/ssh/sshd_config.d/`. It skips the leak check and the test for an sshd that is on, so never
publish one. Name, home and Wi-Fi are asked at first boot, as for anyone.

If the build stops and says "Image mounts remain", do **not** delete that folder: it may have `/dev` in it. Detach each mount first.

## Test in QEMU

```sh
scripts/image/test-image.sh --self-check                                      # 10 s, no image
scripts/image/test-image.sh <unpacked image> <new work dir> [first|menu|rescue|de|cut]...
IMAGE_PODMAN=docker scripts/image/test-image.sh ...                           # on a Mac with Docker Desktop
IMAGE_SCREEN=1280x800 scripts/image/test-image.sh ...                         # smaller than the Mac's panel, for a slow machine
scripts/image/test-image.sh --disk <unpacked image> <work dir> <name>         # only the disk, for ../test-wallace-update-image.py
```

The header says what each run does, and `menu` and `rescue` need `first` before them. Without hvf or KVM it falls back to slow emulation, and
multiplies every time limit by 20: a run takes 7 to 13 minutes on two cores, more when they have other work. With hvf on an M4 Pro it is 1 to 3.
For a `cj` image set `IMAGE_PROFILE=cj`. It types on a USB keyboard, because Wallace's kernel has no `virtio_input`. It answers
our own first-start screens in `public` and `cj`, and Aurora's questions in `arch-minimal`.

Every password in it has a character that a US keyboard map gets wrong, so a wrong map anywhere stops the run. The work dir holds
screenshots: `*.prompt.png` is the splash with its question, `*.encrypting.png` the first boot, `*.menu.png` the boot menu.

QEMU cannot show: iBoot, m1n1, Apple's display, NVMe, Wi-Fi, keyboard and sleep.

## Leak check

```sh
scripts/image/leak-check.py --self-check               # 1 min; plants every kind of leak and must find each one
scripts/image/leak-check.py <installer output, folder, raw image or file>
```

`LEAK_CHECK_PODMAN=docker` works too and needs 80 s, but Docker Desktop cannot read all attributes of files on the Mac: class 0 hits
beside the images then mean nothing. The build's own run counts.

`build-image public` runs both and deletes the image if the check does not pass. The values to look for are in
`private/leak-deny.txt`, which is not in the repository: one `<kind> <value>` per line, at least one for each kind that
`leak-check.py` lists (`KINDS`). A hit is reported by line number. Without that file nothing passes.
When a new device, network or account comes into use, **add it there**: the check only knows what is in the file.

A hit that is not a leak (Arch ships test keys and example files) gets a line in the list next to the rule, with the reason.
`arch-minimal` fails with four hits that are Aurora's own and are not in `public`: its polkit file for Touch ID, Flatpak's polkit
rule, and two old firmware files that cannot be unpacked.

What it cannot see:

- **Anything private that is not in the deny file** and is not a key, password, account, history or saved network.
- Values that are encrypted, or encoded (base64, hex), and text drawn in pictures or packed inside PNG and PDF.
- Deleted data that was compressed and is in pieces, or was compressed by btrfs with zlib or lzo. `build-image` uses zstd, and
  `fstrim` empties the free space before the images are copied, so there should be no deleted data at all.
- Deleted Apple files, and passwords of saved networks in deleted data (a network name from the deny file is found).
- A deleted file's name when the name is split over two places on the disk.
- UTF-16 text in files over 4 MiB and in raw images. Smaller files are read as UTF-16 too.
- A file of a package that was changed after installation, unless another rule finds it. Files in `/var` without an owner are
  only checked for keys, identity and Apple.
- An Apple file under another name, in another version than those in `scripts/t6040-apple-firmware.sha256`, and in a format the
  check does not know. Apple's speaker tuning has no hash in that list; it is found by its path only.

## Where the code comes from

| Source | Commit | Licence |
|---|---|---|
| `aurora-silicon/alarm-aurora` | `eb07a3dc534c8990e9baf4d0f8e6c29d5ecf017e` | MIT, `LICENSE.alarm-aurora` |
| `aurora-silicon/aurora-platform` (downloaded, not copied) | `3ef4cd0df1703c17966f24f92a19431f85c492e9` | MIT |

Unchanged: `stop-image-key-agents.py`, `diagnose-image-mounts.py`, `testlib.sh`, `base.json`, `keys/`.

Changed:

- `build-image`: profiles `public` and `cj`; KDE, GNOME and Edge taken out; for ours a 1 GiB EFI partition, a 16 GiB image, the
  subvolumes `snapshots`, `log` and `pkg`, our packages, `aurora-speaker-upgrade` and `aurora-stub-finish` masked, the gates in
  `wallace_gates`, and the leak check. For every profile: root's password is removed and not only locked, backups of the
  account files are deleted, the package cache is really emptied (`pacman -Scc --noconfirm` deletes nothing), and the base's own
  kernel is deleted before `/boot` is mounted over it (Aurora ships 180 MB of it, hidden there).
- `prepare-ctxr-stage2.py`: requires only the J614s, not Aurora's five boards. This holds for `arch-minimal` too.
- `finalize-image.patch`: `image.json` says `wallace-niri` for `public` and `cj`, the only name our installer accepts; and
  `wallace-snapshot menu` runs after the last time the finalizer writes the boot menu (our look and names, rescue entry, no editor); and
  both loaders get our logo: Stage 2 as aura's own logo record, Stage 1 through `stage1-logo.py`.
- `check-basics.py`: knows our profiles and expects kitty; leaves out what we do not ship (Aurora's wallpaper and logo, 4K pages,
  lid setting, Touch ID); no sshd check for `cj`.
- `fetch-base.py`: paths, and the output folder as an argument.

`stage1-logo-installed.py` does the same for a Mac that is installed already (`docs/RUNBOOK.md` section 10); `test-stage1-logo-installed.py`
tests it in a second.

To follow a new Aurora version: `git diff <old> <new> -- scripts/build-image scripts/check-basics.py scripts/fetch-base.py
scripts/prepare-ctxr-stage2.py scripts/testlib.sh images/base.json keys` in a clone, carry the changes over, then set the new commit here, in `build-image` (with
the platform's SHA-256) and in `Containerfile`. `build-image` must use the `aurora-platform` commit that Aurora's
`aurora-firstboot` package is built from.
