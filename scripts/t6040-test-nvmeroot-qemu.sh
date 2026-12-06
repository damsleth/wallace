#!/usr/bin/env bash
# End-to-end test of the NVMe boot chain with a systemd root (ticket 5048), in QEMU on the Mac.
#
# Boots the WALLACE kernel (bundle 2g-rwfi) with the enrolled initramfs, whose /init is
# replaced by the QEMU test variant of t6040-nvmeroot-init (t6040-gen-nvmeroot-init.py
# --qemu: virtio identity check instead of the M4's NVMe pins; everything else real) and
# whose /shutdown is the repo's t6040-sdroot-shutdown. The disk is a GPT virtio disk whose
# p3 is an exFAT labelled "linux" holding wallace-root-arch.img (2 GiB copy of the Arch
# root, Wallace root UUID) and wallace-home.img (home UUID, a marker file). Each case boots
# with wallace.root=wallace-root-arch.img, checks that / and /root came from the images,
# shuts down over SSH, and then checks offline that the exFAT is clean (VolumeFlags) and
# both ext4 images pass e2fsck -fn.
#
#   scripts/t6040-test-nvmeroot-qemu.sh             # Arch (systemd) root, cases: poweroff reboot
#   scripts/t6040-test-nvmeroot-qemu.sh poweroff
#   TESTROOT=alpine scripts/t6040-test-nvmeroot-qemu.sh
#     BusyBox-init regression: today's Alpine root (the VM copy) as wallace-root.img, booted
#     with NO wallace.root= (the default name), shut down through powerctl -> ::restart.
#
# Nothing here writes outside ~/vm/nvmetest (and job temp). The bundle is read only.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
BUNDLE=${BUNDLE:-/Volumes/linux/wallace-bundle-2g-rwfi}
HELPER=${HELPER:-$HOME/vm/wallace-root.qcow2}
TESTROOT=${TESTROOT:-arch}
if [ "$TESTROOT" = alpine ]; then
    SRC=${SRC:-$HOME/vm/wallace-root.qcow2}; IMGNAME=wallace-root.img; IMGSIZE=4G; BOOTARG=; STOPCMD=
else
    SRC=${SRC:-${ARCH:-$HOME/vm/wallace-root-arch.qcow2}}; IMGNAME=wallace-root-arch.img; IMGSIZE=2G
    BOOTARG=" wallace.root=wallace-root-arch.img"; STOPCMD="systemctl "
fi
ARCH=$SRC
T=${T:-$HOME/vm/nvmetest}
PORT=${PORT:-2240}
ROOT_UUID=00000000-0000-4000-8000-000000000001
HOME_UUID=00000000-0000-4000-8000-000000000004
CASES=${*:-poweroff reboot}
mkdir -p "$T"
W=$(mktemp -d "${TMPDIR:-/tmp}/nvmetest.XXXXXX"); trap 'rm -rf "$W"' EXIT
for f in "$HELPER" "$ARCH"; do pgrep -f "file=$f" >/dev/null && { echo "a QEMU is using $f" >&2; exit 1; }; done
gunzip -c "$BUNDLE/Image.gz" > "$W/Image"

# helper_run <log> <script> [extra -drive args...]: run a shell script in the throwaway Alpine
# helper (vda, snapshot); the script arrives on the last virtio disk as a tar.
helper_run() {
    local log=$1 script=$2; shift 2
    cp "$script" "$W/job.sh"; mkfile -n 8m "$W/xfer.raw"
    (cd "$W" && COPYFILE_DISABLE=1 tar cf - job.sh) | dd of="$W/xfer.raw" conv=notrunc 2>/dev/null
    rm -f "$W/done"
    local xdev; xdev=/dev/vd$(printf "\\x$(printf %x $((98 + $# / 2)))")
    ( sleep 6
      printf '%s\n' "mount -t proc proc /proc; mount -t tmpfs tmpfs /media && cd /media && tar xf $xdev && sh /media/job.sh; echo \"JOB_EXIT=\$?\"; sync; echo o > /proc/sysrq-trigger"
      while [ ! -e "$W/done" ]; do sleep 2; done ) 2>/dev/null |
    qemu-system-aarch64 -M virt,gic-version=3 -accel hvf -cpu host -smp 4 -m 4G -nographic -no-reboot \
        -kernel "$W/Image" -drive "file=$HELPER,if=virtio,format=qcow2,snapshot=on" "$@" \
        -drive "file=$W/xfer.raw,if=virtio,format=raw" -nic user,model=virtio-net-pci \
        -append "console=ttyAMA0 root=/dev/vda ro rootfstype=ext4 init=/bin/sh" -monitor none > "$log" 2>&1 &
    local q=$!
    while kill -0 "$q" 2>/dev/null; do grep -q 'reboot: Power down' "$log" && break; sleep 3; done
    sleep 1; kill "$q" 2>/dev/null || true; touch "$W/done"
    tr -d '\r' < "$log" | grep -a -E '^(==|JOB_EXIT)'
    grep -aq 'JOB_EXIT=0' "$log"
}

