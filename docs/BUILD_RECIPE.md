# Build recipe — every T6040 image and boot object

**This document is maintained, not archival.** When a build property turns out
to matter, it is added here *and* to `scripts/t6040-image-preflight.sh` in the
same change. A checklist that has to be remembered fails the same way the memory
it replaces fails — so the enforceable rules live in the script, and this file
explains why each one exists.

    scripts/t6040-image-preflight.sh \
        --kernel     $OUT/Image \
        --initramfs  $OUT/initramfs-sdroot-hardened.cpio.gz \
        --m1n1       ~/code/m1n1/build/m1n1.bin \
        --object     $OUT/<name>.raw-object.bin \
        --bootargs   '<the exact bootargs>'

For the reviewed removable-media stage-2 loader, which intentionally embeds no
Linux image and keeps the proxy escape hatch, add `--stage2-loader`.

Exit 0 means every applicable invariant holds. **Nothing gets enrolled, handed
to CJ, or booted on the rig until this passes.**

## Why this file exists

Three properties have each been forgotten or mis-set at real cost:

| what | cost |
|---|---|
| Norwegian keyboard layout | forgotten **three times**; a US map makes `\|`, `\`, `@`, `$`, `[]`, `{}` and `æøå` wrong or unreachable, so a shell is unusable for real work |
| a driver-complete kernel | a ten-day-stale `$OUT/Image` with no PCIe and no SMC driver faked an entire evening of hardware faults and caused two needless physical interventions |
| `console=` ordering | `ttydc0` last makes `/dev/console` the serial port, so the panel shows a shell that ignores the keyboard |

## Mandatory properties

### 1. Norwegian keyboard layout — every image, no exceptions

Including throwaway diagnostic images, rescue shells, and initramfs-only boots.
Three independent layers, because each covers a different consumer:

- **console / initramfs.** Ship a binary `bkeymap` at `etc/wallace-no.bmap` and
  load it with busybox `loadkmap` *before any shell can be spawned* — including
  the rescue path. busybox has `loadkmap` (binary keymap on stdin), **not** kbd's
  `loadkeys`, and ships no applet symlink for it, so invoke it as
  `busybox loadkmap < file`.
  The keymap is kernel state on the VT, so loading it in the initramfs also
  covers the console after `switch_root`.
- **Alpine / OpenRC root.** `keymap="no"` plus the console keymap service.
- **Xorg.** `XkbLayout "no"` via `/etc/X11/xorg.conf.d/00-keyboard.conf`. Set it
  by **config**, not only by running `setxkbmap` — a silenced `setxkbmap`
  (`2>/dev/null`) leaves the layout US when the binary is absent, invisibly.
  The console keymap does **not** cover X.
- **Wayland compositor (niri, 2026-11-08, ticket 5051).** A Wayland session ignores
  `00-keyboard.conf`; the compositor sets the layout itself. niri:
  `input { keyboard { xkb { layout "no"; variant "mac"; options "lv3:alt_switch"; } } }`
  in the shipped `config.kdl`, matching the Xorg spec below. Any root that ships a
  compositor must set it there. The Arch root installs it as `/etc/niri/config.kdl`
  (from `scripts/arch-desktop/niri-config.kdl`; the build runs `niri validate` on it).
  A `~/.config/niri/config.kdl` in the shared home overrides it, keymap included.
  **Enforced:** `t6040-image-preflight.sh --root <dir>` checks the console keymap, Xorg
  when installed and niri when installed; the Arch root build runs it on the finished
  root and fails on any FAIL.

Only the keyboard is Norwegian; the OS language is English (decided 2026-12-21): `LANG=en_US.UTF-8`,
`LC_TIME=en_DK.UTF-8` (ISO 8601, 24 h). The time zone defaults to UTC; set your own. The root build scripts here still
write `LANG=nb_NO.UTF-8` until that change lands.

**Mac Norwegian in the NVMe root (CJ, 2026-11-05).** The layout follows the
MacBook's key legends (`@` next to Return, `|` on Option+7, `[`/`{` on
Option(+Shift)+8). `t6040-build-nvmeroot-image.sh` sets X to xkb `no` variant
`mac` with `lv3:alt_switch` (both Option keys act as AltGr, like macOS Option;
neither works as Alt/Meta), in `00-keyboard.conf` and again from i3 after
`t6040-startx`'s own `setxkbmap`. The root's console keymap is Alpine's
`no-mac.bmap` from kbd-bkeymaps (generated from the same xkb variant), with the
keymap service's pin moved to its hash. `t6040-sdroot-startx` uses the same
spec. The initramfs layers below still ship the PC `no-latin1` map, so a rescue
shell before `switch_root` types PC Norwegian until those builds switch too.

Regenerating the keymap (Debian ships no Mac-Norwegian variant, so this is the
PC `no` layout; it is correct for `æøå` and the symbol keys):

    podman exec kbuild sh -c 'apt-get install -y -qq kbd console-data &&
      loadkeys --bkeymap /usr/share/keymaps/i386/qwerty/no-latin1.kmap.gz' \
      > $OUT/no-latin1.bmap

It is hash-pinned in `scripts/t6040-build-sdroot-initramfs.sh`; update the pin
when regenerating.

### 2. A driver-complete kernel

`$OUT/Image` is what `t6040-boot-dcuart.sh` boots, and the per-build
`Image-<config>` artifacts **do not update it** — it can silently be weeks old.
Required markers: `pcie-apple`, `macsmc`, `dockchannel-hid`.

A whole missing *subsystem* is never a hardware fault. Empty
`/sys/bus/pci/devices`, no `mmcblk0`, no `wlan0` and no `/dev/input` all at once
means the wrong kernel. A sub-second failure timestamp means a startup race or a
wrong artifact — not a power rail.

`boot-dcuart.sh` refuses a kernel missing `pcie-apple` or `macsmc`;
`BOOT_SKIP_IMAGE_CHECK=1` overrides for a deliberately minimal kernel.

### 3. Bootargs

- `console=tty0` **last**. Every `console=` receives printk, but the last becomes
  `/dev/console`, which is what init's shell opens for stdin.
- `console=ttydc0` earlier, so serial logging still works.
- `maxcpus=1` unless the object's m1n1 reserves the TrustCache and CTRR C (variant B, patches
  0001-0005 + 0007, e.g. 5034's `af537009`). Fault 205 was a secondary writing the unreserved
  TrustCache (CTRR window D); with B, 14 CPUs boot cleanly (5015 step 4, 2026-11-01). A
  multi-core object also needs `idle=nop`: default WFI idle on a secondary hangs the boot before
  the console (14/14 dead at 2/6/14 CPUs, including with Bsiq0's SIQ_CFG=0; clean at
  `maxcpus=1`). `arm64.nowfxt` is not needed. **Enforced:** the preflight parses the exact
  `maxcpus=` value, passes `maxcpus>1` only when the `--m1n1`/`--object` carries both B markers
  (`SMP-RO CTRR area` and the `TrustCache` name), and fails `maxcpus>1` without `idle=nop`.
- `rdinit=/init` for the switch-root initramfs.

### 4. Objects

- Size a whole multiple of **16 KiB**, or iBoot never runs it.
- Entry point `0x800`.
- **Window-free m1n1** for an object that directly embeds the daily Linux image
  (`strings -a m1n1.bin | grep -c 'Waiting for proxy connection'` → `0`).
  An always-proxy build is correct *only* for the rollback object.
- The reviewed removable-media stage-2 object is the narrow exception: it keeps
  a three-second host-DTR proxy escape before dispatching U-Boot, and consumes a
  one-shot no-media cookie after U-Boot's watchdog warm reset. It contains no
  Linux image itself. Run preflight with `--stage2-loader`; this exception does
  not make an unbounded proxy wait acceptable for other daily objects.
- Verify a direct Linux object with `t6040-raw-object-verify.py --strict`. If you pass an
  uncompressed `Image`, use `--kernel-output` and verify against that member —
  the packer compresses internally, so verifying against the raw file fails on
  the kernel hash.
- Build the removable-media loader with
  `t6040-build-removable-stage2-object.py`, retain its component manifest, and
  run image preflight with `--stage2-loader`; the direct-Linux verifier does not
  parse the m1n1 + DTB + arm64 U-Boot stream.

### 5. Initramfs contents

- `init`, `bin/busybox`, `etc/wallace-no.bmap`.
- `sbin/fsck.exfat`, statically linked — the initramfs carries no libc and no
  dynamic loader. Build with `make LDFLAGS=-all-static`: libtool ignores a plain
  `-static` in `LDFLAGS`, and a PIE default silently defeats it. Confirm with
  `file` reporting *statically linked*.
- BCM4388 WiFi and BT firmware, because `brcmfmac` and `hci_bcm4377` probe
  before `switch_root`.

### 6. Daily kernels are built without KVM (added 2026-10-25)

Build daily kernels with kbuild `NO_KVM=1`; the script fails if
`CONFIG_KVM=y` survives. With KVM, `reboot`/`poweroff` reaches
`kvm_shutdown` → `aic_fiq_set_mask`, whose IMP-DEF sysreg write traps because
the kernel is not at EL2, and the machine hangs after an Oops instead of
rebooting (ticket 5007). The daily+NVMe kernel `2234baad` is daily301's config
minus KVM, and 5008 B rebooted cleanly with it. **Not yet checked by
`t6040-image-preflight.sh`.**

### 7. Internal SSD read/write requires a verified cache mode and clean shutdown

The original ANS2 path rejected NVMe Flush (5006). Keep write-through by default and for kernels without verified Flush support.
An image that mounts an internal-SSD partition read/write must:

- select the reviewed cache mode before mounting. Stop if the readback differs. The existing pinned w4 daily opts into
  write-back via `wallace.writeback=1` (CJ, 2026-11-02, recorded in `t6040-nvmeroot-init`). 5047 verified Flush on the
  7.1 fwabi path. The w4 cache readback does not establish power-cut durability; see 2002.
- shut down through the `reboot`/`poweroff` syscall so `device_shutdown` runs
  the NVMe controller shutdown, which is what commits the controller's
  volatile cache (211 r3);
- write only to the label- and GPT-type-verified exFAT `linux` partition.

A crash or hard reset can lose recent writes. **Not yet checked by
`t6040-image-preflight.sh`.**

### 8. Desktop roots carry Aurora's Mesa (added 2026-12-17)

The GPU's kernel DRM name is `aurora`; stock Arch Mesa cannot drive it and falls back to llvmpipe. An Arch root
for the GPU is built with `MESA=aurora` (the guest script's default since 2026-12-17): the pinned
`mesa 1:26.3.0_devel.20261108.g8ac88a26-1` and `vulkan-asahi` in `/usr`, `IgnorePkg = mesa vulkan-asahi llvm-libs` so
a `pacman -Syu` cannot pull stock Mesa or a `llvm-libs` that breaks `libgallium`. **Enforced** by
`scripts/t6040-build-root.arch.guest.sh`: the build fails unless the package sha256s match and `aurora_dri.so`,
`asahi_dri.so`, `apple_dri.so` (the DCP card, through kmsro) and `asahi_icd.json` are installed.

The edge root for the edge kernel (2026-12-18) is built with the host env `MESA=aurora-edge`: Mesa `aurora-wip`
`39a87856` as `mesa` + `vulkan-aurora` `1:27.0.0_devel.20261217.g39a87856-1` (upstream renamed asahi to aurora:
`libvulkan_aurora.so`, `aurora_icd.json`), `IgnorePkg = mesa vulkan-aurora llvm-libs`. **Enforced** the same way, plus
`aurora_icd.json` and `libvulkan_aurora.so` and an `ldd` with nothing missing (the packages were built against LLVM
23.1.7 and run on the lock's 23.1.4). This Mesa 27 development stack (Vulkan 1.4) has been verified on hardware with
niri at 3024x1890 @ 120 Hz and a spinning Vulkan cube. Optional audio/video packages (`AV=1`)
come from `scripts/pkg/av/`. With them, and a kernel branch not published here yet, the internal speakers have played
protected noise bursts; they are not enabled by default.

## Maintenance rule

**Every error, quirk, one-off, or surprise hit during a build goes in the section
below, in the same change that hit it.** Not in a commit message, not only in
`DEVLOG.md`, not in agent memory — here, where the next build reads it. If it
cost more than a minute to work out, it belongs here. If it can be checked
mechanically, it also belongs in `t6040-image-preflight.sh`.

## Build quirks and one-offs

Each entry is *symptom → cause → fix*, so it can be recognised before it is
understood.

### Host shell (zsh on macOS)

- **`ls -t` fails: `invalid value '<file>' for '--time'`.** `ls` is aliased to
  `eza`, which has a different `-t`. Use `command ls -t` for real mtime ordering,
  and `command ls -l` when parsing size/date fields. `eza`'s long format also
  prints permissions as `.rw-r--r--`, which does not match scripts expecting
  `-rw-r--r--`.
- **A list in a variable expands as ONE argument**: `git add -- $FILES` fails
  with `pathspec '... ...' did not match any files`. zsh does not word-split
  unquoted parameters. Loop instead:
  `for f in $(...); do git add -- "$f"; done`.
- **`pgrep -c <pattern>`** needs the pattern as an operand; `pgrep -cf x` is
  fine but `pgrep -c` alone prints usage. Prefer
  `ps -ax | grep -c '[c]at /tmp/m1n1'`.
- **Piping a script to `sh -s` while it also reads stdin** silently produces
  0-byte files, then `Exec format error`. Pass the script as an argument:
  `ssh host "$(cat script.sh)"`.
- **`sleep` in the foreground is blocked by the harness.** Use an until-loop on
  the actual condition, and never background a rig command to work around it.

### Git

- **`core.fileMode=true` here, and several scripts were committed `0644`**, so
  `./scripts/t6040-boot-dcuart.sh` fails with *permission denied* (exit 126) on a
  fresh clone. Fix a mode-only change with `git add --chmod=+x -- <path>`.
  Check with `git diff --summary` (mode changes show as
  `mode change 100644 => 100755`).
- **`git reset --hard` orphans patch-created files**; follow with
  `git clean -qfd` or a later build asserts on a stale tree.

### Container, apt, and compiling

- **ALARM Mesa rebuilds cannot pin their toolchain** (2026-12-18). The makedepends (`llvm`, `clang`, `libclc`) come
  from today's ALARM repos, which keep no old versions: the 23.1.4 set behind `8ac88a26` was gone (23.1.7 served).
  Build anyway, keep the root's lock `llvm-libs`, and require `ldd`/`ldd -r` clean in the root (`MESA=aurora-edge`
  does). llvmpipe's renderer string shows the *build* LLVM version (`MESA_LLVM_VERSION_STRING`), not the loaded one.
- **Editing a PKGBUILD after the build breaks the record**: each package's `.BUILDINFO` carries
  `pkgbuild_sha256sum`. Commit exactly the PKGBUILD that was built (even a comment changes the hash).
- **`qemu-img: command not found` over non-interactive ssh to macOS**: non-interactive ssh has no `/opt/homebrew/bin` in
  `PATH`. Prefix `export PATH=/opt/homebrew/bin:$PATH` before `t6040-build-root.sh` or the place script.

- **`deb-src` lives in `/etc/apt/sources.list.d/debian.sources`** on bookworm
  (deb822 format), not `sources.list`. Enable with
  `sed -i 's/^Types: deb$/Types: deb deb-src/'`.
- **`apt-get source` warns** `Download is performed unsandboxed as root … (13:
  Permission denied)`. Benign — the source still unpacks.
- **libtool silently ignores a plain `-static` in `LDFLAGS`, and a PIE default
  defeats it too.** `./configure LDFLAGS="-static"` produced a *dynamically
  linked* binary; `CFLAGS="-no-pie" LDFLAGS="-static -no-pie"` produced a 68 KiB
  binary still linked against libc. The flag that works is
  `make LDFLAGS="-all-static"` (732 KiB). **Always confirm with `file`** —
  it must say *statically linked* — and with `ldd` reporting
  *not a dynamic executable*.
- **Debian has no Mac-Norwegian keymap**; `/usr/share/keymaps/mac/` carries only
  German variants. Use `i386/qwerty/no-latin1.kmap.gz`.
- **The kbuild container clone must be synced** (`git fetch`, `reset --hard`,
  `clean -qfd`) or cherry-picks never reach the binary. Assert the driver is
  actually present in the built Image afterwards.
- **Never reuse a BUILD_DIR across kbuild-script versions or patch-set
  changes.** `git clean -qfd` does *not* remove gitignored files, so build
  objects survive the reset — and a source file reverted by `reset --hard`
  can leave a stale object that escapes make's dependency check. Found
  2026-08-18: an Image built in a reused dir differed from a fresh-clone
  build by one code byte inside `brcmf_inform_bss` (a leftover of a patch
  the older script never applies) plus the 20-byte build ID. The two-build
  reproducibility protocol caught it; fresh-vs-fresh is the only pair that
  counts.
- **Pin `KBUILD_BUILD_VERSION` (Wallace 7.3 too; `t6040-kbuild-aurora.sh` defaults
  it to 1 and cleans with `git clean -qfdx`).** With it unset, a 7.3 Image carries
  *mixed* UTS strings by design, not from tampering or stale objects:
  `init/version.o` is built against `utsversion-tmp.h`, whose build version is
  empty (`# SMP ...`), while `init/version-timestamp.o` gets `#(.version+1)` from
  `scripts/build-version` (`#1 SMP ...` in a fresh tree, `#12` after eleven
  builds in a reused one). So the Image depends on build history. Found
  2026-11-08 on w1 (27888c9c = `#` + `#12`; historical records).
  `t6040-image-preflight.sh --kernel` FAILs when the UTS copies disagree. To
  twin an old unpinned Image exactly, use a clean tree with `.version` preset to
  N-1 and the variable unset.
- **Keep base-version tags out of the source repo you build from.** `scripts/setlocalversion` appends
  `-<count>-g<sha>` when the tag `v<KERNELVERSION>` is present and only `-g<sha>` when it is not. The count depends
  on how deep the clone's history goes, so a shallow repo with `v7.3.3` fetched builds a different Image from a repo
  without it (found 2026-11-11, wallace-7.3.3 twin). In an isolated source clone fetch the stable tag into
  a non-tag ref, as in 3021.
  For an incremental merge, check that the merge base is the prior stable parent and that no shallow boundary
  cuts the stable interval. Count real conflicts against that base before resolving them.
- **Build host (2026-12-17).** Full kernel builds run on the M1 or on the M4's macOS (Docker Desktop, 4.5 min for
  a full Wallace 7.3 build on 2026-11-11), not on BUILDHOST (43 min on 2 vCPUs). A twin still needs two clean builds.
- **DTB-only change → no kernel build.** When the kernel is unchanged, rebuild the DTBs
  from the pinned tree (`make ARCH=arm64 apple/<name>.dtb`), first prove the previous DTS set reproduces the previous
  DTBs byte for byte, then repack the object around the staged Image and verify it with `--strict`.
- **Mesa package names with an epoch cannot live on exFAT.** `mesa-1:26.3.0…` loses its `:` on the `linux` partition.
  The root build reads the exact names from `~/code/linux-build-out/pkg/mesa-aurora/` on the M4's APFS; the exFAT
  copies are matched by hash only.
- **`make olddefconfig` demotes/drops a `=y` symbol a later block re-disables,
  so config that must survive it is re-applied *after* olddefconfig** and then
  hard-asserted (`WIFI_ASSERT_AFTER_OLDDEFCONFIG`, `SD_GL9755_ASSERT_*`, and
  now `TYPEC_PD_ASSERT_AFTER_OLDDEFCONFIG`). A pre-olddefconfig `./scripts/config
  -e SPMI_APPLE` read back as *absent* because the `SD_GL9755` post-olddefconfig
  block ran `-d SPMI_APPLE` afterward. If a new switch needs a symbol built in,
  re-enable it in a post-olddefconfig block, not only before.
- **`T6040_TYPEC_PD=1` (the SPMI PD driver) is mutually exclusive with
  `SD_GL9755=1`.** The GL9755 SD-diagnostic profile deliberately strips SPMI and
  *asserts* `SPMI_APPLE` is off (it must not touch the PMU/SPMI); the PD
  controller needs `SPMI_APPLE=y`. The switch hard-errors on the combination. A
  USB-host image that wants both storage *and* the PD controller must root off an
  initramfs (or a reconciled config), not the SD-diagnostic profile.
- **The PD driver compiles against the SPMI *core* (`CONFIG_SPMI`); `SPMI_APPLE`
  is only a runtime bus dep.** So a compile-validation build can assert `SPMI`,
  `TYPEC`, `TYPEC_TPS6598X`, `TYPEC_TPS6598X_SPMI`, `USB_ROLE_SWITCH` as fatal
  and treat `SPMI_APPLE` as warn-only; a *functional* T6040 image still needs
  `SPMI_APPLE=y` (`WIFI=1`/`PCIE=1` provide it).

### Initramfs and busybox

- **cpio member paths are `./init`, not `init`.** `cpio -i --to-stdout init`
  extracts nothing and looks like a missing file; `grep -qx "./$item"` is the
  correct membership test.
- **busybox provides `loadkmap`, not kbd's `loadkeys`**, and ships **no applet
  symlinks** in this image — invoke everything as `busybox <applet>`. A bare
  `mkdir` or `switch_root` exits 127 and the kernel reports
  *Attempted to kill init*.
- **The builder writes `initramfs-sdroot-hardened.cpio.gz`**, not
  `initramfs-sdroot.cpio.gz`. Booting the latter silently uses an older image.
- **`t6040-make-initramfs.sh` installs `EXTRA_FILES` with mode 0644**, so a
  helper script shipped that way is not executable. Invoke it as
  `busybox sh /bin/<script>` (the ticket-230 fixture does this for
  `t6040-input-report`), or install it via a proper builder that sets 0755.
- **`mount --move` can fail silently**, leaving `/newroot/dev` empty. Mount
  devtmpfs explicitly.
- **Alpine has no `/sbin/agetty`**, and busybox `init` does no shell quoting in
  `inittab` — redirections arrive as literal argv. Use the inittab id field as
  the tty.
- **A shell with inherited stdin has no controlling terminal**: busybox prints
  `can't access tty: job control turned off` and ignores every keypress. Rescue
  shells need `setsid -c` on a real VT, and the console loglevel dropped first,
  or `apple-pmgr-pwrstate sync_state()` scrolls the prompt away and a working
  shell looks dead.

### Object packing and verification

- **The packer compresses an uncompressed `Image` internally**, so
  `raw-object-verify.py --strict` then fails with
  `kernel bytes/hash do not match supplied artifact`. Use `--kernel-output` and
  verify against the saved member.
- **Object size must be a whole multiple of 16 KiB** or iBoot never runs it. The
  packer pads and reports `-> 16 KiB-aligned object (N pages)`.
- **Pick the m1n1 deliberately.** Window-free boots straight through;
  always-proxy waits for a host and is correct *only* for the rollback object.
- **Check what the object CONTAINS, not a file next to it.** Verifying a
  standalone initramfs proves nothing about the object — the two can diverge.
  `t6040-image-preflight.sh --object` now carves the embedded initramfs out and
  inspects its members directly. CJ caught this gap by asking the obvious
  question "does the object actually have fsck.exfat in it?".
- **Member offsets AND sizes shift whenever any member changes size.** Reusing
  an offset/length pair noted from a previous build truncates the stream and
  yields `EOFError: Compressed file ended before the end-of-stream marker`, plus a
  hash mismatch that looks like a corrupted object. Re-read them from
  `raw-object-verify.py` output each time.
- **When scanning a blob for the embedded cpio, require the `newc` magic
  `070701` at offset 0.** A false `\x1f\x8b\x08` inside another member can
  decompress to data that merely *contains* `TRAILER!!!`; `cpio -t` then returns
  an empty listing and every member check reports a confident false failure.
  Also note `gzip.decompress()` rejects trailing data, so fall back to
  `zlib.decompressobj(MAX_WBITS | 16)` when carving a member out of a larger file.

### Rig invocation

- **`t6040-boot-dcuart.sh` takes filenames relative to `$OUT`.** Passing an
  absolute path yields a doubled path:
  `/…/linux-build-out~/…/foo.dtb: No such file`.
- **Never redirect rig-script output to `/dev/null`.** A lease expiry prints
  `rig-guard: REFUSE` and exits; hidden, the next step reads a **stale** console
  log and every conclusion drawn from it is invalid.
- **Never leave a rig command polling in the background.** A stranded
  `until grep 'Running proxy'` loop woke up on a later reboot and launched a
  second `boot-dcuart.sh` concurrently, giving
  `UartTimeout: Expected 1 bytes, got 0 bytes`.
- **`debugusb-console.sh reboot` leaves its own reader** that fights the next
  proxyclient; `boot-dcuart.sh` detaches the old reader itself, so do not
  `pkill` it by hand. Contention looks like a console log frozen at m1n1's own
  ~625 bytes / 20 lines.
- **Do not delete a console log while a reader holds it open** — output goes to
  the unlinked inode and a good boot reads as empty.
- **`rig-guard` exits before any in-script checks**, so a guard added to
  `boot-dcuart.sh` cannot be tested with a fake `RIG_AGENT`.

## Verification discipline

Two habits that have each produced a wrong conclusion here:

- **Confirm the check works before trusting a negative.** `strings … | head -1`
  once hid the very line that disproved a theory, and a `grep -c` for the wrong
  driver name returned a confident `0` for a kernel that had the driver. Always
  match a control string too — the preflight does this deliberately.
- **`grep -q` in a pipeline under `set -o pipefail` reports false failures**: it
  exits early, the upstream `gzip` takes `EPIPE`, and the pipeline status is
  non-zero. Count matches instead. This bug was in the first version of the
  preflight script and would have condemned good images.

### SD-root / initramfs interaction (added 2026-08-04)

- **`/init` refreshes the card's helpers every boot, so anything the card has
  that our copies lack is DESTROYED.** This cost two regressions in one session:
  refreshing `/etc/inittab` removed the card's `ttydc0` getty (losing all remote
  access) and then its `t6040-startx` entry (losing the GUI). **Rule: the shipped
  `inittab` must be a superset of everything the card is expected to run**, and
  the refresh must ship the whole dependency closure of what it installs.
