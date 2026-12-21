#!/usr/bin/env bash
# Build a candidate root for the Wallace distro bake-off (CJ, 2026-11-06): Fedora,
# Arch or Chimera, on the Mac. Replaces t6040-build-arch-root.sh (2026-11-06). A
# throwaway QEMU (bundle kernel + the Alpine VM copy, snapshot=on) runs the guest
# half scripts/t6040-build-root.<distro>.guest.sh against an empty target disk.
# Every image gets the Wallace root UUID, so never attach two to one VM.
#
# Optional self-pinning per distro: a cache disk ~/vm/<distro>-cache.qcow2 and a
# lock scripts/t6040-<distro>-root.lock. A guest that pins prints ==LOCK-BEGIN/END
# in update mode; a guest that doesn't is always "update".
#
#   scripts/t6040-build-root.sh fedora            # -> ~/vm/wallace-root-fedora.qcow2
#   UPDATE=1 scripts/t6040-build-root.sh arch
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
DISTRO=${1:?usage: t6040-build-root.sh fedora|arch|chimera}
GUEST=$ROOT/scripts/t6040-build-root.$DISTRO.guest.sh
[ -f "$GUEST" ] || { echo "no guest script $GUEST" >&2; exit 1; }
DEST=${DEST:-$HOME/vm/wallace-root-$DISTRO.qcow2}
SIZE=${SIZE:-16G}
HELPER=${HELPER:-$HOME/vm/wallace-root.qcow2}           # Alpine copy, opened snapshot=on
BUNDLE=${BUNDLE:-/Volumes/linux/wallace-bundle-2g-rwfi}  # Wallace kernel (16K pages)
CACHE=${CACHE:-$HOME/vm/$DISTRO-cache.qcow2}             # tarball + package cache, kept across builds
LOCK=$ROOT/scripts/t6040-$DISTRO-root.lock
UPDATE=${UPDATE:-0}
WORK=$(mktemp -d "${TMPDIR:-/tmp}/wallace-arch.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

[ ! -e "$DEST" ] || { echo "refusing to overwrite $DEST" >&2; exit 1; }
[ -f "$HELPER" ] || { echo "missing helper disk $HELPER" >&2; exit 1; }
if pgrep -f "$(basename "$HELPER")" >/dev/null; then
    echo "a QEMU is using $HELPER; stop it first" >&2; exit 1
fi

gunzip -c "$BUNDLE/Image.gz" > "$WORK/Image"
cp "$GUEST" "$WORK/build.sh"
# The Apple WiFi/BT firmware manifest (sha256 per file); guests copy the files from the helper root. The camera
# setfile line is not the helper root's: AV=1 below sends that file and its line separately.
grep -v ' apple/isp_2224_01XX\.dat$' "$ROOT/scripts/t6040-apple-firmware.sha256" > "$WORK/apple-firmware.sha256"
cp "$ROOT/scripts/t6040-regdb-package.sh" "$ROOT/scripts/t6040-regdb.sha256" "$WORK/"
XFER="build.sh apple-firmware.sha256 t6040-regdb-package.sh t6040-regdb.sha256"
# Wallace desktop files installed by the Arch root; harmless for the others.
cp "$ROOT/scripts/t6040-sdroot-startx" "$WORK/t6040-startx"
cp "$ROOT/scripts/t6040-crash-kernel.start" "$WORK/wallace-crash.start"   # crash-kernel loader (5070)
cp "$ROOT/scripts/t6040-m1n1-log.start" "$WORK/wallace-m1n1-log.start"
# Desktop layer config (5051 and follow-ons) and the root preflight the guest runs at the end.
cp -R "$ROOT/scripts/arch-desktop" "$WORK/arch-desktop"
cp "$ROOT/scripts/t6040-image-preflight.sh" "$WORK/t6040-image-preflight.sh"
XFER="$XFER t6040-startx wallace-crash.start wallace-m1n1-log.start arch-desktop t6040-image-preflight.sh"
if [ "$UPDATE" = 1 ]; then
    echo "UPDATE=1: newest packages"
elif [ -f "$LOCK" ]; then
    [ -f "$CACHE" ] || { echo "pinned rebuild needs the cache disk $CACHE" >&2; exit 1; }
    cp "$LOCK" "$WORK/arch-root.lock"; XFER="$XFER arch-root.lock"
else
    UPDATE=1
fi
# G16 Mesa packages (5049) for a MESA=aurora guest; the guest checks their sha256. ~9 MB.
MESA_AURORA_DIR=${MESA_AURORA_DIR:-$HOME/code/linux-build-out/pkg/mesa-aurora}
if ls "$MESA_AURORA_DIR"/*.pkg.tar.xz >/dev/null 2>&1; then
    mkdir -p "$WORK/mesa-aurora"; cp "$MESA_AURORA_DIR"/*.pkg.tar.xz "$WORK/mesa-aurora/"; XFER="$XFER mesa-aurora"
fi
# MESA=aurora-edge (2026-12-18): the edge Mesa (aurora-wip 39a87856: mesa + vulkan-aurora) instead of the
# guest's default. Only then is the mode file and the edge package dir sent, so a default build's transfer disk
# is unchanged.
if [ -n "${MESA:-}" ]; then
    [ "$MESA" = aurora-edge ] || { echo "MESA=$MESA: the host only overrides to aurora-edge" >&2; exit 1; }
    MESA_EDGE_DIR=${MESA_EDGE_DIR:-$HOME/code/linux-build-out/pkg/mesa-aurora-edge}
    ls "$MESA_EDGE_DIR"/*.pkg.tar.xz >/dev/null 2>&1 || { echo "no packages in $MESA_EDGE_DIR" >&2; exit 1; }
    mkdir -p "$WORK/mesa-aurora-edge"; cp "$MESA_EDGE_DIR"/*.pkg.tar.xz "$WORK/mesa-aurora-edge/"
    echo "$MESA" > "$WORK/mesa.mode"; XFER="$XFER mesa-aurora-edge mesa.mode"
fi
# triforce-lv2 (+ its lv2 dependency) for a MIC_DSP=1 guest (5057); the guest checks their sha256.
TRIFORCE_DIR=${TRIFORCE_DIR:-$HOME/code/linux-build-out/pkg/triforce-lv2}
if ls "$TRIFORCE_DIR"/*.pkg.tar.* >/dev/null 2>&1; then
    mkdir -p "$WORK/triforce-lv2"; cp "$TRIFORCE_DIR"/*.pkg.tar.* "$WORK/triforce-lv2/"; XFER="$XFER triforce-lv2"
fi
# AV=1 (2026-12-21): speakers and camera userland. Sends the
# pinned packages (Aurora PipeWire, speakerguardd v2, aurora-speaker-upgrade, aurora-audio, UCM, lzfse,
# python-cryptography and its two repo dependencies; the guest checks every sha256) and the ISP setfile, which
# is Apple data and never enters a repo: supply your own copy from your Mac's macOS. Without AV nothing is sent.
if [ -n "${AV:-}" ]; then
    [ "$AV" = 1 ] || { echo "AV=$AV: want 1 (or unset)" >&2; exit 1; }
    AV_DIR=${AV_DIR:-$HOME/code/linux-build-out/pkg/av/ship}
    ISP_SETFILE=${ISP_SETFILE:?AV=1 needs ISP_SETFILE=<your own copy of the camera setfile>}
    ls "$AV_DIR"/*.pkg.tar.* >/dev/null 2>&1 || { echo "no packages in $AV_DIR" >&2; exit 1; }
    mkdir -p "$WORK/av"; cp "$AV_DIR"/*.pkg.tar.* "$WORK/av/"
    grep ' apple/isp_2224_01XX\.dat$' "$ROOT/scripts/t6040-apple-firmware.sha256" > "$WORK/av/isp.sha256"
    cp "$ISP_SETFILE" "$WORK/av/isp_2224_01XX.dat"
    [ "$(shasum -a 256 "$WORK/av/isp_2224_01XX.dat" | cut -d' ' -f1)" = "$(cut -d' ' -f1 "$WORK/av/isp.sha256")" ] ||
        { echo "$ISP_SETFILE does not match the manifest's apple/isp_2224_01XX.dat line" >&2; exit 1; }
    echo 1 > "$WORK/av.mode"; XFER="$XFER av av.mode"
fi
mkfile -n 32m "$WORK/xfer.raw"
(cd "$WORK" && COPYFILE_DISABLE=1 tar cf - $XFER) | dd of="$WORK/xfer.raw" conv=notrunc 2>/dev/null
[ -f "$CACHE" ] || qemu-img create -q -f qcow2 "$CACHE" 8G
qemu-img create -q -f qcow2 "$DEST" "$SIZE"

# vda = Alpine helper (snapshot), vdb = target, vdc = guest script (+ lock) as a tar, vdd = cache.
LOG=${LOG:-$WORK/build.log}
echo "building $DEST; guest log: $LOG"
( sleep 6
  # / is still read-only here; unpack the guest script into a tmpfs.
  printf '%s\n' 'mount -t proc proc /proc; mount -t tmpfs tmpfs /media && cd /media && tar xf /dev/vdc && sh /media/build.sh; echo "BUILD_EXIT=$?"; sync; echo o > /proc/sysrq-trigger'
  while [ ! -e "$WORK/done" ]; do sleep 2; done ) 2>/dev/null |
qemu-system-aarch64 -M virt,gic-version=3 -accel hvf -cpu host -smp 6 -m 6G -nographic -no-reboot \
    -kernel "$WORK/Image" \
    -drive "file=$HELPER,if=virtio,format=qcow2,snapshot=on" \
    -drive "file=$DEST,if=virtio,format=qcow2" \
    -drive "file=$WORK/xfer.raw,if=virtio,format=raw" \
    -drive "file=$CACHE,if=virtio,format=qcow2" \
    -nic user,model=virtio-net-pci \
    -append "console=ttyAMA0 root=/dev/vda ro rootfstype=ext4 init=/bin/sh" \
    -monitor none > "$LOG" 2>&1 &
QPID=$!
while kill -0 "$QPID" 2>/dev/null; do
    grep -q 'reboot: Power down' "$LOG" && break
    sleep 10
done
sleep 2; kill "$QPID" 2>/dev/null || true; touch "$WORK/done"
tr -d '\r' < "$LOG" | grep -a -E '^(==|BUILD_EXIT)' | tail -40
grep -aq 'BUILD_EXIT=0' "$LOG" || { echo "guest build failed; see $LOG" >&2; cp "$LOG" "$DEST.log"; exit 1; }
cp "$LOG" "$DEST.log"
if [ "$UPDATE" = 1 ]; then
    tr -d '\r' < "$LOG" | sed -n '/^==LOCK-BEGIN$/,/^==LOCK-END$/p' | sed '1d;$d' > "$WORK/lock.new"
    if grep -q '^tarball ' "$WORK/lock.new"; then
    { echo "# $DISTRO root pin, written by t6040-build-root.sh UPDATE=1 on $(date +%F)."
      echo "# tarball <name> <sha256>; pkg <name> <version> <sha256 of the cached file, - = from the tarball>"
      cat "$WORK/lock.new"; } > "$LOCK"
    echo "wrote $LOCK ($(grep -c '^pkg ' "$LOCK") packages)"
    fi
fi
qemu-img info "$DEST" | grep -E 'virtual size|disk size'
