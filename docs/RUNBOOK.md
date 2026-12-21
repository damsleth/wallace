# T6040 runbook

This file contains operational commands. Read NEXT_STEPS.md
for the current run order, COORDINATION.md before a rig run,
and [DEVLOG.md](DEVLOG.md) for failure history.

## 1. Select a ticket and acquire the rig

    scripts/rig-lease.sh queue next --rig
    scripts/rig-lease.sh status
    scripts/rig-lease.sh acquire <agent> "<ticket and task>" <m1n1-sha>
    export RIG_AGENT=<agent>

The ticket must already be approved and ready. Do not use the lease for builds,
reviews, or documentation.

At the first Linux boot of the window, read the NVMe SMART counters for the H3
budget (read-only; the lease holder runs it over `scripts/m4-ssh.sh`):

    sudo python3 t6040-nvme-smart.py      # copy scripts/t6040-nvme-smart.py to the M4 first

Note `unsafe_shutdowns` and `power_cycles` (method: `historical records`).

## 2. Recover and attach DebugUSB

Every successful Linux chainload consumes the current proxy. Before each new
chainload:

    RIG_AGENT=$RIG_AGENT bash scripts/t6040-debugusb-console.sh reboot

The helper enters DebugUSB, starts kisd, places the PTY in raw mode, and waits
for `Running proxy`. Confirm the proxy:

    ~/code/m1n1/venv/bin/python scripts/t6040-proxy-alive.py \
        --device /tmp/m1n1 --timeout 5

Do not leave a manual `cat /tmp/m1n1` running while proxyclient owns the PTY;
it will steal reply bytes.

**Host prerequisite (macOS 15.8.1, 2026-10-24).** `deviceinterfaced` can claim
the M4's "Debug USB" device (`05ac:1881`). Symptom: kisd repeats
`could not open device for exclusive access (error 0xe00002c5)`, no proxy
reply, and `ioreg` shows `IOUserClientCreator = "pid …, deviceinterfaced"` on
`Debug USB`. Workaround, **run by CJ, not an agent**: start kisd first and
leave it retrying, then

    sudo kill -9 $(pgrep -x deviceinterfaced)

kisd then takes the device, and the respawned daemon does not reclaim it while
kisd holds it. `launchctl kill` is refused under SIP.
Evidence.

The daemon can take the device again on **every** re-enumeration, including
after a recovery or watchdog reboot, so check `ioreg` after each reboot
(2026-10-25). It sometimes claims only the **interface** (`UsbExclusiveOwner`
on `IOUSBHostInterface@0`, nothing on the device). For a session with many
reboots, CJ runs the watcher in its own terminal (2026-11-01):

    sudo bash scripts/t6040-deviceinterfaced-watch.sh

It scans every owner under `Debug USB` once a second and kills
`deviceinterfaced` wherever it holds the device or the interface. A running
copy does not pick up later edits to the script, so restart it after a change.

