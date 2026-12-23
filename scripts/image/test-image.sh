#!/usr/bin/env bash
# test-image.sh: install a finalized image on a virtual disk, boot it in QEMU and go through setup with real key presses.
#
#   scripts/image/test-image.sh <finalize output> <new work dir> [first|menu|rescue|de|cut]...
#   scripts/image/test-image.sh --self-check        the disk, the test initramfs and the device tree, from small dummy images
#
#   first  new disk: encrypts, the first-start screens (Aurora's own on arch-minimal), then the password and the recovery key at the
#          disk prompt, then the checks
#   menu   the disk of "first" again, through EDK2 and Limine: without a key the default entry must start by itself; then each
#          other entry is chosen with the USB keyboard. A stock image gets one entry more, with its own command line, so there are
#          always two. For Wallace the menu is first written again as a kernel update on a Mac does, and must have no editor; and
#          a copy of the system is kept, as "wallace update" does before it changes anything
#   rescue the disk of "first" again: the rescue entry, its text console, wallace-passwd there, and the new password after it
#   de     new disk, German chosen on the first screen: the same keys must unlock it. The machine's identity must differ from "first"
#   cut    new disk, QEMU killed while it encrypts: the next boot must resume
# Without a list: all of them, in this order.
#
# Runs as you: on an Apple silicon Mac (hvf), or on AArch64 Linux with podman under sudo, without KVM in slow emulation (hours, all waits are
# longer). IMAGE_PODMAN names another podman command, a rootful one. No network for the guest. A disk is as big as the image's root plus 4 GB and is
# written full by the encryption; it is deleted when its runs have passed. Serial logs and screenshots stay in the work dir.
#
# The image is not changed: the kernel and initramfs are the ones on its ESP, and a second initramfs in front of the first
# brings the modules a virtual machine needs, a watcher, and a root shell on the serial port (test_image_vm.py uses them).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
IMAGE=localhost/wallace-image-builder:44
ESP_PART=5e1f0a11-0000-4000-8000-0000000000e1   # made up; the device tree names it, as Stage 1 does on a Mac
# What a kernel needs for QEMU's disk, keyboard and screen. A USB keyboard: Wallace's kernel has no virtio_input.
MODULES="nvme xhci_pci usbhid hid_generic virtio_pci virtio_gpu"

if [ "$(uname)" = Darwin ]; then PODMAN="podman --connection podman-machine-default-root" OWNER=; else PODMAN="sudo podman" OWNER=${OWNER-$(id -u):$(id -g)}; fi   # in the container it is set
PODMAN=${IMAGE_PODMAN:-$PODMAN}
SLOW=; [ "$(uname)" = Darwin ] || [ -w /dev/kvm ] || SLOW=1   # as in test_image_vm.py

in_container() {  # <step>, with the image at /in and the work dir at /out
    $PODMAN run --rm --name "wallace-test-image-$$" --network none \
        --cpus 2 --cap-add SYS_ADMIN --cap-add MKNOD --security-opt label=disable --security-opt apparmor=unconfined --device /dev/loop-control \
        --device-cgroup-rule 'b 7:* rwm' -v "$HERE/..:/scripts:ro" -v "$IN:/in:ro" -v "$OUT:/out" \
        -e "MODULES=$MODULES" -e "ESP_PART=$ESP_PART" -e "OWNER=$OWNER" -e "SLOW=$SLOW" "$IMAGE" bash /scripts/image/test-image.sh "$@"
}

# ---- Steps inside the container ---------------------------------------------------------------------------------------
json() { python3 -c 'import json,sys; print(json.load(open("/in/image.json"))[sys.argv[1]])' "$1"; }
nodes() { local i; for i in $(seq 0 63); do [ -e "/dev/loop$i" ] || mknod "/dev/loop$i" b 7 "$i"; done; }
with_mount() {  # <image> <mount options> <function> [argument]...
    local loop image=$1 options=$2 status; shift 2
    mkdir -p /mnt/i; loop=$(losetup --find --show --sector-size "${SECTOR:-512}" "$image")
    mount -o "$options" "$loop" /mnt/i
    set +e; ( set -e; "$@" ); status=$?; set -e   # not "|| status=": that switches set -e off inside
    umount /mnt/i; losetup --detach "$loop"
    return $status
}
start_of() { sfdisk --sector-size 4096 -J "$1" | python3 -c 'import json,sys; p=json.load(sys.stdin)["partitiontable"]["partitions"]; print(p[int(sys.argv[1])]["start"])' "$2"; }

