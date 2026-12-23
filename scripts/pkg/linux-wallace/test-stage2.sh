#!/usr/bin/env bash
# Does the image's linux-wallace do what Aurora's updater of the boot chain (update-aura) asks of a kernel package? In a container with
# podman, with the real aura, uboot-aurora and update-aura. No Mac: the "EFI partition" is a directory in the container.
#   scripts/pkg/linux-wallace/test-stage2.sh <directory with linux-wallace-7*.pkg.tar.zst and linux-wallace-common> \
#       <directory with aura, uboot-aurora, update-aura, aurora-stub-tools, -bless and -nvram: the cache of wallace-snapshot-repo.sh>
# After Aurora's scripts/test-stage2-transactions, which uses made-up kernels. The trial at a start and its fallback need a Mac.
set -euo pipefail
TAG=${TAG:-localhost/wallace-alarm-build:repo20261222}
[ $# = 2 ] || { sed -n '4,5s/^# \{0,1\}//p' "$0" >&2; exit 2; }
B=$(cd "$(dirname "$0")/../wallace-branding" && pwd)
podman run --rm -i --name "wallace-stage2-$$" -v "$B/root/etc/default:/branding:ro" -v "$(cd "$1" && pwd):/k:ro" -v "$(cd "$2" && pwd):/aurora:ro" "$TAG" bash -s <<'S'
set -euo pipefail
set -E; ok() { echo "ok    $*"; }
trap 'echo "FAILED at line $LINENO"; tail -15 /tmp/log' ERR
E=/boot/efi/m1n1; mkdir -p $E /w
{ cat /branding/update-aura; printf 'TARGET=%s/boot.bin\nAURORA_DEVICE_TREE_COMPATIBLE=/nonexistent\n' $E; } > /etc/default/update-aura   # as an image build
mkdir -p /usr/lib/aurora-boot; { printf aura_logo_256128; head -c 327680 /dev/urandom; } > /usr/lib/aurora-boot/wallace.logo
sed 's/^LocalFileSigLevel.*/LocalFileSigLevel = Never/' /etc/pacman.conf > /w/conf   # this container only
pac() { pacman --config /w/conf --noconfirm "$@" > /tmp/log 2>&1; }
contains() { python3 -c 'import sys; sys.exit(open(sys.argv[2], "rb").read() not in open(sys.argv[1], "rb").read())' "$@"; }
kernel=$(ls /k/linux-wallace-7*.zst); info=$(bsdtar -xOf "$kernel" .PKGINFO)
[ -n "$(grep -x 'depend = aurora-stage2-trial' <<< "$info")" ]; ok "it depends on aurora-stage2-trial"

# Another version: a changed device tree and another release name. PKGINFO is enough for pacman.
variant() {  # <release> <pkgrel> <what to change in the tree>
    rm -rf /w/v; mkdir /w/v; bsdtar -xf "$kernel" -C /w/v; rm /w/v/.MTREE /w/v/.BUILDINFO
    mv /w/v/usr/lib/modules/* "/w/v/usr/lib/modules/$1"; mv /w/v/usr/lib/wallace/modules/* "/w/v/usr/lib/wallace/modules/$1"
    fdtput -t s /w/v/usr/lib/modules/$1/dtbs/apple/t6040-j614s.dtb / wallace,test "$3"
    cp /w/v/usr/lib/modules/$1/dtbs/apple/t6040-j614s.dtb "/w/$1.dtb"
    sed -i "s/^\(pkgver = .*-\)[0-9.]*$/\1$2/" /w/v/.PKGINFO
    bsdtar -C /w/v -cf "/w/$1.pkg.tar" .PKGINFO usr
}
pacman -Sy --noconfirm --needed dtc > /dev/null 2>&1   # fdtput
pac -Rdd linux-aarch64 || true   # a container may have Arch's kernel; an image has only ours
release=$(bsdtar -tf "$kernel" | sed -n 's|^usr/lib/modules/\([^/]*\)/vmlinuz$|\1|p')
bsdtar -xOf "$kernel" "usr/lib/modules/$release/dtbs/apple/t6040-j614s.dtb" > /w/first.dtb
variant 7.3.0-test-2 90 second

pac -U "$kernel" /k/linux-wallace-common-*.zst /aurora/{aura,uboot-aurora,update-aura,aurora-stub-tools,aurora-bless,aurora-nvram}-[0-9]*.pkg.tar.xz
cat /usr/lib/aurora-boot/{aura.bin,wallace.logo} /w/first.dtb > /w/front; cmp -n "$(stat -c %s /w/front)" /w/front $E/boot.bin
ok "pacman resolves kernel, aura, U-Boot and updater together; Stage 2 is aura, our logo, our device tree ($(stat -c %s $E/boot.bin) bytes)"
cp $E/boot.bin /w/stage2-1

pac -U /w/7.3.0-test-2.pkg.tar
[ "$(ls /usr/lib/modules)" = 7.3.0-test-2 ]; contains $E/boot.bin /w/7.3.0-test-2.dtb; cmp /w/stage2-1 $E/boot.bin.old
ok "a newer package: its device tree goes in, the old Stage 2 stays as boot.bin.old"
cp $E/boot.bin /w/stage2-2

# A kernel of the next device tree generation beside ours, which has no dtb-abi file and so counts as generation 1.
mkdir -p /w/g/usr/lib/modules/7.4.0-other/dtbs; echo 2 > /w/g/usr/lib/modules/7.4.0-other/dtb-abi; echo x > /w/g/usr/lib/modules/7.4.0-other/vmlinuz
cp /w/first.dtb /w/g/usr/lib/modules/7.4.0-other/dtbs/t6040-j614s.dtb; fdtput -t s /w/g/usr/lib/modules/7.4.0-other/dtbs/t6040-j614s.dtb / wallace,test third
printf 'pkgname = other\npkgver = 1-1\narch = any\n' > /w/g/.PKGINFO; bsdtar -C /w/g -cf /w/other.pkg.tar .PKGINFO usr
pac -U /w/other.pkg.tar || true
grep -q '7.3.0-test-2 (generation 1)' /tmp/log; cmp /w/stage2-2 $E/boot.bin
ok "trees of generation 2 beside our kernel: refused, and Stage 2 stays"
pac -Rdd linux-wallace
contains $E/boot.bin /w/g/usr/lib/modules/7.4.0-other/dtbs/t6040-j614s.dtb
ok "our kernel removed: the hook runs on that too, and lets them in"
echo "test-stage2: passed"
S
