#!/usr/bin/env bash
# Test of wallace-snapshot and "wallace rollback" in QEMU, on an Apple silicon Mac (hvf and podman),
# or on AArch64 Linux without KVM in slow emulation: TAG=localhost/wallace-rescue-build:20261222 on BUILDHOST.
#
#   scripts/test-wallace-snapshot-boot.sh [case ...]        default: flow refuse prune cut-take cut-rollback
#     OLD=<dir> NEW=<dir>   two outputs of scripts/pkg/linux-wallace/build.sh: one package name, two versions, two releases
#     KEEP=1     use the disk of the last run again (after a change in the test only, not in the package)
#   scripts/test-wallace-snapshot-boot.sh --disk <file>     only build the disk; test-wallace-update.sh uses it
#
# The disk has the partitions and subvolumes of the image, 4096-byte sectors, two real Wallace kernels, Aurora's own
# aurora-limine-update, and starts through EDK2 and Limine. What a case does is in test-wallace-snapshot-boot.py.
# Not in it: encryption, U-Boot, Stage 2 (update-aura is a stand-in), the Mac's keyboard.
#
# In slow emulation a start can hang between Limine and the root shell (BUILDHOST under load, 2026-12-23, three times, two of them the first
# start; cause unknown: it did not hang while it was recorded). The disk of those two started later, and the cases passed: not a result for all-on 3.
#
# Writes only to WORK (default ~/wallace-build/wallace-snapshot-test; 6 GB, disks of passed cases are deleted).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
WORK=${WORK:-$HOME/wallace-build/wallace-snapshot-test}; mkdir -p "$WORK/cache" "$WORK/aurora"
OLD=${OLD:-$HOME/wallace-build/wallace73-m1-beta31-media/pkg} NEW=${NEW:-$HOME/wallace-build/wallace73-beta33-8/pkg}
TAG=${TAG:-localhost/wallace-alarm-build:repo20261222}
AURORA=eb07a3dc534c8990e9baf4d0f8e6c29d5ecf017e   # the commit scripts/image is taken from

