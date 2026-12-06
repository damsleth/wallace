#!/bin/sh
# Guest half of t6040-build-root.sh chimera (distro bake-off, CJ 2026-11-06). Runs as
# PID-1's shell in a throwaway Alpine (vda, snapshot) and builds a Chimera Linux root
# on vdb from the official aarch64 "full" rootfs (dinit, musl, apk3), configured to
# match the other candidates where Chimera allows: sshd (key-only root), dhcpcd,
# chrony, Norwegian console keymap, X no(mac) + lv3:alt_switch.
# Differences on purpose: no root autologin (Chimera's agetty helper has no simple
# switch for it); no busybox (t6040-nvmeroot-init requires /bin/busybox: a 5048
# gate for Chimera). Not pinned; vdd is a download cache.
set -eu
export LANG=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
TARGET=/dev/vdb
M=/mnt/root
ROOT_UUID=00000000-0000-4000-8000-000000000001
CACHEDEV=/dev/vdd
CACHE=/cache
TB_NAME=chimera-linux-aarch64-ROOTFS-20261103-full.tar.gz
TB_URL=https://repo.chimera-linux.org/live/20261103/$TB_NAME
TB_URL_LATEST=https://repo.chimera-linux.org/live/latest/$TB_NAME
TB_SHA=a15cbcae55626748dfdcb9184b5e03d14f65a042435320dde70b7d7c890ba098

say() { echo "== $*"; }

say "helper environment"
mount -t sysfs sys /sys 2>/dev/null || true
mount -t tmpfs tmpfs /run; mount -t tmpfs tmpfs /tmp
mount -o remount,rw /
ip link set lo up; ip link set eth0 up
udhcpc -i eth0 -q -n >/dev/null
apk add -q e2fsprogs libarchive-tools
say "page size $(getconf PAGESIZE)"

say "format $TARGET (ext4, label wallace-root, UUID $ROOT_UUID)"
mkfs.ext4 -q -F -L wallace-root -U "$ROOT_UUID" "$TARGET"
mkdir -p "$M"; mount "$TARGET" "$M"
# e2label, not blkid -s LABEL: busybox blkid ignores -s/-o.
[ "$(e2label "$CACHEDEV" 2>/dev/null)" = w-chimera-cache ] || {
    say "formatting the cache disk"; mkfs.ext4 -q -F -L w-chimera-cache "$CACHEDEV"; }
mkdir -p "$CACHE"; mount "$CACHEDEV" "$CACHE"

if [ ! -f "$CACHE/$TB_NAME" ]; then
    say "download $TB_NAME"
    n=0; until wget -q -O "$CACHE/.new" "$TB_URL" || wget -q -O "$CACHE/.new" "$TB_URL_LATEST"; do
        n=$((n+1)); [ $n -lt 3 ] || exit 1; sleep 5; done
    mv "$CACHE/.new" "$CACHE/$TB_NAME"
fi
[ "$(sha256sum "$CACHE/$TB_NAME" | cut -d' ' -f1)" = "$TB_SHA" ] || { echo "tarball sha256 mismatch"; exit 1; }
say "unpacking $TB_NAME"
LC_ALL=C.UTF-8 bsdtar -xpf "$CACHE/$TB_NAME" -C "$M"
[ -x "$M/usr/bin/apk" ] && [ -e "$M/usr/bin/init" ] || { echo "rootfs has no apk or init"; exit 1; }
say "unpacked: $(du -sh "$M" | cut -f1)"

say "chroot setup"
for d in dev proc sys; do mkdir -p "$M/$d"; mount --bind /$d "$M/$d"; done   # the Fedora WSL rootfs ships without them
mkdir -p "$M/dev/pts"; mount -t devpts devpts "$M/dev/pts"
mount -t tmpfs tmpfs "$M/run"; mount -t tmpfs tmpfs "$M/tmp"
rm -f "$M/etc/resolv.conf"; cp /etc/resolv.conf "$M/etc/resolv.conf"
# Chimera's own apk (v3) inside the chroot; the helper's apk is v2 and the formats differ.
C() { chroot "$M" /usr/bin/env LANG=C PATH=/usr/sbin:/usr/bin "$@"; }

say "apk upgrade (to today's packages, like the others)"
C apk update >/dev/null
C apk upgrade --no-interactive
say "$(C apk info 2>/dev/null | wc -l) packages"

say "services: sshd, dhcpcd (chrony, udevd, agetty already enabled by default)"
for svc in sshd dhcpcd; do
    [ -e "$M/usr/lib/dinit.d/$svc" ] || { echo "no dinit service $svc"; exit 1; }
    ln -sf "/usr/lib/dinit.d/$svc" "$M/etc/dinit.d/boot.d/$svc"
done

say "users and ssh"
C passwd -l root >/dev/null 2>&1 || true
install -d -m 0700 "$M/root/.ssh"
install -m 0600 /root/.ssh/authorized_keys "$M/root/.ssh/authorized_keys"
mkdir -p "$M/etc/ssh/sshd_config.d"
printf 'PermitRootLogin prohibit-password\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n' \
    > "$M/etc/ssh/sshd_config.d/10-wallace.conf"
# Chimera keeps the stock config in /usr/share/ssh/sshd_config (no /etc copy); check it
# includes the drop-in directory, or the key-only settings above would be ignored.
grep -q 'sshd_config.d' "$M/usr/share/ssh/sshd_config" || { echo "sshd config does not include sshd_config.d"; exit 1; }

say "locale, time, keyboard"
echo wallace > "$M/etc/hostname"
ln -sf ../usr/share/zoneinfo/UTC "$M/etc/localtime"
echo LANG=nb_NO.UTF-8 > "$M/etc/locale.conf"
sed -i -e 's/^KMAP=.*/KMAP=no/' -e 's/^#\?XKBLAYOUT=.*/XKBLAYOUT=no/' \
    -e 's/^#\?XKBVARIANT=.*/XKBVARIANT=mac/' -e 's/^#\?XKBOPTIONS=.*/XKBOPTIONS=lv3:alt_switch/' \
    "$M/etc/default/keyboard"
grep -E '^(KMAP|XKB)' "$M/etc/default/keyboard" | tr '\n' ' '; echo
mkdir -p "$M/etc/X11/xorg.conf.d"
printf 'Section "InputClass"\n    Identifier "system-keyboard"\n    MatchIsKeyboard "on"\n    Option "XkbLayout" "no"\n    Option "XkbVariant" "mac"\n    Option "XkbOptions" "lv3:alt_switch"\nEndSection\n' \
    > "$M/etc/X11/xorg.conf.d/00-keyboard.conf"

say "finish"
: > "$M/etc/machine-id"
echo chimera-bakeoff-v0 > "$M/etc/wallace-root-profile"
rm -f "$M/etc/resolv.conf"
say "fstab: $(grep -v '^#' "$M/etc/fstab" 2>/dev/null | grep -c . || true) active lines"
say "size: $(du -sh "$M" | cut -f1)"
sync
for p in /proc/[0-9]*; do [ "$(readlink "$p/root" 2>/dev/null)" = "$M" ] && kill "${p#/proc/}" 2>/dev/null; done
sleep 1
umount "$M/tmp" "$M/run" "$M/sys" "$M/proc" "$M/dev/pts" "$M/dev"
umount "$M" "$CACHE"
e2fsck -fn "$TARGET" >/dev/null
say "e2fsck clean"