**`Failed to send VDM` after `Rebooting target into normal mode... OK`**
(2026-11-01, 3 of about 10 reboots out of Linux, CJ: "just wait like 10
seconds"). The M4 still reaches `Running proxy`, but the kisd session opened
during the failed switch is stale and the proxy gives no reply. Do not send
more VDMs. Wait about 10 s, then restart kisd **without** a reboot:

    RIG_AGENT=claude bash scripts/t6040-debugusb-console.sh   # no argument: kisd + reader only
    pkill -f '^cat /tmp/m1n1$'; ~/code/m1n1/venv/bin/python scripts/t6040-proxy-alive.py --device /tmp/m1n1 --timeout 5

A restart can panic kisd once on leftover KIS bytes (`split_to out of bounds:
44 <= 32` in `bytes.rs`), so if `/tmp/m1n1` is missing or the proxy is silent,
run it again. Escalate to a physical power cycle only if three such restarts
give no proxy. Evidence.

**Manual recovery when the M4 shows `Running proxy` but the link is silent**
(worked on 2026-10-25 after three failed reboots). Order matters: kisd
attached and a console reader running *before* the reboot.

    # kisd running and holding Debug USB; then, in its own shell:
    cat /tmp/m1n1                         # reader, left running
    sudo -n /usr/local/bin/macvdmtool reboot debugusb
    # wait for "Running proxy" in the reader, then stop only that reader:
    pkill -f '^cat /tmp/m1n1$'
    ~/code/m1n1/venv/bin/python scripts/t6040-proxy-alive.py \
        --device /tmp/m1n1 --timeout 5

Keep the `pkill` pattern anchored so it cannot match another process. Use this
only between runs; `boot-dcuart.sh` manages its own reader during a boot.

**kisd and the console reader can die silently mid-window** (2026-12-17), even
with the `deviceinterfaced` watcher running. A no-argument
`scripts/t6040-debugusb-console.sh` re-attaches the console under a running
Linux. Before any reboot whose teardown is evidence, write a marker to
`/dev/kmsg` over ssh and wait for it in the console log.

## 3. Chainload

For a ticket-specific raw object:

    RIG_AGENT=$RIG_AGENT bash scripts/t6040-boot-raw-object.sh \
        <object.bin> <full-sha256>

For the standard DockChannel kernel/initramfs loop:

    RIG_AGENT=$RIG_AGENT bash scripts/t6040-boot-dcuart.sh

Logs (a human may `tail -f`; an agent waits with `scripts/rig-wait.sh log …`
and reads through `scripts/console-clean.sh`):

    ~/code/linux-build-out/raw-object-chainload.log
    ~/code/linux-build-out/dcuart-console.log

Send a command to the Linux tty and get its output (needs the lease):

    CONLOG=~/code/linux-build-out/dcuart-console.log \
      RIG_AGENT=$RIG_AGENT scripts/t6040-console-cmd.sh 'uname -a'

Use `scripts/t6040-bootcap-fb.sh <dtb> <initramfs>` only when the ticket
specifically requires panel-only observation.

For one SMP/idle experiment boot on the storage-free cow-report harness (tickets 217/5011/5015):

    [IDLE=nop|none] [NOWFXT=0|1] [XARGS_EXTRA='nohz=off'] [INITRAMFS_VARIANT=hotplug] \
      bash scripts/t6040-run-cow-report.sh <variant> <maxcpus> <new-run-dir>

`<variant>` picks a hash-pinned m1n1: `b` (variant B, the daily SMP m1n1), `bsiq0`/`bsiq2`, or the start-mask
builds `bp0c1`/`bp1c0`/`be0` that start only the boot core plus that one secondary (kboot nops the other cpu
nodes). `IDLE=none` boots with the kernel's default WFI idle, which hangs whenever a secondary is up. After a
dead boot, recover the proxy before the next run (wait 10 s after "Failed to send VDM", then restart kisd).

## 3a. NVMe launchers (tickets 5006, 211/5003, 5008)

Each launcher checks the payload's `SHA256SUMS` (or the pinned m1n1 hash),
refuses to reuse an existing run directory, and boots through the lease
checks. They hardcode `RIG_AGENT=claude` / the `claude` lease; use them under
another handle only after changing that deliberately.

    # 5006: chainload the NVMe-fixed m1n1 7de07c71 over the rollback, then the
    # m1n1 proxy Flush probe (no data writes). Never nvme_init on the rollback.
    scripts/t6040-run-nvme-flush-probe.sh <run-dir>

    # 211/5003: exFAT write test; enforced 300 s host deadline after handoff.
    PAYLOAD=nvme-exfat-write-20261025c/payload \
      WRITE_ARGS='nvmewritedir=TAG nvmewc=through [nvmeend=reboot]' \
      scripts/t6040-run-nvme-write.sh write|verify <run-dir>

    # 5008: the NVMe daily-root steps (payloads nvmeroot-20261025/payload-*).
    # A = 6001 read tester on the new kernel; B = root installer (15 min
    # deadline); C = NVMe-root boot, console capture only.
    scripts/t6040-run-nvmeroot-step.sh A|B|C <run-dir>

Use the same `TAG` for a write and its verify. `macvdmtool reboot` is a hard
reset with no NVMe controller shutdown, which is what a verify boot tests.

Use the [reviewed cache mode](BUILD_RECIPE.md#7-internal-ssd-readwrite-requires-a-verified-cache-mode-and-clean-shutdown)
for the exact object. For a writable internal SSD root, shut down cleanly from Linux. A DebugUSB reset skips NVMe
shutdown and can lose recent writes. Write only to the label- and GPT-type-verified exFAT `linux` partition.

## 4. Preserve evidence

The standard console log is rotating scratch space. For a result:

1. start a uniquely named transcript before boot;
2. stop capture only after the pass/fail boundary;
3. hash it before reboot;
4. record the exact command, object, member hashes, and first divergence.

Never infer a kernel hang from an empty ttydc0 log until a fresh reader and
proxy control prove the observation channel works.

## 5. Release

Return the target to a quiescent proxy, then:

    scripts/rig-lease.sh release $RIG_AGENT --state healthy

If the link is unhealthy or uncertain:

    scripts/rig-lease.sh release $RIG_AGENT --state wedged

Do not silently hand off a wedged KIS link.

Before the last shutdown of the window, read the SMART counters again and add one
row to `historical records`: Δ`unsafe_shutdowns` must equal the
window's forced resets and power cuts; stop and report on any rise in
`media_errors`, `num_err_log_entries` or `critical_warning`.

## 5b. Verify the kernel before you boot it

`$OUT/Image` is what `t6040-boot-dcuart.sh` boots, and the per-build
`Image-<config>` artifacts do **not** update it. Check before blaming hardware:

    command ls -l $OUT/Image                       # date must match the build
    strings -a $OUT/Image | grep -m1 'Linux version'
    strings -a $OUT/Image | grep -c pcie-apple     # 0 == no PCIe driver
    strings -a $OUT/Image | grep -c macsmc         # 0 == no SMC driver

`boot-dcuart.sh` enforces this and refuses a kernel missing either marker;
`BOOT_SKIP_IMAGE_CHECK=1` overrides for a deliberately minimal kernel. `ls` is
aliased to `eza` here, so use `command ls -t` for real mtime ordering.

Cleaner than copying over `$OUT/Image`: pass the pinned artifact directly with
`IMAGE=Image-<name>` (relative to `$OUT`) —

    RIG_AGENT=$RIG_AGENT IMAGE=Image-trackpad-reset-contract \
        bash scripts/t6040-boot-dcuart.sh <dtb> <initramfs>

The kernel marker check runs against whatever `IMAGE=` names, and `$OUT/Image`
never silently shadows the intended build (proven in the 230 and 108 runs).

An entire missing subsystem is never a hardware fault. Empty
`/sys/bus/pci/devices`, no `mmcblk0`, no `wlan0` and no `/dev/input` all at once
means the wrong kernel, and a sub-second failure timestamp means a startup race
or a wrong artifact — not a power rail.

## 6. Build a kernel

**The daily line is Wallace 7.3 (2026-11-08).** Build it with `scripts/t6040-kbuild-aurora.sh` (`AURORA_PROFILE=daily`
for the daily, `REF=` for the branch):
- It runs `git clean -x` before every build: reused build dirs gave different Images on the Mac and BUILDHOST.
- It pins `KBUILD_BUILD_VERSION`, which defaults to 1. An unpinned build mixes `#` and `#N` UTS strings, so two
  builds never twin.
- Twin every daily on two hosts before enrolling it. The details are in BUILD_RECIPE.
- **Build hosts (2026-12-17):** no more full kernel builds on BUILDHOST. A full Wallace 7.3 build took 43 minutes
  there on 2 vCPUs, against 4.5 minutes on the M4's macOS under Docker Desktop (2026-11-11). Build on the M1, or on
  the M4 when it runs macOS. If only the DTB changes, rebuild the DTB and repack the object; do not rebuild the
  kernel.

**Build on the M1 by default** (2026-12-17). The
podman VM has 10 CPUs and 20 GiB, and a clean build takes about 8 minutes here (12 for the very first one, which clones) against about 43 minutes on BUILDHOST's 2 vCPUs:

    scripts/t6040-m1-kbuild-aurora.sh ~/code/linux-build-out/<new-dir> <suffix> REF=<sha> AURORA_PROFILE=daily-dcp \
        KBUILD_BUILD_TIMESTAMP=<pinned>

- Attach the sparsebundle first (below). The tree is mounted read-only at `/home/user/code/linux`, the BUILDHOST path.
- `/build` is the podman volume `aurora73-build` on the VM's own disk, not virtiofs. Keep `BUILD_DIR` at its default
  `/build/aurora-wallace`, because Rust embeds the path. The wrapper runs one build at a time.
- The image is `localhost/wallace-kbuild:trixie`, built from `scripts/containers/kbuild-trixie.Containerfile`. Aurora's
  patched bindgen lives in `~/code/linux-build-out/aurora-bindgen` (the BUILDHOST build, `SHA256SUMS` checked).
- No full kernel builds on BUILDHOST (43 min there against about 8 on the M1 and 4.5 on the M4). The second host of a cross-host twin is the M4's macOS when it is running, otherwise run the second build on the M1 too. BUILDHOST stays fine for device-tree checks and small tool builds.

The rest of this section is the frozen 7.1 line (`scripts/t6040-kbuild.sh`).

The host Linux tree is on a case-sensitive volume. Code changes are supplied
as patches; the build uses committed kernel state plus copied T6040 DT files.

    cp scripts/t6040-kbuild.sh patches/*.patch ~/code/linux-build-out/
    podman exec -e DOCKCHANNEL=1 -e BUILD_DIR=/build/linux-keyboard \
        kbuild bash /out/t6040-kbuild.sh image

Use only switches implemented by `scripts/t6040-kbuild.sh`. Relevant profiles
include `MACSMC=1`, `WIFI=1`, `PCIE=1`, `CPUFREQ=1`, and
`SD_GL9755=1`; for NVMe, `NVME=1 NVME_IOQ_SIZE=1` plus `NVME_EXFAT=1`
(requires `NVME_IOQ_SIZE=1`). Daily images add `NO_KVM=1` (ticket 5007).
`NVME_FLUSH_TCB=1` exists but is unused (5006 refuted it). The script must
assert every required built-in symbol after `olddefconfig`.

A clone from the build VM's local mirror is much faster than from `/src`:

    podman exec -e KBUILD_CLONE_SRC=/build/linux-mirror.git … kbuild \
        bash /out/t6040-kbuild.sh image

The build stops if the mirror's branch head differs from `/src`.

Fast DT-only rebuild:

    podman exec kbuild bash -c \
      'cd /build/linux-keyboard && make ARCH=arm64 apple/<name>.dtb && cp arch/arm64/boot/dts/apple/<name>.dtb /out/'

Run two clean builds before claiming byte reproducibility.

The host Linux tree needs a mounted case-sensitive filesystem before starting the build container.

**On the M4's macOS** the `kbuild` container is Docker Desktop, not podman:
`open -a Docker`, then `export DOCKER_CONTEXT=desktop-linux` (the default
context has no daemon). Check the bind mounts before building. Use
`docker exec kbuild bash /out/run-build.sh <suffix> VAR=1 …` (5019 flag set
built in; logs to `/out/<suffix>.log`). A fresh 14-core kernel build, clone
included, takes about 3 minutes (5034); a full Wallace 7.3 build took 4.5 minutes
on the M4 (2026-11-11).

### On BUILDHOST (no full kernel builds since 2026-12-17)

Since 2026-12-17 BUILDHOST does no full kernel builds (43 minutes on its 2 vCPUs). The notes below remain for
DTB checks and for reproducing older builds.

BUILDHOST (Azure aarch64, 2 vCPU, 16 GB) builds natively in rootless podman:
image `localhost/wallace-kbuild:bookworm` = `debian:bookworm` + the kbuild deps (gcc
12.2.0-14+deb12u1, the Mac container's toolchain). Wrapper:

    scripts/t6040-buildhost-kbuild.sh <out-dir> <build-name> FLAG=1 ... NPROC=2 [-- image]

- `/src` is a detached kernel worktree with the required T6040 DT files (override with `SRC=`).
- `<out-dir>` is `/out`: put `t6040-kbuild.sh`, `patches/*` (directories too) and `dts/*` there first.
- `/build` is on ephemeral NVMe: fast, kept between runs, lost on
  VM deallocate. Keep artifacts in `~/code/linux-build-out/`.
- The shell profile exports `DOCKER_CONFIG` to a missing path, which makes podman refuse to run; the
  wrapper unsets it. Run `unset DOCKER_CONFIG` before calling podman by hand.
- The trixie image (Aurora 7.3 builds) needs `--security-opt seccomp=scripts/containers/seccomp-podman344-fchmodat2.json`:
  podman 3.4.4's default profile lacks `fchmodat2`, which glibc 2.41 tar calls when extracting a symlink, so
  `kernel/kheaders_data.tar.xz` (IKHEADERS) fails with "Cannot change mode ... Operation not permitted". The
  profile is the stock `/usr/share/containers/seccomp.json` plus that one syscall; the wrapper always passes it.
- A cold kernel build takes a while on 2 vCPUs; run it in the background.
- Twins: keep the Aurora build in `/build/aurora-wallace` (the script default). Rust embeds the absolute build path,
  so another `BUILD_DIR` gives a different Image with the same config and DTBs (w3 run 1, 2026-11-09).
- Never replace `<out-dir>/t6040-kbuild.sh` while a build runs: bash reads the script as it goes, and a
  copy mid-run broke the rwfiesb build at its last lines (2026-11-02). Use a fresh out-dir instead.
- Objects still reach the M4 by CJ's copy and 1TR enrollment; BUILDHOST has no rig.

## 7. Build and verify a raw object

    python3 scripts/t6040-build-raw-object.py \
      --m1n1 <m1n1.bin> --kernel <Image.xz> --dtb <board.dtb> \
      --initramfs <initramfs.cpio.xz> --bootargs '<args>' <out.bin>

    python3 scripts/t6040-raw-object-verify.py --strict \
      --m1n1 <m1n1.bin> --kernel <Image.xz> --dtb <board.dtb> \
      --initramfs <initramfs.cpio.xz> --expect-bootargs '<args>' <out.bin>

If you pass an *uncompressed* `Image`, the packer compresses it internally and
the verifier will then fail on the kernel hash — it is comparing your raw file
against a compressed member. Use `--kernel-output` to save the exact member the
packer embedded and verify against that:

    python3 scripts/t6040-build-raw-object.py --kernel $OUT/Image \
      --kernel-output $OUT/<name>.kernel.gz … <out.bin>
    python3 scripts/t6040-raw-object-verify.py --strict \
      --kernel $OUT/<name>.kernel.gz … <out.bin>

Choose the m1n1 deliberately: an object built with a **window-free** m1n1 boots
straight through, while an always-proxy build waits for a host. Check with
`strings -a <m1n1.bin> | grep -c 'Waiting for proxy connection'` — `0` means
window-free. Confirm the check itself works by also matching a control string
such as `Boot policy: sip0`, or a false `0` will read as good news.

Put `console=tty0` **last** in the bootargs. Every `console=` receives printk,
but the last becomes `/dev/console`, which is what init's shell reads; with
`ttydc0` last the panel shows a shell that ignores the keyboard.

Required properties:

- total object size is a multiple of 16 KiB;
- entry point remains `0x800`;
- XZ members are one stream, one block, CRC32, and no BCJ;
- expanded initramfs stays below 128 MiB unless a separately reviewed policy
  change says otherwise;
- the ticket pins every member and bootarg hash;
- `maxcpus>1` only with an m1n1 carrying the 5015 variant B reservation and with `idle=nop`; the preflight
  checks both (B markers `SMP-RO CTRR area` + `TrustCache` in `--m1n1`/`--object`) and parses the exact
  `maxcpus=` value. Such an object cannot kexec (spin-table CPUs, no `cpu_die`).

To change only the bootargs of an existing object (e.g. 5034 -> 5034-smp), split and rebuild it with
`scripts/t6040-rebootargs-object.py <object> --dtb <its dtb> --initramfs <its initramfs> --outdir <dir>
--bootargs '<args>'`; run it once with the object's own bootargs first and require a byte-identical result.

Create compatible XZ:

    xz -9e --check=crc32 -T1 < in > out.xz
    xz -lvv out.xz

## 8. Build userspace

Proven RAM-root builders:

    bash scripts/t6040-build-alpine-b0.sh
    DEST=~/code/linux-build-out/initramfs-dwm.cpio.xz \
      bash scripts/t6040-build-alpine-dwm.sh

The persistent root uses `scripts/t6040-sdroot-init`. Its filesystems are
currently dirty; do not mount them read/write outside approved ticket 215.
Build the pinned repair and hardened images with:

    scripts/t6040-build-sdroot-fsck-initramfs.sh
    REGDB_PACKAGE=/path/to/wireless-regdb-2026.09.03-1-any.pkg.tar.xz \
      scripts/t6040-build-sdroot-initramfs.sh

Use the package from the Arch build cache matching `scripts/t6040-arch-root.lock`.
The initramfs builder checks its package hash and both file hashes against
`scripts/t6040-regdb.sha256`; a package refresh requires updating the pair manifest too.

Ticket 215 must pass before ticket 216 applies `scripts/t6040-sdroot-apply`.

The NVMe daily root (5005) uses `scripts/t6040-build-nvmeroot-image.sh` (the
16 GiB ext4 root image), `scripts/t6040-build-nvme-root-install-initramfs.sh`
(the one-shot installer), and `scripts/t6040-gen-nvmeroot-init.py`, which
generates `scripts/t6040-nvmeroot-init` from the sdroot init plus the NVMe p3
pins and write-through by default. See [the cache-mode rule](BUILD_RECIPE.md#7-internal-ssd-readwrite-requires-a-verified-cache-mode-and-clean-shutdown)
for reviewed write-back objects and the evidence limit.
Normal reboot and poweroff must resolve to `t6040-sdroot-powerctl`; direct
BusyBox reboot bypasses the clean loop/exFAT teardown.

### Distro roots, home image, QEMU boot-chain test (Mac side, tickets 5048)

All on the Mac, nothing here touches the rig or the lease. Details are in each
script's header.

`build-root`, `place-arch-root`, `make-home-image` and `test-nvmeroot-qemu` all boot
`~/vm/wallace-root.qcow2` (`HELPER`, `snapshot=on`) as their helper root, so never
delete it when freeing disk space. To recreate it, run `qemu-img convert` from
`/Volumes/linux/wallace-root.img` (the refresh in `~/vm/README.md`). A stock copy is
enough: the jobs install their own tools (`apk add`).

    scripts/t6040-build-root.sh <arch|fedora|chimera>   # -> ~/vm/wallace-root-<distro>.qcow2
    UPDATE=1 scripts/t6040-build-root.sh arch            # refresh pins, rewrites scripts/t6040-arch-root.lock

Builds are pinned by default: a rebuild installs the locked set from
`~/vm/arch-cache.qcow2` and fails on any difference. `UPDATE=1` moves to today's
versions. Put the exact tested image on the M4, or a pinned rebuild of it, never a
fresh rolling build. Never attach two roots to one VM (same ext4 UUID).

    scripts/t6040-place-arch-root.sh

On the M4, writes `/Volumes/linux/wallace-root-arch.img` from the qcow2 and copies
the live Alpine root's SSH host keys into it (secrets, never into git); prints
size, sha256 and key fingerprints. The live Alpine image is attached read-only.
Allow space for a full staged image on the verified `linux` partition. **It overwrites
`wallace-root-arch.img` (`mv -f`) and keeps no copy:** rename the current root to
`wallace-root-arch.<sha8>.img` from macOS first, and keep any older root that a
staged boot object still selects. `DST_NAME=<name>.img` places under a new name and
never replaces a file. The Aurora Mesa packages must sit in
`~/code/linux-build-out/pkg/mesa-aurora/` (or `mesa-aurora-edge/` when building with
`MESA=aurora-edge` for the Mesa 27 / Vulkan 1.4 edge root) under their exact names: exFAT
cannot store the epoch `:`, so the copies on `/Volumes/linux` cannot be the build input.
Optional audio/video userland packages (`AV=1`; speakers and camera, neither enabled by default)
are built via `scripts/pkg/av/build.sh`.

    scripts/t6040-make-home-image.sh                                      # ~/vm/wallace-home.qcow2
    DEST=/Volumes/linux/wallace-home.img scripts/t6040-make-home-image.sh   # cutover, raw on exFAT

Copies the live `/root` into `wallace-home.img` (rsync --delete, so an exact copy).
Re-run right before cutover with Linux on the M4 shut down.
Use `wallace-home.img` for raw placement on `linux`, or a qcow2 in `~/vm`. Allow room for the staged replacement.

    scripts/t6040-test-nvmeroot-qemu.sh             # Arch root, cases: poweroff reboot
    TESTROOT=alpine scripts/t6040-test-nvmeroot-qemu.sh   # BusyBox path, no wallace.root=

End-to-end boot chain (Wallace kernel, QEMU init variant, repo shutdown program):
checks `/` and `/root` came from the images, shuts down, then checks the exFAT
is clean and both ext4 images pass `e2fsck -fn`. Writes only under `~/vm/nvmetest`.

    scripts/t6040-distro-bakeoff.sh ~/vm/wallace-root-arch.qcow2 arch

Boots one root headless on the Wallace kernel and prints one table row (boot to
ssh, processes, RAM, idle CPU, glibc binary). Needs `CJ-ED-SSH` in the image's
`authorized_keys`; run with nothing else busy. Results:
`historical records`.

## 9. Dual-mode debug window

An enrolled dual-mode loader waits about ten seconds for a host to open its USB
serial interface. Merely connecting the cable does not assert DTR.

Start before reboot:

    while :; do
      d=(/dev/cu.usbmodem*(N))
      [ -n "$d" ] && break
      sleep 0.2
    done
    M1N1DEVICE=$d ~/code/m1n1/venv/bin/python \
      ~/code/m1n1/proxyclient/tools/shell.py

The m1n1 USB gadget and DebugUSB/KIS are mutually exclusive. Use
`/dev/cu.usbmodem*` for the dual-mode window and `/tmp/m1n1` for KIS.

## 10. Enrollment

Enrollment is maintainer-only from 1TR and requires a separately approved,
allowlisted object. `m1n1` is the only boot volume (CJ, 2026-10-30). Verify it:

    diskutil info /Volumes/m1n1 | grep -E 'Volume Name|Volume UUID'

Expected dedicated volume UUID:

    00000000-0000-4000-8000-000000000008

Hash-gated wrapper (the target is mandatory; each volume has its own allowlist):

    TARGET=/Volumes/m1n1 bash scripts/t6040-enroll-guard.sh <object.bin>

It prints the command and runs only with its explicit confirmation option.
Enrolling a standalone object (5014, 5019) on `m1n1` replaces the DebugUSB
rollback loader. The rig dev loop is gone until the rollback object below is
enrolled again.

`/Volumes/wallace` is not a boot volume. It is the old name of the 170 GiB
exFAT `linux` partition (`disk0s3` in macOS, `nvme0n1p3` in Linux), now
mounted as `/Volumes/linux`. That partition holds the objects and
`wallace-root.img`, and 1TR must never repair or write it. The separate APFS
`wallace` volume in the 5014 plan
(`historical records`) is not the current
setup.

The guard accepts only `TARGET=/Volumes/m1n1`. See
[LINUX_PARTITION_README.txt](LINUX_PARTITION_README.txt) for the staged objects
and commands. Check the current allowlist before any 1TR step.

Rollback object:

    rollback-m1n1-1394c345.bin

Do not copy an enrollment command from an old result document; use the current
allowlist and verify the post-copy SHA-256.

## 11. Inspect the running machine

    cat /proc/cmdline
    dmesg
    cat /proc/partitions
    findmnt
    cat /proc/mtd
    dd if=/dev/mtd0 bs=1k count=16 2>/dev/null | strings
    cat /var/log/xorg-startx.log
    pgrep -a Xorg
    ls -l /dev/input
    sudo python3 t6040-nvme-smart.py   # NVMe SMART (LID 2) read: unsafe_shutdowns, power_cycles, errors, temperature

Per-core power state over the proxy (read only, addresses from the live ADT): `M1N1DEVICE=/tmp/m1n1
venv/bin/python scripts/t6040-cpu-power-status.py --out <json> [--samples N] [--dry-run]` reads RVBAR and the core
status (`cpu-impl-reg + 0x0/+0x100`) and the PMGR PS register of every core. Run `--dry-run` first: it prints the
addresses and reads nothing.

For graphical or early-console failures, preserve a panel photograph when the
ticket requires it. ttydc0 availability depends on the candidate driver and
boot stage; it is not a substitute for the panel in every experiment.

## 12. On the machine itself (standalone M4)

On the exFAT `linux` partition:

    export WALLACE_ROOT=<repo-path>
    cat /sys/block/nvme0n1/queue/write_cache       # must say: write through
    reboot                                         # clean path; never busybox reboot or reboot -f

Read-only inspection that needs no rig action:

    cat /sys/devices/system/cpu/possible /sys/devices/system/cpu/online
    cat /proc/iomem; ls /proc/device-tree/reserved-memory
    cp /sys/firmware/fdt /tmp/fdt                  # /memreserve/ entries are in the header
    zcat /proc/config.gz | grep CONFIG_
    ls /sys/fs/pstore                              # previous kernel's log; may be empty after a reboot (DRAM scrubbed 2026-07-30), kept across kexec

Tracing on the 5019 kernel (remove probes afterwards):

    cd /sys/kernel/tracing
    echo 'p:probe1 do_sys_openat2' >> kprobe_events; echo 1 > events/kprobes/probe1/enable
    echo 0 > events/kprobes/probe1/enable; echo '-:probe1' >> kprobe_events

For a DT-only variant, use `STOP_AFTER_DTB=1`, then replace the DTB in the object
with `scripts/t6040-rebootargs-object.py --replace-dtb`.

Python 3 is now on the M4 itself (`/usr/bin/python3` 3.14, with `capstone` and `construct`; the m1n1 proxyclient
deps are in `/root/.venvs/m1n1`), so the Python scripts no longer need the bookworm chroot; gcc and Rust for m1n1 still
live there. Big checkouts and build trees go on the **ext4 root, not `/mnt/sd`** (the exFAT partition has 128 KiB
clusters: a 1.8 GB kernel tree became 14 GB there, and it also hit case collisions). The Asahi kernel (`asahi` branch, depth 1)
and Apple XNU are at `/root/code/asahi-linux` and `/root/code/xnu`; watch the root's free space (`df -h /`, about 10 GB free on
2026-11-01).

Before any reboot, `grep wallace-kbuild /proc/mounts` must print nothing: unmount the build chroot’s binds
(`mnt/sd`, `mnt/chk`, `src`, `out`, `dev`, `proc`, `etc/resolv.conf`, then `build`), newest first. A leftover
bind of `/mnt/sd` is a possible reason the final `umount /sd` did not complete (5020 addendum).

**Growing the root image** (only after an object with the relaxed size gate, ticket 5033, is enrolled and has booted
cleanly a few times; older Linux objects cannot boot a grown image, only the DebugUSB rollback m1n1 can):

    apk add e2fsprogs e2fsprogs-extra            # resize2fs is in -extra
    losetup -a                                    # confirm the root loop is /dev/loop0 on /sd/wallace-root.img
    df -h / /mnt/sd                               # exFAT needs the free space
    cp /mnt/sd/wallace-root.img /mnt/sd/wallace-root.img.bak-before-grow   # optional safety copy, 16 GiB
    truncate -s 64G /mnt/sd/wallace-root.img      # example: whole MiB, at most 128 GiB (ROOT_MAX_BYTES)
    losetup -c /dev/loop0                         # make the loop device see the new size
    resize2fs /dev/loop0                          # online grow of the mounted ext4
    df -h /

Nothing under `/var/lib/wallace-kbuild` may be mounted when you next reboot.

Warm-reboot crash-log check (5020): `scripts/t6040-onboard-pstore-reboot.sh`,
then the same script with `check` after the reboot. The root filesystem is
16 GB: never fetch full kernel history onto it; use a depth-1 fetch into tmpfs.

## Shell notes

| Problem | Correct form |
|---|---|
| zsh errors on an unmatched USB glob | `/dev/cu.usbmodem*(N)` |
| serial open waits for carrier | use `/dev/cu.*`, not `/dev/tty.*` |
| environment assignment was separated by semicolons | put assignments on the same command |
| 1TR has no sudo | run the command directly |

## Source refresh and tracing boundary

Use the current ticket and NEXT_STEPS.md to select a run.
Ticket 6002 is complete and its LC1 follow-on 6004 is archived. The October
review records that historical work.
Reconfirm the fixture and boot-volume firmware before a run.

Use matched host proxyclient/target revisions, retain the enrolled rollback,
and include the chainload signature repair when refreshing m1n1. Login-screen
tracing can be useful despite post-login hangs; AMCC suppression is not a
validated cache fix. No commands from IRC supersede the lease, exact review,
or SPMI/SMC scope.