# --- 1. test disk (once) -------------------------------------------------------------
DISK=$T/disk-$TESTROOT.qcow2
if [ ! -f "$DISK" ]; then
    qemu-img create -q -f qcow2 "$DISK.new" 8G
    cat > "$W/mkdisk.sh" <<EOS
set -eu
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
mount -t sysfs sys /sys 2>/dev/null || true
mount -t tmpfs tmpfs /run; mount -t tmpfs tmpfs /tmp; mount -o remount,rw /
ip link set eth0 up; udhcpc -i eth0 -q -n >/dev/null
apk add -q e2fsprogs exfatprogs sgdisk rsync
sgdisk -o -n1:0:+1M -n2:0:+1M -n3:0:0 -t3:0700 -c3:linux /dev/vdb >/dev/null
mdev -s 2>/dev/null || true; sleep 1
mkfs.exfat -L linux /dev/vdb3 >/dev/null
mkdir -p /x /arch /r /h; mount -t exfat /dev/vdb3 /x; mount -o ro,noload /dev/vdc /arch
truncate -s $IMGSIZE /x/$IMGNAME
mkfs.ext4 -q -F -L wallace-root -U $ROOT_UUID /x/$IMGNAME
mount -o loop /x/$IMGNAME /r
# /root's contents go to the home image only (it is mounted over /root at boot).
rsync -aHAX --numeric-ids --exclude='/root/*' /arch/ /r/
echo "== root copied: \$(du -sh /r | cut -f1)"
truncate -s 256M /x/wallace-home.img
mkfs.ext4 -q -F -L wallace-home -U $HOME_UUID /x/wallace-home.img
mount -o loop /x/wallace-home.img /h
rsync -aHAX --numeric-ids /arch/root/.ssh /h/   # the test needs only the keys
echo "5048 test home image" > /h/HOME-MARKER
chmod 0700 /h
umount /h /r /arch
e2fsck -fn /x/$IMGNAME >/dev/null && e2fsck -fn /x/wallace-home.img >/dev/null
umount /x
fsck.exfat -n /dev/vdb3 >/dev/null
echo "== test disk ready"
EOS
    helper_run "$T/mkdisk.log" "$W/mkdisk.sh" \
        -drive "file=$DISK.new,if=virtio,format=qcow2" \
        -drive "file=$ARCH,if=virtio,format=qcow2,snapshot=on"
    mv "$DISK.new" "$DISK"
fi

# --- 2. test initramfs ----------------------------------------------------------------
python3 "$ROOT/scripts/t6040-gen-nvmeroot-init.py" --qemu "$W/init.qemu" >/dev/null
python3 "$ROOT/scripts/t6040-initramfs-edit.py" "$BUNDLE/initramfs.cpio.gz" "$W/roundtrip.cpio.gz" >/dev/null
cmp -s "$BUNDLE/initramfs.cpio.gz" "$W/roundtrip.cpio.gz" || { echo "initramfs-edit round trip differs" >&2; exit 1; }
python3 "$ROOT/scripts/t6040-initramfs-edit.py" "$BUNDLE/initramfs.cpio.gz" "$W/test.cpio.gz" \
    --put "init=$W/init.qemu:0755" --put "shutdown=$ROOT/scripts/t6040-sdroot-shutdown:0755" >/dev/null

s() { ssh -p "$PORT" -o BatchMode=yes -o ConnectTimeout=3 -o IdentitiesOnly=yes -i "${SSH_KEY:-$HOME/.ssh/id_ed25519}" \
        -o UserKnownHostsFile="$W/kh" -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR root@127.0.0.1 "$@"; }