# ---- in the container -------------------------------------------------------------------------------------------------
# In a mount namespace of its own: nothing of /dev is left in the root when it is moved.
inside() { unshare -m bash -c 'mount --rbind /proc /new/proc; mount --rbind /dev /new/dev; exec chroot /new "$@"' - "$@"; }
build_disk() {
    local r=/new f v
    ESP_ID=1234-ABCD BOOT_ID=b0070000-0000-4000-8000-000000000001 ROOT_ID=70070000-0000-4000-8000-000000000001
    mkdir -p $r/var/lib/pacman $r/boot/efi/Aurora/limine $r/{dev,proc,sys,run,.snapshots,var/log,var/cache/pacman/pkg}
    # Ours: the package from this tree twice (an older and a newer version), and small ones to upgrade.
    mkdir /b; cp -R /src/scripts/pkg/wallace-release /b/; cp /src/distro/VERSION /b/wallace-release/
    mkdir /b/demo; printf 'pkgname=(wallace-demo wallace-branding)\npkgver=$V\npkgrel=1\narch=(any)\nprovides=(aurora-stage2-trial)\npackage_wallace-demo() { install -d "$pkgdir/usr/share"; echo $V > "$pkgdir/usr/share/wallace-demo"; }\npackage_wallace-branding() { :; }\n' > /b/demo/PKGBUILD
    chown -R build: /b
    for v in 1 2 3 4 5; do su -s /bin/bash build -c "cd /b/demo; V=$v makepkg -f --nodeps" > /tmp/log 2>&1 || { tail /tmp/log; return 1; }; done
    for v in 1 2; do su -s /bin/bash build -c "cd /b/wallace-release; WALLACE_PKGVER=$v makepkg -f --nodeps" > /tmp/log 2>&1 || { tail /tmp/log; return 1; }; done
    rm -rf /out/pkgs; mkdir -p /out/pkgs/{old,new}; cp /b/*/*.pkg.tar.*[!g] /kernels/old/linux-wallace-common-*.zst /out/pkgs/
    for v in old new; do
        f=$(ls /kernels/$v/linux-wallace-*.pkg.tar.zst | grep -vE -- '-(common|headers)-'); cp "$f" /out/pkgs/$v/
        bsdtar -tf "$f" | sed -n 's|^usr/lib/modules/\([^/]*\)/vmlinuz$|\1|p' > /out/$v.release
    done
    pacman -Sy > /dev/null
    pacman -r $r -Sy > /dev/null
    pacman -r $r --cachedir /cache --noconfirm --noprogressbar -S filesystem bash coreutils util-linux systemd systemd-sysvcompat kmod mkinitcpio \
        btrfs-progs dosfstools e2fsprogs binutils pacman archlinuxarm-keyring gnupg sudo kbd grep sed gawk findutils diffutils \
        procps-ng python curl iproute2 polkit openssh limine > /tmp/log 2>&1 || { tail -20 /tmp/log; return 1; }

    # What Aurora's packages and the image builder put there.
    install -Dm755 -t $r/usr/lib/aurora /aurora/aurora-limine-{update,cmdline,check}
    # It asks the device tree whether this Mac starts kernels as UKIs. QEMU has none: answer as the M4 does.
    sed -i 's|/proc/device-tree/compatible|/etc/test-dt/compatible|' $r/usr/lib/aurora/aurora-limine-{update,check}
    mkdir -p $r/etc/test-dt/chosen $r/usr/share/aura; printf 'apple,j614s\0apple,t6040\0' > $r/etc/test-dt/compatible
    echo window > $r/etc/test-dt/chosen/aurora,ctxr-exec-window; touch $r/usr/share/aura/monitor-free
    install -Dm644 /aurora/aurora-limine.hook $r/usr/share/libalpm/hooks/99-aurora-limine.hook
    install -Dm755 /aurora/aurora-limine.initcpio-post $r/usr/lib/initcpio/post/95-aurora-limine
    printf '#!/bin/sh\necho "update-aura $(uname -r)" >> /var/log/update-aura.log\n' > $r/usr/bin/update-aura; chmod 755 $r/usr/bin/update-aura
    echo native > $r/boot/efi/Aurora/limine/state
    printf 'UUID=%s / btrfs subvol=root,compress=zstd:1 0 0\nUUID=%s /home btrfs subvol=home,compress=zstd:1 0 0\nUUID=%s /boot ext4 defaults 0 2\nUUID=%s /boot/efi vfat umask=0077 0 2\n' $ROOT_ID $ROOT_ID $BOOT_ID $ESP_ID > $r/etc/fstab
    for f in snapshots:.snapshots log:var/log pkg:var/cache/pacman/pkg; do printf 'UUID=%s /%s btrfs subvol=%s,compress=zstd:1 0 0\n' $ROOT_ID ${f#*:} ${f%%:*} >> $r/etc/fstab; done
    mkdir -p $r/etc/default/grub.d; printf 'GRUB_TIMEOUT=2\nGRUB_CMDLINE_LINUX="rootflags=subvol=root"\nGRUB_CMDLINE_LINUX_DEFAULT="quiet console=tty0"\n' > $r/etc/default/grub
    printf 'MODULES=(btrfs)\nHOOKS=(base systemd modconf keyboard sd-vconsole block filesystems)\nCOMPRESSION=zstd\nCOMPRESSION_OPTIONS=(-3 -T2)\n' > $r/etc/mkinitcpio.conf

    # The test: a root shell on the serial port, the network of QEMU, nothing that waits.
    cat > $r/etc/test-shell <<'SH'
stty -echo -onlcr
echo '@@root@@'
while IFS= read -r line; do ( eval "$line" ) < /dev/null 2>&1; echo "@@done $?@@"; done
SH
    printf '[Unit]\nAfter=multi-user.target\n[Service]\nExecStart=/bin/bash /etc/test-shell\nStandardInput=tty-force\nStandardOutput=tty\nTTYPath=/dev/ttyAMA0\nRestart=always\n[Install]\nWantedBy=multi-user.target\n' > $r/etc/systemd/system/test-shell.service
    mkdir -p $r/etc/systemd/system.conf.d; printf '[Manager]\nDefaultTimeoutStartSec=30min\nDefaultDeviceTimeoutSec=30min\n' > $r/etc/systemd/system.conf.d/99-emulation.conf
    printf '[Match]\nType=ether\n[Network]\nDHCP=ipv4\n' > $r/etc/systemd/network/80-test.network
    mkdir -p $r/home/owner $r/root/pkgs; echo "from the start" > $r/home/owner/file; cp -r /out/pkgs/* $r/root/pkgs/

    mkdir $r/pk; cp -r /out/pkgs/* $r/pk/
    inside bash -c 'pacman -Udd --noconfirm /pk/wallace-{branding,demo,release}-1-*[!g] /pk/linux-wallace-common* /pk/old/*' > /tmp/log 2>&1 || { tail -20 /tmp/log; return 1; }
    ! grep -iE '^(error|==> ERROR)|command failed' /tmp/log || return 1
    rm -r /new/pk; ls $r/boot/vmlinuz-* $r/boot/initramfs-* $r/boot/efi/limine.conf $r/boot/efi/Aurora/limine/*/linux.efi > /dev/null
    inside systemctl -q enable test-shell.service systemd-networkd.service
    inside systemctl -q mask serial-getty@ttyAMA0.service wallace-firstboot.service wallace-home.service sshd.service \
        systemd-networkd-wait-online.service systemd-timesyncd.service
    inside passwd -d root > /dev/null
    grep -q 'KEYMAP=no-mac' $r/etc/vconsole.conf   # the keyboard is right at the disk password too

    mkdir /new/.t /new/.t/{home,snapshots,log,pkg}   # beside root in the new file system
    mv $r/boot/efi /new/.t/esp; mkdir /new/.t/boot; mv $r/boot/* /new/.t/boot/; mkdir /new/.t/boot/efi
    mv $r/home/* /new/.t/home/; mv $r/var/log/* /new/.t/log/
    mkdir /new/.t/root; for f in $(ls -A $r | grep -vx '\.t'); do mv $r/$f /new/.t/root/; done
    # New files every time: dd skips zeros, so an old file would show through.
    rm -f /out/disk.part; pacman --cachedir /cache --noconfirm -S --needed mtools dosfstools btrfs-progs > /dev/null 2>&1
    truncate -s 1G /tmp/esp.img; mkfs.vfat -F32 -S 4096 -i ${ESP_ID/-/} /tmp/esp.img > /dev/null; mcopy -s -i /tmp/esp.img /new/.t/esp/* ::
    truncate -s 1G /tmp/boot.img; mkfs.ext4 -q -b 4096 -U $BOOT_ID -d /new/.t/boot /tmp/boot.img; rm -r /new/.t/esp /new/.t/boot
    truncate -s 6G /tmp/root.img; mkfs.btrfs -q -s 4096 -n 16384 -U $ROOT_ID --compress zstd:1 --rootdir /new/.t \
        --subvol rw:root --subvol rw:home --subvol rw:snapshots --subvol rw:log --subvol rw:pkg /tmp/root.img
    truncate -s 8208M /out/disk.part
    printf 'label: gpt\nfirst-lba: 2048\nsize=262144,type=U\nsize=262144,type=BC13C2FF-59E6-4262-A352-B275FD6F7172\nsize=1572864,type=B921B045-1DF0-41C3-AF44-4C6F280D3FAE\n' | sfdisk -q --sector-size 4096 /out/disk.part
    v=2048; for f in esp boot root; do dd if=/tmp/$f.img of=/out/disk.part bs=1M oflag=seek_bytes seek=$((v * 4096)) conv=notrunc,sparse status=none; v=$((v + 262144)); done
}
if [ "${1:-}" = build_disk ] && [ -f /run/.containerenv ]; then build_disk; exit; fi

# ---- on the Mac -------------------------------------------------------------------------------------------------------
disk() {  # <file>
    local t
    if [ ! -e "$WORK/aurora/aurora-limine-check" ]; then
        t=$(mktemp -d); curl -fsSL -m 120 "https://codeload.github.com/aurora-silicon/alarm-aurora/tar.gz/$AURORA" | tar -xzf - -C "$t" --strip-components=1
        cp "$t"/packages/aurora-boot/aurora-limine{-update,-cmdline,-check,.hook,.initcpio-post} "$WORK/aurora/"; rm -r "${t:?}"
    fi
    (cd "$WORK/aurora"; shasum -a 256 -c - > /dev/null) <<'S'
d11873d926f4b934abdb783dc8d234f2d441c52f5ab414527dcf12b2f335b242  aurora-limine-update
adb42efe4e324a1e93d558fdc34fed4b2300ff47857f850940ddcedffade6847  aurora-limine-cmdline
a63619b8f8fe4331db292dd57107be004d9f771c157903fcc71db1dabdb0b90c  aurora-limine-check
055a09f4de9319bfb77b5cc0b752f2bd972520785aeacf13cb8725220cb5a523  aurora-limine.hook
f8e12c35e54effc684f4004ead1c1f42fb683b15bc22ff3dba0bd5d7530be506  aurora-limine.initcpio-post
S
    podman run --rm --name "wallace-snapshot-test-$$" --cpus 4 --cap-add SYS_ADMIN --security-opt unmask=ALL \
        --tmpfs /new:rw,exec,suid,dev,size=4g,mode=755 --tmpfs /tmp:rw,exec,size=6g -v "$HERE/..:/src:ro" -v "$OLD:/kernels/old:ro" -v "$NEW:/kernels/new:ro" \
        -v "$WORK/aurora:/aurora:ro" -v "$WORK/cache:/cache" -v "$WORK:/out" "$TAG" bash /src/scripts/test-wallace-snapshot-boot.sh build_disk
    mv "$WORK/disk.part" "$1"
}
if [ "${1:-}" = --disk ]; then disk "$2"; exit; fi
[ $# -gt 0 ] || set -- flow refuse prune cut-take cut-rollback
[ "${KEEP:-0}" = 1 ] && [ -f "$WORK/base.img" ] || disk "$WORK/base.img"
exec python3 -I "$HERE/test-wallace-snapshot-boot.py" "$WORK" "$@"