fill_esp() {
    # m1n1/ holds one Stage 2 for every Mac model, together more than the partition. An installer writes the one of its Mac.
    local item board=/in/esp/m1n1/boot-ctxr-j614s.bin
    for item in /in/esp/*; do [ "${item##*/}" = m1n1 ] || cp -r "$item" /mnt/i/; done
    [ ! -e $board ] || { mkdir /mnt/i/m1n1; cp $board /mnt/i/m1n1/boot.bin; }
    mkdir -p /mnt/i/omarchy; printf 'format=1\nencrypt=1\n' > /mnt/i/omarchy/install.conf
}

collect() {  # what the test initramfs needs from the image's root
    local release root=/mnt/i/usr/lib/modules t=/tmp/initrd name file number=10
    release=$(ls "$root"); [ "$(echo "$release" | wc -l)" = 1 ] || { echo "not exactly one kernel: $release" >&2; return 1; }
    mkdir -p $t/wallace-test/{modules,root} $t/etc/systemd/system/sysinit.target.wants
    for name in $MODULES; do
        name=${name//_/[-_]}
        if grep -qE "/$name\.ko" "$root/$release/modules.builtin"; then continue; fi
        file=$(grep -E "(^|/)$name\.ko[^:]*:" "$root/$release/modules.dep") || { echo "kernel $release has no $name" >&2; return 1; }
        # "a.ko: b.ko c.ko": a needs b, b needs c
        for file in $(echo "${file%%:*} ${file#*:}" | tr ' ' '\n' | grep . | tac); do
            number=$((number + 1)); cp "$root/$release/$file" "$t/wallace-test/modules/$number-${file##*/}"
        done
    done
    { sed -n 's/^KEYMAP=//p' /mnt/i/etc/vconsole.conf 2>/dev/null || true; } | tr -d '"' | tail -1 > /out/keymap
}

initramfs() {
    local t=/tmp/initrd
    cp /scripts/image/check-basics.py $t/wallace-test/root/
    [ ! -e /scripts/t6040-image-preflight.sh ] || cp /scripts/t6040-image-preflight.sh $t/wallace-test/root/   # the maintainer's, as in build-image
    cat > $t/wallace-test/initrd <<'SH'
for m in /wallace-test/modules/*; do insmod "$m"; done 2>/dev/null
mkdir -p /run/wallace-test /run/systemd/system/sysinit.target.wants /run/systemd/system.conf.d
cp /etc/systemd/system.conf.d/99-wallace-test.conf /run/systemd/system.conf.d/ 2>/dev/null
cp /wallace-test/root/* /run/wallace-test/
cp /wallace-test/wallace-test-shell.service /run/systemd/system/
ln -s ../wallace-test-shell.service /run/systemd/system/sysinit.target.wants/
exec > /dev/ttyAMA0 2>&1
echo '@@initrd@@'
last=
while :; do
    now=
    for f in /run/systemd/ask-password/ask.*; do [ -e "$f" ] && now="ask $(sed -n 's/^Message=//p' "$f")"; done
    for f in /proc/[0-9]*/comm; do
        read -r name < "$f" && [ "$name" = cryptsetup ] && tr '\0' ' ' < "${f%comm}cmdline" | grep -q reencrypt && now=reencrypt
    done 2>/dev/null
    systemctl is-active -q emergency.service && { journalctl -b --no-pager -o cat | tail -40; echo '@@failed@@'; exit; }
    [ "$now" = "$last" ] || echo "@@${now:-idle}@@"
    last=$now; sleep 1
done
SH
    cat > $t/wallace-test/root/shell <<'SH'
stty -echo -onlcr
echo '@@root@@'
while IFS= read -r line; do ( eval "$line" ) < /dev/null 2>&1; echo "@@done $?@@"; done
SH
    cat > $t/etc/systemd/system/wallace-test.service <<'UNIT'
[Unit]
Description=Wallace image test: virtual hardware and progress on the serial port
DefaultDependencies=no
# Emergency mode stops everything else, and this has to say so.
IgnoreOnIsolate=yes
[Service]
ExecStart=/bin/sh /wallace-test/initrd
UNIT
    ln -s ../wallace-test.service $t/etc/systemd/system/sysinit.target.wants/
    cat > $t/wallace-test/wallace-test-shell.service <<'UNIT'
[Unit]
Description=Wallace image test: root shell on the serial port
DefaultDependencies=no
ConditionPathExists=!/etc/initrd-release
[Service]
ExecStart=/bin/bash /run/wallace-test/shell
StandardInput=tty-force
StandardOutput=tty
TTYPath=/dev/ttyAMA0
Restart=always
UNIT
    if [ -n "$SLOW" ]; then  # systemd gives a disk 90 s to appear, which emulation can miss. The watcher copies it for the real root.
        mkdir -p $t/etc/systemd/system.conf.d
        printf '[Manager]\nDefaultTimeoutStartSec=30min\nDefaultDeviceTimeoutSec=30min\n' > $t/etc/systemd/system.conf.d/99-wallace-test.conf
        # Plymouth gives a screen 8 s to appear and then draws text instead of the splash. Its file is the image's, so this goes behind it.
        mkdir -p /tmp/late/usr/share/plymouth
        printf '[Daemon]\nTheme=bgrt\nShowDelay=0\nDeviceTimeout=1800\n' > /tmp/late/usr/share/plymouth/plymouthd.defaults
        bsdtar --format newc -cf /out/late.cpio -C /tmp/late usr/share/plymouth/plymouthd.defaults
    fi
    bsdtar --format newc -cf /out/test.cpio -C $t .
    truncate -s %512 /out/test.cpio
}

around() {  # <initramfs> <result>: the test's files in front of it, and behind it what must win over its own
    cat /out/test.cpio "$1" > "$2"; [ ! -e /out/late.cpio ] || { truncate -s %512 "$2"; cat /out/late.cpio >> "$2"; }
}

boot_files() {  # <ESP>: kernel, initramfs and menu for QEMU, with the test initramfs in front
    local kernel
    kernel=$(ls -d "$1"/Aurora/limine/*/); [ "$(echo "$kernel" | wc -l)" = 1 ] || { echo "not exactly one kernel on the ESP" >&2; return 1; }
    cp "$kernel/Image" /out/Image; cp "$1/limine.conf" /out/
    around "$kernel/initramfs.img" /out/initrd
}

prepare() {
    [ /in/image.json -ef /out/image.json ] || cp /in/image.json /out/   # --step has one folder for both
    with_mount /in/root.img ro,rescue=nologreplay,subvol=root collect
    initramfs
}

read_esp() {  # <disk>
    local esp; esp=$(json efi_bytes)
    rm -f /tmp/esp.img
    dd if="$1" of=/tmp/esp.img bs=1M iflag=skip_bytes,count_bytes skip=$(($(start_of "$1" 0) * 4096)) count="$esp" conv=sparse status=none
    truncate -s "$esp" /tmp/esp.img
}

refresh() {  # <disk name>: what this disk would boot now; setup rebuilds the initramfs with the chosen keymap
    read_esp "/out/$1"; SECTOR=4096 with_mount /tmp/esp.img ro boot_files /mnt/i
}

assemble() {  # <disk name>: partitions as the installer makes them, the root one 1 GiB larger than the image
    local disk=/out/$1 esp boot root
    esp=$(json efi_bytes); boot=$(stat -c %s /in/boot.img); root=$(stat -c %s /in/root.img)
    truncate -s $((esp + boot + root + (1 << 30) + (32 << 20))) "$disk"
    printf 'label: gpt\nfirst-lba: 2048\nsize=%s,type=U,uuid=%s,name="EFI - WALLACE"\nsize=%s,type=L\nsize=%s,type=L\n' \
        $((esp / 4096)) "$ESP_PART" $((boot / 4096)) $(((root + (1 << 30)) / 4096)) | sfdisk -q --sector-size 4096 "$disk"
    truncate -s "$esp" /tmp/esp.img
    mkfs.vfat -F32 -S 4096 -i "$(json efi_volume_id)" -n EFI /tmp/esp.img > /dev/null 2>&1
    SECTOR=4096 with_mount /tmp/esp.img rw fill_esp
    dd if=/tmp/esp.img of="$disk" bs=4096 seek="$(start_of "$disk" 0)" conv=sparse,notrunc status=none
    SECTOR=4096 with_mount /tmp/esp.img ro boot_files /mnt/i
    dd if=/in/boot.img of="$disk" bs=1M oflag=seek_bytes seek=$(($(start_of "$disk" 1) * 4096)) conv=sparse,notrunc status=none
    dd if=/in/root.img of="$disk" bs=1M oflag=seek_bytes seek=$(($(start_of "$disk" 2) * 4096)) conv=sparse,notrunc status=none
}

add_to_menu() {  # [seconds]
    local uki vma menu=/mnt/i/limine.conf
    if ! grep -q wallace-test.cpio $menu; then   # not there, or the installed system has written its menu again
        echo '# wallace-test.cpio' >> $menu
        cp /out/test.cpio /mnt/i/wallace-test.cpio
        sed -i 's|^\( *\)module_path:.*|\1module_path: boot():/wallace-test.cpio\n&|' $menu
        for uki in /mnt/i/Aurora/limine/*/linux.efi /mnt/i/Wallace/snapshots/*/linux.efi; do
            [ -e "$uki" ] || continue
            vma=$(objdump -h "$uki" | awk '$2 == ".initrd" { print $4 }')
            objcopy --dump-section .initrd=/tmp/uki.initrd "$uki" /tmp/uki
            objcopy --remove-section .initrd "$uki" /tmp/uki
            around /tmp/uki.initrd /tmp/uki.both
            objcopy --add-section .initrd=/tmp/uki.both --change-section-vma ".initrd=0x$vma" /tmp/uki "$uki"
        done
        awk -v RS= '/protocol: linux/ { sub(/^\/[^\n]*/, "/Test: second entry"); sub(/cmdline: /, "&wallace.test=second "); gsub(/\n#[^\n]*/, ""); print "\n" $0; exit }' $menu > /tmp/second
        cat /tmp/second >> $menu
    fi
    [ -z "${1:-}" ] || sed -i "s/^timeout:.*/timeout: $1/" $menu
    cp $menu /out/limine-menu.conf
}

menu() {  # <disk name> [seconds]: the test initramfs in every entry of this disk's menu, one more entry, and time to choose
    local disk=/out/$1
    read_esp "$disk"
    SECTOR=4096 with_mount /tmp/esp.img rw add_to_menu "${2:-}"
    dd if=/tmp/esp.img of="$disk" bs=1M oflag=seek_bytes seek=$(($(start_of "$disk" 0) * 4096)) conv=notrunc status=none
}

dummy_root() {
    local m=/mnt/i/root/usr/lib/modules/0-test
    btrfs -q subvolume create /mnt/i/root; mkdir -p $m/kernel /mnt/i/root/etc
    printf 'KEYMAP=no-mac\n' > /mnt/i/root/etc/vconsole.conf
    printf 'kernel/virtio_pci.ko\nkernel/xhci-pci.ko\nkernel/usbhid.ko\n' > $m/modules.builtin
    printf 'kernel/nvme.ko.zst: kernel/nvme-core.ko.zst kernel/nvme-auth.ko.zst\nkernel/nvme-core.ko.zst: kernel/nvme-auth.ko.zst\nkernel/nvme-auth.ko.zst:\nkernel/hid-generic.ko.zst:\nkernel/virtio-gpu.ko.zst:\n' > $m/modules.dep
    touch $m/kernel/{nvme,nvme-core,nvme-auth,hid-generic,virtio-gpu}.ko.zst
}

dummy() {  # a stand-in for the finalize output, in /out/in
    local i=/out/in; mkdir -p $i/esp/Aurora/limine/linux-wallace $i/esp/EFI/BOOT
    echo kernel > $i/esp/Aurora/limine/linux-wallace/Image; echo initramfs > $i/esp/Aurora/limine/linux-wallace/initramfs.img
    printf 'timeout: 3\n\n/Wallace\n  protocol: linux\n  path: boot():/Aurora/limine/linux-wallace/Image\n  module_path: boot():/Aurora/limine/linux-wallace/initramfs.img\n  cmdline: root=UUID=x quiet\n' > $i/esp/limine.conf
    printf '{"installation_profile": "wallace-niri", "efi_bytes": %s, "efi_volume_id": "1234ABCD"}\n' $((512 << 20)) > $i/image.json
    truncate -s 32M /tmp/boot.img; mkfs.ext4 -q /tmp/boot.img
    truncate -s 256M /tmp/root.img; mkfs.btrfs -q -s 4096 -n 16384 /tmp/root.img
    with_mount /tmp/root.img rw dummy_root
    cp --sparse=always /tmp/boot.img /tmp/root.img $i/
}

failing() { false; true; }
look() { ls -R /mnt/i > /tmp/list; cat /mnt/i/omarchy/install.conf /mnt/i/limine.conf >> /tmp/list; }
self_check() {
    local disk=/out/disk.img n
    prepare; assemble disk.img; menu disk.img; menu disk.img 60
    set +e; ( with_mount /in/boot.img ro failing ); n=$?; set -e
    [ $n != 0 ] || { echo 'a failing step went unnoticed'; return 1; }
    sfdisk --sector-size 4096 --verify "$disk"
    [ "$(sfdisk --sector-size 4096 --part-uuid "$disk" 1 | tr A-F a-f)" = "$ESP_PART" ]
    cmp -n "$(stat -c %s /in/boot.img)" -i "$(($(start_of "$disk" 1) * 4096)):0" "$disk" /in/boot.img
    cmp -n "$(stat -c %s /in/root.img)" -i "$(($(start_of "$disk" 2) * 4096)):0" "$disk" /in/root.img
    n=$(sfdisk --sector-size 4096 -J "$disk" | python3 -c 'import json,sys; print(json.load(sys.stdin)["partitiontable"]["partitions"][2]["size"] * 4096)')
    [ "$n" = $(($(stat -c %s /in/root.img) + (1 << 30))) ]
    rm /out/initrd; refresh disk.img
    [ "$(blkid -p -s UUID -o value /tmp/esp.img)" = 1234-ABCD ]
    SECTOR=4096 with_mount /tmp/esp.img ro look
    for n in encrypt=1 initramfs.img 'module_path: boot():/wallace-test.cpio' 'timeout: 60' 'cmdline: wallace.test=second root='; do grep -qF "$n" /tmp/list || { echo "ESP: no $n"; return 1; }; done
    bsdtar -tf /out/test.cpio > /tmp/list
    [ "$(grep -o 'modules/.*ko.*' /tmp/list | sort | tr '\n' ' ')" = "modules/11-nvme-auth.ko.zst modules/12-nvme-core.ko.zst modules/13-nvme.ko.zst modules/14-hid-generic.ko.zst modules/15-virtio-gpu.ko.zst " ]
    grep -q sysinit.target.wants/wallace-test.service /tmp/list
    [ "$(tail -c +$(($(stat -c %s /out/test.cpio) + 1)) /out/initrd | head -c 9)" = initramfs ] && [ "$(cat /out/keymap)" = no-mac ]
}

case ${1:-} in
    prepare|assemble|refresh|menu|dummy|self_check)
        # On Linux what root makes here is root's, and QEMU runs as you. The Mac's podman maps the owner itself.
        if [ -f /run/.containerenv ] || [ -f /.dockerenv ]; then trap '[ -z "$OWNER" ] || chown -R "$OWNER" /out' EXIT; nodes; "$@"; exit; fi ;;
esac

# ---- On the host -----------------------------------------------------------------------------------------------------
if [ "${1:-}" = --self-check ]; then
    OUT=$(mktemp -d "${TMPDIR:-/tmp}/wallace-test-image.XXXXXX"); trap 'echo "left for a look: $OUT" >&2' ERR
    mkdir "$OUT/in"; IN=$OUT/in
    in_container dummy; in_container self_check
    python3 -I "$HERE/test_image_vm.py" --self-check "$OUT" "$ESP_PART"
    rm -r "$OUT"
    echo "test-image self-check: passed (no image was booted)"
    exit
fi
if [ "${1:-}" = --step ]; then OUT=$2; IN=$2; shift 2; in_container "$@"; exit; fi   # test_image_vm.py, between two boots
if [ "${1:-}" = --disk ]; then   # <unpacked image> <work dir> <name>: only make the disk; test-wallace-update-image.py uses it
    IN=$(cd "$2" && pwd); OUT=$(cd "$3" && pwd); in_container prepare; in_container assemble "$4"; exit
fi
[ $# -ge 2 ] || { sed -n '2,/^set -/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 2; }
IN=$(cd "$1" && pwd); [ ! -e "$2" ] || { echo "refusing: $2 exists" >&2; exit 1; }
mkdir -p "$2"; OUT=$(cd "$2" && pwd); shift 2
[ $# -gt 0 ] || set -- first menu rescue de cut
in_container prepare
failed=0 runs="$*"
drive() { python3 -I "$HERE/test_image_vm.py" "$OUT" "$ESP_PART" "$1" "$OUT/$2.img" || failed=1; }
gone() { : > "$1"; rm "$1"; }   # emptied first: Docker's machine on a Mac keeps deleted files open, and their space
for run in "$@"; do
    shift
    case $run in
        first|de|cut) in_container assemble "$run.img"; drive "$run" "$run" ;;
        menu|rescue) [ -f "$OUT/first.img" ] || { echo "$run needs first before it" >&2; exit 2; }
              drive $run first ;;
        *) echo "unknown run: $run" >&2; exit 2 ;;
    esac
    [ $failed = 0 ] || { echo "test-image: $run FAILED; its disk and logs are in $OUT" >&2; exit 1; }
    # An encrypted disk is 15 GB: never two at once.
    case $run in de|cut) gone "$OUT/$run.img" ;; *) case " $* " in *" menu "*|*" rescue "*) ;; *) gone "$OUT/first.img" ;; esac ;; esac
done
echo "test-image: passed: $runs"