- **Keep one dependency-free serial shell.**
  `ttydc0::respawn:/bin/busybox sh -l` cannot fail for a missing helper, unlike
  `early-console` → `t6040-b0-ttydc0-console` → `getty` + autologin. Losing the
  serial shell while a window-free object is enrolled means **no way in at all**.
- **The X0 socket existing does not mean X accepts connections.** A `setxkbmap`
  call right after the socket appears fails with `Cannot open display ":0"`, and
  `XAUTHORITY` must be set explicitly. Retry until it succeeds and log the result;
  a silenced failure leaves a working desktop in the US layout.
- **An empty WiFi scan is not broken WiFi.** A stale (or self-colliding)
  `wpa_supplicant` starves the radio: `iw scan` returned 0 networks, and after
  `killall wpa_supplicant` the same scan returned 75. The giveaway in the log is
  `nl80211: kernel reports: Match already configured`.
- **Verify by booting the real object, not the build.** Both regressions above
  passed every static check and were only caught by `t6040-boot-raw-object.sh`
  plus a live query over the serial shell.

### Desktop, input and locale on the SD root (added 2026-08-04)

All of these looked like driver or hardware faults and were none of them.

- **X gets NO input devices unless `udevd` is running.** `libinput_drv.so` being
  installed is not enough — Xorg autoconfigures input through udev, and without
  it silently starts with zero devices while logging *"If no devices become
  available, reconfigure udev or disable AutoAddDevices"*. The console keyboard
  keeps working, so it looks like an X or HID bug. Start `udevd --daemon`,
  `udevadm trigger` (subsystems **and** devices) and `udevadm settle` before X.