FAIL=0
for c in $CASES; do
    echo "## case $TESTROOT $c"
    rm -f "$T/$c.qcow2" "$W/kh"
    qemu-img create -q -f qcow2 -b "$DISK" -F qcow2 "$T/$c.qcow2"
    qemu-system-aarch64 -M virt,gic-version=3 -accel hvf -cpu host -smp 4 -m 4G -nographic -no-reboot \
        -kernel "$W/Image" -initrd "$W/test.cpio.gz" -drive "file=$T/$c.qcow2,if=virtio,format=qcow2" \
        -nic "user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:$PORT-:22" \
        -append "console=ttyAMA0$BOOTARG" \
        -serial "file:$T/$c.serial" -monitor none -display none &
    Q=$!
    up=0
    for i in $(seq 1 120); do
        grep -aq 'sdroot: STOP' "$T/$c.serial" 2>/dev/null && break
        s true 2>/dev/null && { up=1; break; }
        sleep 1
    done
    if [ "$up" != 1 ]; then
        echo "FAIL $c: no ssh; serial tail:"; tr -d '\r' < "$T/$c.serial" | grep -a 'sdroot:' | tail -15
        kill "$Q" 2>/dev/null; FAIL=1; continue
    fi
    sleep 5
    s 'echo "root=$(awk "\$2==\"/\"{print \$1}" /proc/mounts | tail -1) home=$(awk "\$2==\"/root\"{print \$1}" /proc/mounts) marker=$(cat /root/HOME-MARKER 2>/dev/null) init=$(cat /proc/1/comm) reboot=$(command -v reboot) state=$(systemctl is-system-running 2>/dev/null || rc-status -r 2>/dev/null)"' | tee "$T/$c.state"
    s "$STOPCMD$c" 2>/dev/null || true
    for i in $(seq 1 120); do kill -0 "$Q" 2>/dev/null || break; sleep 1; done
    if kill -0 "$Q" 2>/dev/null; then echo "FAIL $c: QEMU still running after 120 s"; kill "$Q"; FAIL=1; continue; fi
    tr -d '\r' < "$T/$c.serial" | grep -a -E 'sdroot(-shutdown)?:|Entering exitrd|Failed to execute shutdown' | tail -12

    cat > "$W/verify.sh" <<'EOS'
set -u
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
mount -t sysfs sys /sys 2>/dev/null || true
mount -t tmpfs tmpfs /run; mount -t tmpfs tmpfs /tmp; mount -o remount,rw /
ip link set eth0 up; udhcpc -i eth0 -q -n >/dev/null
apk add -q e2fsprogs exfatprogs
f=$(dd if=/dev/vdb3 bs=1 skip=106 count=2 2>/dev/null | od -An -tu2 | tr -d ' ')
echo "== exFAT VolumeFlags=$f (dirty bit $(( f & 2 ? 1 : 0 )))"
fsck.exfat -n /dev/vdb3 >/tmp/fsck 2>&1 && echo "== fsck.exfat -n: clean" || { echo "== fsck.exfat -n: PROBLEMS"; cat /tmp/fsck; }
mkdir -p /x; mount -t exfat -o ro /dev/vdb3 /x
for i in /x/*.img; do i=${i#/x/}
    e2fsck -fn /x/$i >/tmp/e2 2>&1 && echo "== e2fsck -fn $i: clean" || { echo "== e2fsck -fn $i: PROBLEMS"; tail -5 /tmp/e2; }
done
umount /x
EOS
    helper_run "$T/$c.verify.log" "$W/verify.sh" -drive "file=$T/$c.qcow2,if=virtio,format=qcow2" || true
    grep -aq 'cleanly unmounted' "$T/$c.serial" || { echo "FAIL $c: no 'cleanly unmounted' from the shutdown program"; FAIL=1; }
    tr -d '\r' < "$T/$c.verify.log" | grep -aq 'PROBLEMS\|dirty bit 1' && { echo "FAIL $c: filesystems not clean"; FAIL=1; }
    grep -q 'marker=5048 test home image' "$T/$c.state" || { echo "FAIL $c: /root did not come from wallace-home.img"; FAIL=1; }
done
[ "$FAIL" = 0 ] && echo "PASS: $CASES" || { echo "FAILED"; exit 1; }
