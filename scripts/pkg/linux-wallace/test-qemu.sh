#!/usr/bin/env bash
# Boot the packaged kernel in QEMU on an Apple silicon Mac with a small Arch root that has the linux-wallace package installed by
# pacman, and exercise the modules (test-qemu-guest.sh).
#   scripts/pkg/linux-wallace/test-qemu.sh <package out-dir> <work dir> <foreign.ko>
# <work dir>/root.tar.zst is made once (ALARM packages of the day); <foreign.ko> is any module of another kernel build.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); P=$(cd "${1:?package out-dir}" && pwd); mkdir -p "${2:?work dir}"; Q=$(cd "$2" && pwd)
F=${3:?a module of another kernel}
TAG=${TAG:-localhost/wallace-alarm-build:av20261221}
[ -e "$Q/root.tar.zst" ] || podman run --rm -v "$Q:/q" "$TAG" bash -c '
set -euo pipefail; r=/newroot; mkdir -p $r/var/lib/pacman; pacman -Sy --noconfirm >/dev/null
pacman -r $r -Sy --noconfirm --needed filesystem glibc bash coreutils util-linux systemd kmod iproute2 iptables nftables wireguard-tools \
    btrfs-progs xfsprogs cryptsetup e2fsprogs dosfstools procps-ng grep sed gawk squashfs-tools zstd \
    systemd-sysvcompat busybox exfatprogs >/dev/null
rm -rf $r/var/cache/pacman/pkg/*; tar -C $r --zstd -cf /q/root.tar.zst .'
cp "$HERE/test-qemu-guest.sh" "$Q/guest.sh"; cp "$F" "$Q/foreign.ko"
podman run --rm -v "$Q:/q" -v "$P:/p:ro" "$TAG" bash -c '
set -euo pipefail; r=/r; mkdir $r; tar -C $r --zstd -xf /q/root.tar.zst
pacman -r $r -Udd --noconfirm --noscriptlet $(ls /p/linux-wallace*.pkg.tar.zst | grep -v headers) 2>&1 | tail -3
install -m755 /q/guest.sh $r/root/guest.sh; install -m644 /q/foreign.ko $r/root/foreign.ko
printf "[Unit]\nAfter=multi-user.target systemd-udev-settle.service\nWants=systemd-udev-settle.service\n[Service]\nType=exec\nExecStart=/root/guest.sh\n[Install]\nWantedBy=multi-user.target\n" > $r/etc/systemd/system/guest.service
sed -i "s/^After=.*/After=linux-wallace-check.service systemd-udev-settle.service/" $r/etc/systemd/system/guest.service
mkdir -p $r/etc/systemd/system/multi-user.target.wants; ln -s ../guest.service $r/etc/systemd/system/multi-user.target.wants/
cp $r/usr/lib/modules/*/vmlinuz /q/Image
ln -s /dev/null $r/etc/systemd/system/serial-getty@.service
rm -f /q/root.ext4; mkfs.ext4 -q -d $r /q/root.ext4 3G'
qemu-system-aarch64 -M virt,gic-version=3 -accel hvf -cpu host -smp 6 -m 4G -nographic -no-reboot -monitor none \
    -kernel "$Q/Image" -drive "file=$Q/root.ext4,if=virtio,format=raw" -nic user,model=virtio-net-pci -device qemu-xhci -device usb-kbd \
    -append "console=ttyAMA0 root=/dev/vda rw loglevel=4 systemd.show_status=0 ${APPEND:-}" > "$Q/console.log" 2>&1 &
q=$!; for _ in $(seq 180); do kill -0 $q 2>/dev/null || break; sleep 5; done; kill $q 2>/dev/null && echo "TIMEOUT" >> "$Q/console.log"
tr -d '\r' < "$Q/console.log" | grep -aE '^(ok|FAIL|release|loaded|mass|symbol|kernel complaints|RESULT)|WARNING:|BUG:|panic|TIMEOUT'
grep -aq 'RESULT: .* 0 failed' "$Q/console.log"