- **Do not run X on a VT that also has a login shell.** `inittab` respawns a
  shell on `tty1`; with Xorg on `vt1` the shell owns the terminal and keystrokes
  never reach X. Xorg runs on **vt2**, which also leaves Ctrl+Alt+F1 as a rescue
  console. Confirm with `cat /sys/class/tty/tty0/active` — it must name X's VT.
- **`Xft.dpi` scales pango (i3, i3bar, i3status) but NOT `st` or `dmenu`**, which
  are built with a fixed `pixelsize` font spec and ignore DPI completely. They
  need an explicit `-f`/`-fn`. Current values: `Xft.dpi: 192`, `st -f
  monospace:pixelsize=28`, i3 `font pango:DejaVu Sans Mono 10` — the pango size
  stays 10 *because* Xft.dpi already doubles it; raising it to 16 made the bar
  and tab titles far larger than the terminal.
- **`Xcursor.size` does nothing without a cursor THEME.** With only `hicolor`
  installed (no `cursors/` directory) X falls back to the fixed-size core cursor
  bitmap, so the pointer stays tiny while text scales correctly. The Adwaita
  cursors are bundled in the initramfs (~1.3 MiB compressed, 124 files) rather
  than `apk add`ed, so a machine with no network still gets a usable pointer.
  `XCURSOR_THEME`, `XCURSOR_PATH` and `Xcursor.theme` must all be set.
