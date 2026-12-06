#!/usr/bin/env bash
# Create or re-sync wallace-home.img: the live root's /root copied into its own
# ext4 image (ticket 5048, CJ 2026-11-06), so personal files survive root rebuilds
# and the Alpine -> Arch switch. Mac side; a throwaway QEMU does the work.
#
# The live root image is attached READ-ONLY (it lives on the exFAT boot partition,
# which can't lock files, hence locking=off). Re-running rsyncs with --delete, so
# the home image ends up an exact copy of the live /root at that moment. Run it
# once more right before cutover, with Linux on the M4 shut down.
#
#   scripts/t6040-make-home-image.sh                                  # ~/vm/wallace-home.qcow2
#   DEST=/Volumes/linux/wallace-home.img scripts/t6040-make-home-image.sh   # cutover: raw on the exFAT
#
# MERGE=1 (CJ, 2026-11-07, before Alpine also mounts the home image): bring the live /root's newer
# files INTO an existing home image without --delete; a file newer on the home side (changed under
# Arch) is kept (rsync --update). DRY=1 only lists: what would copy, and the files changed on BOTH
# sides since the home image was made (superblock creation time), which --update would settle
# by mtime alone. Settle those before the real run.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
source "$ROOT/scripts/t6040-placement-guard.sh"
SRC=${SRC:-/Volumes/linux/wallace-root.img}
DEST=${DEST:-$HOME/vm/wallace-home.qcow2}
SIZE=${SIZE:-32G}
MERGE=${MERGE:-0}; DRY=${DRY:-0}; KEEP=${KEEP:-.alpine-root-merge-$(date +%Y%m%d)}
if [ "$MERGE" = 1 ]; then RSYNC_MODE="--update"; [ "$DRY" = 1 ] && RSYNC_MODE="--update -n -i"
else RSYNC_MODE="--delete"; fi
HELPER=${HELPER:-$HOME/vm/wallace-root.qcow2}           # Alpine copy, opened snapshot=on
BUNDLE=${BUNDLE:-/Volumes/linux/wallace-bundle-2g-rwfi}
HOME_UUID=00000000-0000-4000-8000-000000000004
WORK=$(mktemp -d "${TMPDIR:-/tmp}/wallace-home.XXXXXX")
STAGE=
trap 'rm -rf "$WORK"; [ -z "$STAGE" ] || rm -f "$STAGE"' EXIT

[ "$MERGE" = 0 ] || [ "$MERGE" = 1 ] || { echo "invalid MERGE" >&2; exit 1; }
[ "$DRY" = 0 ] || [ "$DRY" = 1 ] || { echo "invalid DRY" >&2; exit 1; }
[ "$DRY" = 0 ] || [ "$MERGE" = 1 ] || { echo "DRY requires MERGE=1" >&2; exit 1; }
case "$KEEP" in *[!A-Za-z0-9._-]*|''|.|..) echo "invalid KEEP" >&2; exit 1 ;; esac
[ -f "$SRC" ] && [ -f "$HELPER" ] || { echo "missing $SRC or $HELPER" >&2; exit 1; }
pgrep -f qemu-system >/dev/null && { echo "stop the running VMs first" >&2; exit 1; }
DIR=$(cd "$(dirname "$DEST")" && pwd -P)
case "$DEST" in *.qcow2) FMT=qcow2 ;; *) FMT=raw ;; esac
if [ "$FMT" = raw ]; then
    [ "$(basename "$DEST")" = wallace-home.img ] || { echo "refusing: raw destination must be wallace-home.img" >&2; exit 1; }
    placement_guard "$DIR"
else
    [ "$DIR" = "$(cd "$HOME" && pwd -P)/vm" ] || { echo "refusing: qcow2 destination must be in ~/vm, not a symlink" >&2; exit 1; }
fi
[ ! -L "$DEST" ] && { [ ! -e "$DEST" ] || [ -f "$DEST" ]; } || { echo "refusing: invalid destination $DEST" >&2; exit 1; }
if [ -e "$DEST" ]; then
    [ ! "$DEST" -ef "$SRC" ] && [ ! "$DEST" -ef "$HELPER" ] || { echo "refusing: destination is a source image" >&2; exit 1; }
    NEW=0
