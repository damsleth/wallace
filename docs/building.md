# Building Wallace

The kernel, the packages and the system image. The installer is not published, so you cannot install your image yet. Read
[safety.md](safety.md) before you start any of it on a Mac.

## You need

- An arm64 computer: a Mac with Apple silicon, or arm64 Linux.
- [Podman](https://podman.io), git, gpg and Python 3. On a Mac: `podman machine init --memory 16384 --disk-size 100`.
- A git clone, not a ZIP: a package's version is the time of its last commit.

Run the commands from the top of the clone. On a Mac the results must be in your home folder, because Podman sees nothing else.

## 1. The build container

```sh
TAG=localhost/wallace-alarm-build:av20261221 scripts/containers/alarm-build.sh
```

The other scripts look for this name. When Arch Linux ARM has replaced its start file, the script stops at the checksum; put the new one in it and
in `scripts/image/base.json`.

## 2. The kernel

```sh
scripts/image-kernel.sh ~/wallace-build/kernel
PINS=image PIN=1 scripts/pkg/linux-wallace/build.sh ~/wallace-build/kernel beta33 ~/wallace-build/linux-wallace
podman volume rm wallace-kernel
```

The first line applies [our patches](../patches/linux-wallace-beta3.3/README.md) to Aurora's kernel and compiles it: 15 GB inside Podman, and
10 to 20 minutes on an M1 Pro. The second makes pacman packages of it, and writes its name and checksums into
`scripts/pkg/linux-wallace/pins/image`.

[t6040-kbuild-aurora.sh](../scripts/t6040-kbuild-aurora.sh) sets its options, and stops at a driver that
we do not consider safe. [wallace-speaker-cap-check.py](../scripts/wallace-speaker-cap-check.py) tests in a finished kernel that only
the speakers' protection can open their volume.

## 3. The packages

The packages contain the public key of the updates. Make one for testing:

```sh
export GNUPGHOME=$(mktemp -d)
gpg --batch --passphrase '' --quick-generate-key 'Test <test@example.com>' ed25519 cert 1y
gpg --batch --passphrase '' --quick-add-key "$(gpg --list-keys --with-colons | awk -F: '/^fpr/ {print $10; exit}')" ed25519 sign 1y
gpg --export > ~/wallace-build/test-key.gpg

EXTRA_DIRS=~/wallace-build/linux-wallace TEST_KEY=~/wallace-build/test-key.gpg scripts/pkg/wallace-repo.sh ~/wallace-build/repo
```

`~/wallace-build/repo` is a complete pacman repository; without `EXTRA_DIRS` it has no kernel, and you can skip step 2. Commit a change to a
package first.

## 4. The image

[scripts/image/README.md](../scripts/image/README.md) has the commands, the space it needs, the test in QEMU and the leak check. Also needed:

- `-e TEST_KEY=1` for `build-image`, because of the test key. Such an image can never take a real update.
- `private/leak-deny.txt`, a list of your own names, addresses and serial numbers. The build deletes an image that has one of them in it.

The boot loader and the graphics and sound packages come from [Aurora's releases](https://github.com/aurora-silicon/alarm-aurora/releases).

## Tests

None of these needs a Mac with Wallace.

```sh
scripts/test-wallace-themes.py                  # the two themes
scripts/test-wallace-setup.sh                   # wallace setup; needs stow and perl
scripts/pkg/linux-wallace/common/test-check.sh  # the check that the modules fit the kernel
scripts/test-wallace-keys.sh                    # the update key: made, renewed, revoked, refused
scripts/test-wallace-passwd.sh                  # wallace passwd
scripts/test-wallace-snapshot.sh                # a signed set of packages, with one fault at a time
scripts/test-wallace-extras.sh                  # wallace extras; downloads up to 1.7 GB
scripts/test-wallace-software.sh                # wallace software: more programs, and updates with them
scripts/check-packages.py --self-check          # finds programs that cannot start on these Macs
scripts/image/leak-check.py --self-check        # plants every kind of leak and must find it
scripts/image/test-image.sh --self-check        # the tool that tests an image
```

On a Mac with Apple silicon, `scripts/test-wallace-update.sh` and `scripts/test-wallace-snapshot-boot.sh` update and roll back a system in QEMU,
with the packages of two different kernels: `OLD=<folder> NEW=<folder>`.
`scripts/test-wallace-setup-qemu.py` answers the first screens on a finished image. `scripts/t6040-test-wallace-sleep.sh` says at
the top how to run it.

## The older kernel, 7.3

The kernel in the [releases](https://github.com/damsleth/wallace/releases) is made from
[patches/linux-wallace-7.3](../patches/linux-wallace-7.3/README.md) by [this workflow](../.github/workflows/kernel-7.3-daily.yml), which also runs
in a fork. Its device trees:

| File, `t6040-j614s-wallace-…` | For |
|---|---|
| `daily` | the default |
| `daily-sleep`, `daily-sleep-cpuidle` | sleep tests |
| `daily-sleep-dcp`, `daily-sleep-dcp-d408` | the display driver. It needs boot loader and kernel changes that are not here |
| `daily-thermal` | `daily-sleep-cpuidle` with temperature limits. Untested |

The image's kernel uses `beta31-public`. The files with `e12` or `daily-tip` in their name belong to test kernels that are not published,
and do not build here.

## Other tools

- [t6040-build-raw-object.py](../scripts/t6040-build-raw-object.py) joins a boot loader, a kernel, a device tree and an initramfs into one
  file, and [t6040-raw-object-verify.py](../scripts/t6040-raw-object-verify.py) checks it. You supply the boot loader.
- [t6040-extract-trackpad-firmware.py](../scripts/t6040-extract-trackpad-firmware.py) reads the trackpad's firmware from Apple's macOS 26.5.2
  download. It needs the `src/` directory of the [Asahi installer](https://github.com/AsahiLinux/asahi-installer).
- [mesa-aurora](../scripts/pkg/mesa-aurora/README.md), [mesa-aurora-edge](../scripts/pkg/mesa-aurora-edge/README.md) and
  [av](../scripts/pkg/av/README.md): our own graphics and sound packages, which the image does not use.