- **st's zoom keys are unreachable on this keyboard.** `Ctrl+Shift+Page Up/Down`
  needs `Fn+Up/Down` on an Apple keyboard; set the font explicitly instead.
- **i3's modifier is `Mod4` = the ⌘ key** (`/etc/i3/config`). With no terminal
  open, ordinary keys produce no visible response, so a perfectly working
  keyboard reads as dead. `⌘+Enter` opens `st`. Before declaring input broken,
  measure it: `timeout 60 cat /dev/input/eventN > /tmp/x.raw` then `wc -c`.
  That bypasses X, udev and libinput entirely and gives a yes/no in one number.
- **Only one `wpa_supplicant` may run.** OpenRC's `net` runlevel starts its own;
  a second instance does not fail loudly — it logs `nl80211: kernel reports:
  Match already configured` and starves the radio, so `iw scan` returns **zero**
  networks and it reads as broken WiFi. Cooperate with a running instance rather
  than `killall`-then-restart, which just races OpenRC's supervisor.
- **`iw scan` returning 0 while a supplicant runs is normal** — the supplicant
  owns scanning. Ask it instead: `wpa_cli -p /run/wpa_supplicant -i wlan0
  scan_results`.
- **`ctrl_interface=/run/wpa_supplicant` must be in the config**, or `wpa_cli`
  cannot attach and every diagnostic is blind.
