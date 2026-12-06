#!/bin/sh
# Guest half of t6040-build-root.sh fedora (distro bake-off, CJ 2026-11-06). Runs as
# PID-1's shell in a throwaway Alpine (vda, snapshot) and builds a minimal Fedora
# root on vdb, configured to match the Arch candidate so the measurements compare:
# systemd, sshd (key-only root), networkd DHCP, autologin consoles, nb_NO,
# Norwegian console keymap, X keyboard no(mac) + lv3:alt_switch, no SELinux.
# Not pinned (bake-off only); vdd is used as a download cache.
set -eu
export LANG=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
TARGET=/dev/vdb
M=/mnt/root
ROOT_UUID=00000000-0000-4000-8000-000000000001
CACHEDEV=/dev/vdd
CACHE=/cache
# Fedora 45 WSL base: a gzipped rootfs tarball with dnf (sha256 from the release CHECKSUM).
TB_URL=https://dl.fedoraproject.org/pub/fedora/linux/releases/45/Container/aarch64/images/Fedora-WSL-Base-45-1.4.aarch64.wsl
TB_SHA=9a25779562113c10ce8f480857217d52f6a386cee2301752d2a34a320e8fd35c
TB_NAME=Fedora-WSL-Base-45-1.4.aarch64.tar.gz
PKGS="systemd systemd-networkd systemd-resolved openssh-server passwd shadow-utils util-linux procps-ng iproute kbd glibc-langpack-nb glibc-langpack-en busybox less chrony"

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
[ "$(e2label "$CACHEDEV" 2>/dev/null)" = w-fedora-cache ] || {
    say "formatting the cache disk"; mkfs.ext4 -q -F -L w-fedora-cache "$CACHEDEV"; }
mkdir -p "$CACHE"; mount "$CACHEDEV" "$CACHE"

if [ ! -f "$CACHE/$TB_NAME" ]; then
    say "download $TB_URL"
    # busybox wget: Alpine's curl (c-ares) times out on QEMU's user-mode DNS.
    n=0; until wget -q -O "$CACHE/.new" "$TB_URL"; do n=$((n+1)); [ $n -lt 3 ] || exit 1; sleep 5; done
    mv "$CACHE/.new" "$CACHE/$TB_NAME"
fi
[ "$(sha256sum "$CACHE/$TB_NAME" | cut -d' ' -f1)" = "$TB_SHA" ] || { echo "tarball sha256 mismatch"; exit 1; }
say "unpacking $TB_NAME"
LC_ALL=C.UTF-8 bsdtar -xpf "$CACHE/$TB_NAME" -C "$M"
[ -x "$M/usr/bin/dnf" ] || [ -x "$M/usr/bin/dnf5" ] || { echo "rootfs has no dnf"; ls "$M/usr/bin" | grep -i dnf; exit 1; }
say "unpacked: $(du -sh "$M" | cut -f1), $(cat "$M/etc/fedora-release")"

say "chroot setup"
for d in dev proc sys; do mkdir -p "$M/$d"; mount --bind /$d "$M/$d"; done   # the Fedora WSL rootfs ships without them
mkdir -p "$M/dev/pts"; mount -t devpts devpts "$M/dev/pts"
mount -t tmpfs tmpfs "$M/run"; mount -t tmpfs tmpfs "$M/tmp"
rm -f "$M/etc/resolv.conf"; cp /etc/resolv.conf "$M/etc/resolv.conf"
C() { chroot "$M" /usr/bin/env LANG=C PATH=/usr/sbin:/usr/bin "$@"; }

say "dnf install $PKGS"
C dnf -y install --setopt=install_weak_deps=False --skip-unavailable $PKGS
for p in $PKGS; do C rpm -q "$p" >/dev/null 2>&1 || echo "== NOTE: $p not installed"; done
# The WSL image is tuned for WSL; drop its config and the network stack we don't use.
rm -f "$M/etc/wsl.conf" "$M/etc/wsl-distribution.conf"
C systemctl disable NetworkManager.service 2>/dev/null || true
[ -x "$M/usr/lib/systemd/systemd" ] && ln -sf ../lib/systemd/systemd "$M/usr/sbin/init"