else
    [ "$MERGE" = 0 ] && [ "$DRY" = 0 ] || { echo "MERGE/DRY needs an existing home image" >&2; exit 1; }
    NEW=1
fi
if [ "$DRY" = 1 ]; then
    IMAGE=$DEST
else
    if [ "$NEW" = 0 ]; then
        bytes=$(qemu-img measure --output=json -O "$FMT" "$DEST" | python3 -c 'import json,sys; print(json.load(sys.stdin)["fully-allocated"])')
        existing_bytes=$(stat -f %z "$DEST")
        [ "$bytes" -ge "$existing_bytes" ] || bytes=$existing_bytes
    else
        bytes=$(qemu-img measure --output=json -O "$FMT" --size "$SIZE" | python3 -c 'import json,sys; print(json.load(sys.stdin)["fully-allocated"])')
    fi
    placement_space "$DIR" "$bytes"
    STAGE=$(mktemp "$DIR/.wallace-home.XXXXXX")
    if [ "$NEW" = 0 ]; then cp -p "$DEST" "$STAGE"; else qemu-img create -q -f "$FMT" "$STAGE" "$SIZE"; fi
    IMAGE=$STAGE
fi
gunzip -c "$BUNDLE/Image.gz" > "$WORK/Image"

cat > "$WORK/home.sh" <<EOS
set -eu
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
mount -t sysfs sys /sys 2>/dev/null || true
mount -t tmpfs tmpfs /run; mount -t tmpfs tmpfs /tmp; mount -o remount,rw /
ip link set eth0 up; udhcpc -i eth0 -q -n >/dev/null
apk add -q e2fsprogs rsync
echo "== source fs: \$(dumpe2fs -h /dev/vdb 2>/dev/null | grep '^Filesystem state' | tr -s ' ')"
# Not blkid: busybox blkid ignores -s/-o, so the old check never matched and a re-run reformatted the image.
if [ "\$(tune2fs -l /dev/vdc 2>/dev/null | sed -n 's/^Filesystem UUID: *//p')" != $HOME_UUID ]; then
    [ $NEW = 1 ] && [ $MERGE = 0 ] && [ $DRY = 0 ] || { echo "== existing home image has the wrong UUID"; exit 1; }
    echo "== formatting /dev/vdc as wallace-home"
    # No lazy init: on the M4 this is a loop over exFAT (no WRITE_ZEROES), so ext4's background
    # itable init logged a burst of loop1 errors on the first Arch boot (5048).
    mkfs.ext4 -q -F -L wallace-home -U $HOME_UUID -E lazy_itable_init=0,lazy_journal_init=0 /dev/vdc
fi
mkdir -p /tmp/src /tmp/home
mount -o ro,noload /dev/vdb /tmp/src
if [ $DRY = 1 ]; then mount -o ro,noload /dev/vdc /tmp/home; else mount /dev/vdc /tmp/home; fi
if [ $MERGE = 1 ]; then
    # The first sync's --delete removed lost+found, so take the mkfs time from the superblock.
    c=\$(dumpe2fs -h /dev/vdc 2>/dev/null | sed -n 's/^Filesystem created: *//p')
    touch -d "\$c" /tmp/t0   # the helper has coreutils touch
    echo "== home image made: \$c"
    (cd /tmp/src/root && find . -newer /tmp/t0 ! -type d | sort) > /tmp/alpine.chg
    (cd /tmp/home && find . -newer /tmp/t0 ! -type d | sort) > /tmp/home.chg
    echo "== changed since home mkfs: alpine \$(wc -l < /tmp/alpine.chg), home \$(wc -l < /tmp/home.chg)"
    comm -12 /tmp/alpine.chg /tmp/home.chg | while read -r f; do cmp -s "/tmp/src/root/\$f" "/tmp/home/\$f" || echo "\$f"; done > /tmp/both
    sed 's/^/== BOTH /' /tmp/both
    if [ $DRY = 1 ]; then
        rsync -aHAX --numeric-ids $RSYNC_MODE /tmp/src/root/ /tmp/home/ > /tmp/rsync.log
        grep -v '/\$' /tmp/rsync.log | sed 's/^/== COPY /' || true
    else
        # Changed on both sides: the home (Arch) copy stays live; the live root's copy is kept beside
        # it under $KEEP, nothing is lost. .zsh_history is merged (union) instead.
        while read -r f; do
            mkdir -p "/tmp/home/$KEEP/\$(dirname "\$f")"; cp -a "/tmp/src/root/\$f" "/tmp/home/$KEEP/\$f"
        done < /tmp/both
        grep -qx './.zsh_history' /tmp/both && { cat /tmp/home/.zsh_history /tmp/src/root/.zsh_history | awk '!s[\$0]++' > /tmp/zh; cat /tmp/zh > /tmp/home/.zsh_history; echo "== .zsh_history merged"; }
        echo "== kept \$(wc -l < /tmp/both) live-root copies under /root/$KEEP"
        rsync -aHAX --numeric-ids $RSYNC_MODE --stats /tmp/src/root/ /tmp/home/ > /tmp/rsync.log
        grep -E 'Number of (files|regular files transferred)|Total transferred file size' /tmp/rsync.log || true
    fi