- **udhcpc needs `-s /usr/share/udhcpc/default.script`.** Without it a lease
  cannot be applied; give it generous retries, because the AP may not answer
  DHCP for a few seconds after association.
- **`/etc/localtime` is absent on a fresh card**, so the whole system runs UTC
  and the bar clock is two hours behind Oslo in summer. The zoneinfo database is
  already present — only the symlink is missing.
- **wpa credentials are refreshed from the image every boot.** Installing them
  only-if-absent stranded the card on a one-network config while the host file
  had three, so the machine hunted for an out-of-range SSID. `~/wpa.conf` on the
  host is the source of truth.

### Host shell aliases (superseded 2026-08-04)

CJ has removed the `cat`→`bat` and `ls`→`eza` aliases. Both had caused real
damage: **`cat ~/file` piped through `bat` injects ANSI colour codes and
box-drawing characters**, which corrupted a config being written to the machine
over the serial console. If a heredoc arrives mangled, suspect a pager alias and
use `command cat`.

### Isolated ANS2 IOQ-size build (2026-09-20/21)

- **Container overlay nearly full:** preserve old artifacts; use a mounted
  case-sensitive APFS sparse image under linux-build-out. Verify the container
  sees distinct `Case`/`case` inodes before checkout. Each build gets a fresh
  source/output directory on that volume; no objects copied between builds.
