#!/usr/bin/env bash
# Place the built Arch root on the M4's exFAT "linux" partition (ticket 5048), from macOS on
# the M4 (the partition is /Volumes/linux there). Writes /Volumes/linux/wallace-root-arch.img
# as a raw image of ~/vm/wallace-root-arch.qcow2, then copies the live Alpine root's SSH host
# keys into it, so the Arch root presents the same host identity (the M1 pins it). The keys
# are per-machine secrets: they go only into the placed image, never into git.
#
# The live wallace-root.img is attached READ-ONLY (locking=off: exFAT can't lock). Prints
# the placed image's size, sha256 and host-key fingerprints for the record.
#
# DST_NAME=<name>.img places under another name instead and never replaces a file: it refuses an
# existing destination before the convert and again at the final no-clobber rename.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
source "$ROOT/scripts/t6040-placement-guard.sh"
L=${L:-/Volumes/linux}
SRC=${SRC:-$HOME/vm/wallace-root-arch.qcow2}
DST=$L/${DST_NAME:-wallace-root-arch.img}
LIVE=$L/wallace-root.img
HELPER=${HELPER:-$HOME/vm/wallace-root.qcow2}
BUNDLE=${BUNDLE:-$L/wallace-bundle-2g-rwfi}
W=$(mktemp -d "${TMPDIR:-/tmp}/place.XXXXXX")
STAGE=
trap 'rm -rf "$W"; [ -z "$STAGE" ] || rm -f "$STAGE"' EXIT

for f in "$SRC" "$HELPER" "$LIVE"; do [ -f "$f" ] || { echo "missing $f" >&2; exit 1; }; done
pgrep -f qemu-system >/dev/null && { echo "stop the running VMs first" >&2; exit 1; }

placement_guard "$L"
[ -z "${DST_NAME:-}" ] || { case "$DST_NAME" in */*|.*|*[!A-Za-z0-9._-]*) false ;; *.img) [ ! -e "$DST" ] && [ ! -L "$DST" ] ;; *) false ;; esac; } ||
    { echo "refusing: DST_NAME=$DST_NAME must be a new plain *.img name in $L" >&2; exit 1; }
[ ! -L "$DST" ] && { [ ! -e "$DST" ] || [ -f "$DST" ]; } || { echo "refusing: invalid destination $DST" >&2; exit 1; }
bytes=$(qemu-img info --output=json "$SRC" | python3 -c 'import json,sys; print(json.load(sys.stdin)["virtual-size"])')
placement_space "$L" "$bytes"
STAGE=$(mktemp "$L/.wallace-root-arch.XXXXXX")
qemu-img convert -O raw "$SRC" "$STAGE"
qemu-img compare -f qcow2 -F raw "$SRC" "$STAGE" >/dev/null

gunzip -c "$BUNDLE/Image.gz" > "$W/Image"
cat > "$W/job.sh" <<'EOS'
set -eu
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
mount -t tmpfs tmpfs /run; mount -t tmpfs tmpfs /tmp; mount -o remount,rw /
mkdir -p /tmp/live /tmp/arch
mount -o ro,noload /dev/vdb /tmp/live
mount /dev/vdc /tmp/arch
n=0
for k in /tmp/live/etc/ssh/ssh_host_*; do
    cp -p "$k" /tmp/arch/etc/ssh/; n=$((n + 1))
done
chmod 0600 /tmp/arch/etc/ssh/ssh_host_*_key; chmod 0644 /tmp/arch/etc/ssh/ssh_host_*_key.pub
echo "== copied $n host key files"
for p in /tmp/arch/etc/ssh/ssh_host_*_key.pub; do fingerprint=$(ssh-keygen -lf "$p"); echo "== $fingerprint"; done
umount /tmp/arch /tmp/live
e2fsck -fn /dev/vdc >/dev/null
echo "== e2fsck clean"
EOS
mkfile -n 8m "$W/xfer.raw"; (cd "$W" && COPYFILE_DISABLE=1 tar cf - job.sh) | dd of="$W/xfer.raw" conv=notrunc 2>/dev/null
mkfifo "$W/input"
( sleep 6
  printf '%s\n' 'mount -t proc proc /proc; mount -t tmpfs tmpfs /media && cd /media && tar xf /dev/vdd && sh /media/job.sh; echo "JOB_EXIT=$?"; sync; echo o > /proc/sysrq-trigger'
  while [ ! -e "$W/done" ]; do sleep 2; done
) > "$W/input" &
P=$!
qemu-system-aarch64 -M virt,gic-version=3 -accel hvf -cpu host -smp 2 -m 2G -nographic -no-reboot -kernel "$W/Image" \
    -drive "file=$HELPER,if=virtio,format=qcow2,snapshot=on" \
    -drive "driver=raw,file.driver=file,file.filename=$LIVE,file.locking=off,read-only=on,if=virtio" \
    -drive "driver=raw,file.driver=file,file.filename=$STAGE,file.locking=off,if=virtio" \
    -drive "file=$W/xfer.raw,if=virtio,format=raw" \
    -append "console=ttyAMA0 root=/dev/vda ro rootfstype=ext4 init=/bin/sh" -monitor none < "$W/input" > "$W/log" 2>&1 &
Q=$!
rc=0; wait "$Q" || rc=$?
touch "$W/done"
wait "$P" || true
tr -d '\r' < "$W/log" | grep -a -E '^(==|JOB_EXIT)' || true
[ "$rc" -eq 0 ] && tr -d '\r' < "$W/log" | grep -aq '^JOB_EXIT=0$' || { echo "host-key copy or QEMU failed" >&2; exit 1; }
size=$(stat -f %z "$STAGE")
sha=$(shasum -a 256 "$STAGE" | cut -d' ' -f1)
placement_guard "$L"
if [ -n "${DST_NAME:-}" ]; then
    [ ! -e "$DST" ] && [ ! -L "$DST" ] || { echo "refusing: $DST appeared during the copy" >&2; exit 1; }
    mv -n "$STAGE" "$DST"
    [ ! -e "$STAGE" ] || { echo "rename to $DST did not happen" >&2; exit 1; }
else
    mv -f "$STAGE" "$DST"
fi
STAGE=
echo "placed $DST: $size bytes, sha256 $sha"