say "SELinux off (unlabeled root, and the Wallace kernel may not have it)"
mkdir -p "$M/etc/selinux"
[ -f "$M/etc/selinux/config" ] && sed -i 's/^SELINUX=.*/SELINUX=disabled/' "$M/etc/selinux/config" ||
    echo SELINUX=disabled > "$M/etc/selinux/config"

# Fedora sets up zram swap by default; the Wallace kernel has no /dev/zram0, so
# systemd waited 45 s for the device and held up everything behind swap.target,
# sshd included (2026-11-06). An empty config means no zram devices.
: > "$M/etc/systemd/zram-generator.conf"

say "users and ssh"
C passwd -l root >/dev/null 2>&1 || true
install -d -m 0700 "$M/root/.ssh"
install -m 0600 /root/.ssh/authorized_keys "$M/root/.ssh/authorized_keys"
mkdir -p "$M/etc/ssh/sshd_config.d"
printf 'PermitRootLogin prohibit-password\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n' \
    > "$M/etc/ssh/sshd_config.d/10-wallace.conf"
C systemctl enable sshd.service >/dev/null

say "consoles: root autologin on generated serial gettys and VTs"
for u in serial-getty@ getty@; do
    mkdir -p "$M/etc/systemd/system/$u.service.d"
    printf '[Service]\nExecStart=\nExecStart=-/sbin/agetty --autologin root --noclear --keep-baud %%I 115200,38400,9600 $TERM\n' \
        > "$M/etc/systemd/system/$u.service.d/autologin.conf"
done

say "network: systemd-networkd DHCP on wired, resolved stub; time: chronyd (Fedora default)"
mkdir -p "$M/etc/systemd/network"
printf '[Match]\nName=en* eth*\n\n[Network]\nDHCP=yes\n' > "$M/etc/systemd/network/20-wired.network"
C systemctl enable systemd-networkd.service systemd-resolved.service >/dev/null
C systemctl enable chronyd.service >/dev/null 2>&1 || echo "== NOTE: no chronyd"
rm -f "$M/etc/resolv.conf"; ln -s ../run/systemd/resolve/stub-resolv.conf "$M/etc/resolv.conf"

say "locale, time, keyboard"
echo wallace > "$M/etc/hostname"
ln -sf ../usr/share/zoneinfo/UTC "$M/etc/localtime"
echo LANG=nb_NO.UTF-8 > "$M/etc/locale.conf"
# Fedora's console maps include xkb-generated ones; prefer the Mac variant when present.
if ls "$M/usr/lib/kbd/keymaps/xkb/no-mac.map"* >/dev/null 2>&1; then KM=no-mac; else KM=no; fi
echo "KEYMAP=$KM" > "$M/etc/vconsole.conf"; say "console keymap: $KM"
mkdir -p "$M/etc/X11/xorg.conf.d"
printf 'Section "InputClass"\n    Identifier "system-keyboard"\n    MatchIsKeyboard "on"\n    Option "XkbLayout" "no"\n    Option "XkbVariant" "mac"\n    Option "XkbOptions" "lv3:alt_switch"\nEndSection\n' \
    > "$M/etc/X11/xorg.conf.d/00-keyboard.conf"

say "finish"
: > "$M/etc/machine-id"
echo fedora-bakeoff-v0 > "$M/etc/wallace-root-profile"
C dnf clean all >/dev/null 2>&1 || true
say "fstab: $(grep -v '^#' "$M/etc/fstab" 2>/dev/null | grep -c . || true) active lines"
say "packages: $(C rpm -qa | wc -l)"
say "size: $(du -sh "$M" | cut -f1)"
sync
for p in /proc/[0-9]*; do [ "$(readlink "$p/root" 2>/dev/null)" = "$M" ] && kill "${p#/proc/}" 2>/dev/null; done
sleep 1
umount "$M/tmp" "$M/run" "$M/sys" "$M/proc" "$M/dev/pts" "$M/dev"
umount "$M" "$CACHE"
e2fsck -fn "$TARGET" >/dev/null
say "e2fsck clean"