- **`git clone --local --shared` copies a large pack anyway:** the source is
  shallow and Git ignores local sharing for this clone form. For this offline
  build, initialize a fresh repository, point its object alternates at the
  read-only `/src/.git/objects`, copy the shallow boundary, and check out the
  exact source HEAD. `BUILD_WORKTREE=1` verifies HEAD before applying patches.
  This shares immutable source objects only, never compiled output.
- **Global `/out` publications can collide:** stage the canonical harness and
  patches inside the experiment directory. Retain both the canonical harness
  and a derived copy with literal `/out` paths relocated into that staging
  directory. Hash both; set a distinct artifact suffix for each clean build.
- **Tethered proxy payloads intentionally wait for a proxy:** use preflight
  `--proxy-payload` for split Image/DTB/initramfs plus the chainloaded m1n1.
  This flag rejects enrolled `--object` and `--stage2-loader` combinations;
  the daily embedded-image window-free rule is unchanged.
- The candidate uses `NVME_IOQ_SIZE=1` with final built-in/disabled config
  assertions. The modern crashlog decoder is excluded: review found that its
  local section checks do not fix the legacy parser's outer bounds checks.
  Decoder hardening remains a separate task; preserve the raw console on failure.

- **APT says an InRelease is not valid yet:** VM time can lag the repository
  timestamp. Do not turn off APT date validation. For repeat builds with the
  existing toolchain, `KBUILD_SKIP_DEPS=1` verifies all required packages through
  dpkg before skipping refresh/install; otherwise correct the VM clock first.