else
rsync -aHAX --numeric-ids $RSYNC_MODE --stats /tmp/src/root/ /tmp/home/ > /tmp/rsync.log
grep -E 'Number of (files|regular files transferred)|Total transferred file size' /tmp/rsync.log || true
fi
[ $DRY = 1 ] || { chown 0:0 /tmp/home; chmod 0700 /tmp/home; }
echo "== source /root \$(du -sh /tmp/src/root | cut -f1), home image \$(du -sh /tmp/home | cut -f1), df: \$(df -h /tmp/home | tail -1 | tr -s ' ')"
sync; umount /tmp/home /tmp/src
e2fsck -fn /dev/vdc >/dev/null
echo "== e2fsck clean"
EOS
mkfile -n 8m "$WORK/xfer.raw"
(cd "$WORK" && COPYFILE_DISABLE=1 tar cf - home.sh) | dd of="$WORK/xfer.raw" conv=notrunc 2>/dev/null

LOG=$WORK/home.log
mkfifo "$WORK/input"
( sleep 6
  printf '%s\n' 'mount -t proc proc /proc; mount -t tmpfs tmpfs /media && cd /media && tar xf /dev/vdd && sh /media/home.sh; echo "HOME_EXIT=$?"; sync; echo o > /proc/sysrq-trigger'
  while [ ! -e "$WORK/done" ]; do sleep 2; done
) > "$WORK/input" &
P=$!
qemu-system-aarch64 -M virt,gic-version=3 -accel hvf -cpu host -smp 4 -m 4G -nographic -no-reboot \
    -kernel "$WORK/Image" \
    -drive "file=$HELPER,if=virtio,format=qcow2,snapshot=on" \
    -drive "driver=raw,file.driver=file,file.filename=$SRC,file.locking=off,read-only=on,if=virtio" \
    -drive "driver=$FMT,file.driver=file,file.filename=$IMAGE,file.locking=off,if=virtio$([ "$DRY" = 1 ] && echo ,read-only=on)" \
    -drive "file=$WORK/xfer.raw,if=virtio,format=raw" \
    -nic user,model=virtio-net-pci \
    -append "console=ttyAMA0 root=/dev/vda ro rootfstype=ext4 init=/bin/sh" \
    -monitor none < "$WORK/input" > "$LOG" 2>&1 &
QPID=$!
rc=0; wait "$QPID" || rc=$?
touch "$WORK/done"
wait "$P" || true
tr -d '\r' < "$LOG" | grep -a -E '^(==|HOME_EXIT|Number of|Total transferred)' || true
[ "$rc" -eq 0 ] && tr -d '\r' < "$LOG" | grep -aq '^HOME_EXIT=0$' || { cat "$LOG" >&2; echo "home image update failed" >&2; exit 1; }
if [ "$DRY" = 0 ]; then
    [ "$FMT" != raw ] || placement_guard "$DIR"
    mv -f "$STAGE" "$DEST"
    STAGE=
fi