- **Shared-filesystem builds report `Too many open files`:** this recurred
  after restarting the VM; reducing jobs did not resolve it. Preserve the failed
  logs and build in native Linux storage, not the host APFS/virtiofs directory.
  The build VM disk was grown from 60 to 80 GiB to keep prior builds intact.
  Do not count an interrupted/incremental retry as the second clean build.
  Compare the final Image/System.map/config/DTB bytes with the first build.
- **Build VM clock lags after host sleep:** restart the idle build VM before a
  fresh build. A machine launched under a short-lived command session may be
  reaped when that session closes, even with nohup. Start the VM using a
  detached session (`subprocess.Popen(..., start_new_session=True)`) and wait
  for an actual connection before using the container. This is build-host
  process handling, not a target-device operation.

- **`podman machine set --disk-size 80` enlarges the disk but not this existing
  CoreOS root partition:** after verifying the build VM's `/dev/vda4` is its
  final XFS partition, grow it with `growpart /dev/vda 4`, then run
  `xfs_growfs /var` inside the build VM. `/sysroot` is a read-only mount and
  rejects growth; `/var` is the writable mount of the same filesystem. Confirm
  `df` inside kbuild shows the new capacity before beginning a fresh checkout.

### Daily+NVMe kernel and NVMe root image (5005, 2026-10-25)

- **`KBUILD_CLONE_SRC=/build/linux-mirror.git`:** cloning the shallow `/src`
  copies the whole pack over virtiofs; a mirror on the build VM's native disk
  takes seconds. The tree is still a fresh clone, and kbuild stops unless the
  mirror's branch head equals `/src`'s.
- **`NVME_IOQ_SIZE=1` used to force SPMI/NVMEM/RTC off,** which is right for
  the minimal NVMe test kernel but failed the WiFi asserts in the daily+NVMe
  union, and then tripped the IOQ forbidden-config guard. Both now make an
  exception only when `WIFI=1` (`1230939`, `48c7384`); the 5003 test kernel
  config is unchanged.
- New switches: `NVME_EXFAT=1` (requires `NVME_IOQ_SIZE=1`), `NO_KVM=1`
  (see Mandatory §6), and `NVME_FLUSH_TCB=1`, which applies
  `t6040-nvme-apple-flush-tcb.patch`. 5006 showed that patch does not fix Flush,
  so no payload uses it.
- **Root image is not byte-reproducible:** `mkfs.ext4 -d` stamps times, so
  `wallace-root.img` is pinned by hash (raw `e3fa66b5…`) rather than rebuilt.
- **`podman machine ssh -- … sh -c '<script>'` splits its arguments,** so
  part of an inline script runs on the VM. Pass the container script as a file.
- **Never `rm -rf` a work tree with live mounts in a privileged container.**
  BusyBox `umount` has no `-R`; a cleanup that relied on it deleted the podman
  VM's devtmpfs nodes through a bind-mounted `/dev`, and podman was broken
  until the VM restarted. Detach each mount, then refuse to `rm` while
  anything is still mounted.

### Historical LC1 source plan

The October audit
is complete. The Aurora 7.3 rebase superseded its LC1 assembly plan, and
ticket 6004 is archived. Use NEXT_STEPS.md and the current
ticket for new source candidates. Keep the 6001 payload unchanged.

For any refresh, pin the kernel, DT, firmware and matched m1n1/proxyclient
revisions. Review the effective storage and power-domain paths before building
an object. Apply the keymap, exact-Image, two-build, preflight and independent
artifact-review requirements to the selected candidate.

### Verified USB-root source candidate (6005, not a qualified image)

The USB-root gate evidence
records a separate `t6040-init-usb-root-verified` source. Existing builders do
not select it. It requires the pinned Norwegian map before every shell,
selector library, reviewed physical-stick identity, static metadata helper
and static e2fsck. The historical098 root needs Norwegian root config and an
OpenRC shutdown mount-ro link; a metadata PASS alone does not qualify it.
The target helper build also requires `linux-headers` for `linux/fs.h`; Alpine
build-base alone is insufficient. Its first native build and48 regular-file
cases pass. The current init additionally passes41 intercepted startup cases;
the separately staged root has six real OpenRC/ext4 host shutdown passes and
two identical root archives. Actual USB handoff, BusyBox-init power dispatch,
final static tools/identity packaging and two clean helper/initramfs builds
with preflight remain. Host namespace results do not qualify a live boot.
Do not publish a boot object or alter305/6001 payloads from this source phase.
