#!/usr/bin/env python3
"""Generate scripts/t6040-nvmeroot-init from scripts/t6040-sdroot-init.

The NVMe daily root (ticket 5005) is the proven SD root with one change: the
SD/GL9755 identity gates are replaced by the internal-SSD pins of probe 5001
(evidence/2026-10-25-t6040-5001-exfat-linux-identity.md). Generating it keeps
the shutdown tmpfs, dirty-flag repair, keymap and helper logic identical, and
makes the delta reviewable as exactly this script.
"""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
ROOT_UUID = '00000000-0000-4000-8000-000000000001'
ROOT_BYTES = 17179869184   # 16 GiB ext4 wallace-root.img, as built; the minimum accepted size
ROOT_MAX_BYTES = 137438953472   # 128 GiB: sanity cap for growing the image in place (resize2fs)

GATE = r'''# Internal SSD: wait for the namespace, then apply the probe-5001 pins
# (evidence/2026-10-25-t6040-5001-exfat-linux-identity.md) before any write.
n=0
while [ ! -b "$PART" ] && [ "$n" -lt 30 ]; do
    "$BB" sleep 1
    n=$((n + 1))
done
[ -b "$PART" ] || stop "$PART did not appear after ${n}s"
n=0
while { [ ! -b /dev/nvme0n2 ] || [ ! -b /dev/nvme0n3 ]; } && [ "$n" -lt 10 ]; do
    "$BB" sleep 1
    n=$((n + 1))
done
ns_size() { "$BB" cat "/sys/block/$1/size" 2>/dev/null; }
[ ! -e /dev/nvme1 ] || stop "unexpected second NVMe controller"
[ "$(ns_size nvme0n1)" = 1954210120 ] && [ "$(ns_size nvme0n2)" = 6144 ] &&
    [ "$(ns_size nvme0n3)" = 262144 ] && [ ! -e /dev/nvme0n4 ] ||
    stop "unexpected NVMe namespace topology"
case "$("$BB" cat /sys/class/nvme/nvme0/transport):$("$BB" cat /sys/class/nvme/nvme0/model)" in
    apple-nvme:APPLE\ SSD\ AP1024Z*) ;;
    *) stop "unexpected NVMe controller identity" ;;
esac
# Every partition and namespace except the root container is read-only.
for d in /dev/nvme0n1p1 /dev/nvme0n1p2 /dev/nvme0n1p4 /dev/nvme0n2 /dev/nvme0n3; do
    [ -b "$d" ] || stop "missing $d"
    "$BB" blockdev --setro "$d" || stop "cannot set $d read-only"
done
[ ! -e /dev/nvme0n1p5 ] || stop "unexpected fifth partition"
nhex() { "$BB" dd if="$1" bs=1 skip="$2" count="$3" 2>/dev/null | "$BB" hexdump -v -e '1/1 "%02x"'; }
[ "$("$BB" cat /sys/block/nvme0n1/nvme0n1p3/start)" = 1586917376 ] || stop "p3 start mismatch"
[ "$("$BB" cat /sys/block/nvme0n1/nvme0n1p3/size)" = 356806656 ] || stop "p3 size mismatch"
[ "$("$BB" cat /sys/block/nvme0n1/queue/logical_block_size)" = 4096 ] || stop "unexpected logical block size"
# GPT entry array at LBA 2 (byte 8192); p3 is slot 2 (+256).
[ "$(nhex /dev/nvme0n1 8448 16)" = a2a0d0ebe5b9334487c068b6b72699c7 ] || stop "p3 GPT type is not Microsoft Basic Data"
[ "$(nhex /dev/nvme0n1 8464 16)" = dba60dea3529cb49a996b982dd646f24 ] || stop "p3 GPT unique GUID mismatch"
[ "$(nhex /dev/nvme0n1 8480 16)" = 00ced20b00000000ff5b7b0e00000000 ] || stop "p3 GPT LBA range mismatch"
[ "$("$BB" dd if="$PART" bs=1 skip=3 count=8 2>/dev/null)" = "EXFAT   " ] || stop "p3 is not exFAT"
[ "$(nhex "$PART" 100 4)" = cdab3412 ] || stop "exFAT serial is not 0x1234abcd"
[ "$(nhex "$PART" 7733248 12)" = 83056c0069006e0075007800 ] || stop 'exFAT label is not "linux"'
say "NVMe exFAT linux partition pinned (p3, serial 1234abcd)"
# ANS2 rejects NVMe Flush (5006): run the SSD write-through so the kernel never
# issues one. Recent writes then reach flash at the controller shutdown that
# the PID-1 shutdown's reboot/poweroff triggers (211 r3).
# Opt-in (CJ, 2026-11-02): wallace.writeback=1 on the kernel command line selects
# "write back", for kernels whose NVMe Flush is accepted (fwabi, dma_flags 0; 5047).
# Default stays write through, so an object whose bootargs do not name it, or a
# kernel where Flush is rejected, behaves exactly as before.
WC="write through"
case " $("$BB" cat /proc/cmdline) " in
*" wallace.writeback=1 "*) WC="write back" ;;
esac
echo "$WC" >/sys/block/nvme0n1/queue/write_cache 2>/dev/null
[ "$("$BB" cat /sys/block/nvme0n1/queue/write_cache)" = "$WC" ] ||
    stop "cannot set the NVMe write cache to $WC"
say "NVMe write_cache=$WC"

'''

NVME_EXTRA = r'''# Trackpad firmware: dockchannel-hid requests it on first open, after
# switch_root, so the new root must carry the pinned blob (ticket 230).
TPMTFW=/lib/firmware/apple/tpmtfw-j614s.bin
TPMTFW_SHA256=a1f4131d0cb7caf6fa15b19f47725458a6d7b0e3a34f15169339d5541663d9e2
if [ "$("$BB" sha256sum "$TPMTFW" 2>/dev/null | "$BB" cut -d' ' -f1)" = "$TPMTFW_SHA256" ]; then
    if ! "$BB" cmp -s "$TPMTFW" "/newroot$TPMTFW"; then
        "$BB" mkdir -p /newroot/lib/firmware/apple &&
        "$BB" cp "$TPMTFW" "/newroot$TPMTFW" &&
        "$BB" chmod 0644 "/newroot$TPMTFW" &&
        say "installed the trackpad firmware on the new root"
    fi
else
    say "WARNING: trackpad firmware missing or wrong hash in the initramfs"
fi

# reboot/poweroff must take the clean PID-1 path (powerctl -> SIGQUIT ->
# ::restart -> /run/initramfs/shutdown), not BusyBox's direct reboot.
# On a systemd root (5048) the links would shadow systemd's own reboot/poweroff on
# PATH, and systemd-shutdown already hands over to /run/initramfs/shutdown: remove them.
for name in reboot poweroff; do
    link=$("$BB" readlink "/newroot/usr/local/sbin/$name" 2>/dev/null)
    if [ "$SYSTEMD" = 1 ]; then
        [ "$link" != t6040-sdroot-powerctl ] || { "$BB" rm -f "/newroot/usr/local/sbin/$name" &&
            say "removed the powerctl $name link (systemd root)"; }
    elif [ "$link" != t6040-sdroot-powerctl ]; then
        "$BB" ln -sf t6040-sdroot-powerctl "/newroot/usr/local/sbin/$name" &&
        say "linked /usr/local/sbin/$name to t6040-sdroot-powerctl"
    fi
done

'''


# The exFAT partition is named "linux" on macOS, so the NVMe root exposes it at /mnt/linux and keeps
# /mnt/sd as a compatibility symlink for the scripts and docs that still say /mnt/sd (2026-11-01).
# Earlier images hold an empty /mnt/sd mountpoint directory, and CJ made a /mnt/linux -> /mnt/sd
# symlink on 2026-10-30; both are converted here, and anything unexpected stops the boot before any
# mount is made.
MNT_LINUX = r'''"$BB" mkdir -p /newroot/run
# The partition is named "linux" on macOS: expose it at /mnt/linux, and keep /mnt/sd as a symlink to it.
[ ! -L /newroot/mnt/linux ] || "$BB" rm -f /newroot/mnt/linux
"$BB" mkdir -p /newroot/mnt/linux || { cleanup_root; stop "cannot create /mnt/linux on the root"; }
if [ "$("$BB" readlink /newroot/mnt/sd 2>/dev/null)" != linux ]; then
    [ ! -L /newroot/mnt/sd ] || "$BB" rm -f /newroot/mnt/sd
    "$BB" rmdir /newroot/mnt/sd 2>/dev/null || true
    [ ! -e /newroot/mnt/sd ] ||
        { cleanup_root; stop "/mnt/sd on the root is neither a symlink nor an empty directory"; }
    "$BB" ln -s linux /newroot/mnt/sd || { cleanup_root; stop "cannot create the /mnt/sd symlink"; }
fi
'''


# Image size gate for the NVMe root (2026-11-01). The SD root keeps the exact-size test. Here the file may
# have been grown in place with resize2fs: accept whole MiB between the as-built size and ROOT_MAX_BYTES.
# A file larger than its ext4 filesystem is harmless (the extra space is simply unused), so growing the
# file first and resizing the filesystem afterwards is a safe order across a reboot.
SIZE_GATE = r'''IMG_BYTES=$("$BB" stat -c %s "$IMG" 2>/dev/null || true)
IMG_OK=0
case "$IMG_BYTES" in
    ''|*[!0-9]*) ;;
    *)
        if [ "$IMG_BYTES" -ge "$ROOT_BYTES" ] && [ "$IMG_BYTES" -le "$ROOT_MAX_BYTES" ] &&
            [ $((IMG_BYTES % 1048576)) -eq 0 ]; then
            IMG_OK=1
        fi
        ;;
esac
if [ "$IMG_OK" != 1 ]; then
    "$BB" umount /sd 2>/dev/null || true
    stop "$IMG has size '${IMG_BYTES:-unknown}', expected $ROOT_BYTES..$ROOT_MAX_BYTES in whole MiB"
fi
'''


# Ticket 5048: choose the root image by boot argument, so an Arch root can sit next to the
# Alpine one on the exFAT. Default unchanged; a name must be a plain *.img in the exFAT root.
ROOT_SELECT = r'''IMG_NAME=wallace-root.img
for a in $("$BB" cat /proc/cmdline); do
    case "$a" in wallace.root=*) IMG_NAME=${a#wallace.root=} ;; esac
done
case "$IMG_NAME" in
    ''|.*|*/*|*[!A-Za-z0-9._-]*|*[!.]img|*[!g]) "$BB" umount /sd 2>/dev/null || true
        stop "wallace.root='$IMG_NAME' is not a plain *.img name in the exFAT root" ;;
esac
case "$IMG_NAME" in *.img) ;; *) "$BB" umount /sd 2>/dev/null || true; stop "wallace.root='$IMG_NAME' must end in .img" ;; esac
IMG=/sd/$IMG_NAME
say "root image: $IMG_NAME"
'''
# Ticket 5048: is the new root's PID 1 systemd? Decides the BusyBox-only setup below.
SYSTEMD_DETECT = r'''SYSTEMD=0
case "$("$BB" chroot /newroot /bin/busybox readlink -f /sbin/init 2>/dev/null)" in
    */systemd) SYSTEMD=1; say "root init is systemd" ;;
esac
'''
# Ticket 5048: personal files live in wallace-home.img on the exFAT, mounted at /root on
# either root, so a root image can be rebuilt or swapped without losing them. Fail-open:
# a missing, foreign or unclean home image leaves /root on the root image and the boot
# continues. wallace.lan=0 skips it.
HOME_MOUNT = r'''HOME_IMG=/sd/wallace-home.img
HOME_UUID=00000000-0000-4000-8000-000000000004
HOME_LOOP=""
home_skip() {  # home_skip <reason>
    say "WARNING: $1; /root stays on the root image"
    [ -z "$HOME_LOOP" ] || "$BB" losetup -d "$HOME_LOOP" 2>/dev/null || true
    HOME_LOOP=""
}
case " $("$BB" cat /proc/cmdline) " in
*" wallace.lan=0 "*) say "wallace.lan=0: not mounting the home image" ;;
*)
    if [ ! -f "$HOME_IMG" ]; then
        say "no wallace-home.img; /root stays on the root image"
    else
        HOME_LOOP=$("$BB" losetup -f 2>/dev/null || true)
        if [ -z "$HOME_LOOP" ] || ! "$BB" losetup "$HOME_LOOP" "$HOME_IMG"; then
            HOME_LOOP=""; home_skip "cannot attach wallace-home.img"
        elif [ "$("$BB" findfs "UUID=$HOME_UUID" 2>/dev/null)" != "$HOME_LOOP" ]; then
            home_skip "wallace-home.img does not carry UUID $HOME_UUID"
        else
            HSTATE=$("$BB" dd if="$HOME_LOOP" bs=1 skip=1082 count=2 2>/dev/null | "$BB" od -An -tu2)
            HSTATE=${HSTATE##* }
            if [ "$HSTATE" != 1 ]; then
                home_skip "wallace-home.img is not clean (s_state=${HSTATE:-?})"
            elif ! "$BB" mkdir -p /newroot/root || ! "$BB" mount -t ext4 -o rw "$HOME_LOOP" /newroot/root; then
                home_skip "cannot mount wallace-home.img at /root"
            else
                say "home image mounted at /root ($HOME_LOOP)"
            fi
        fi
    fi ;;
esac
'''
# QEMU test variant (5048), written only with --qemu PATH and never shipped: the Apple NVMe
# identity pins become a virtio-disk check, the size floor drops to 2 GiB so test images stay
# small, and QEMU's PL011 console stands in for ttydc0. Everything else is the real init.
QEMU_GATE = r'''# QEMU TEST VARIANT ONLY: the M4's NVMe identity pins are replaced by a virtio check.
n=0
while [ ! -b "$PART" ] && [ "$n" -lt 30 ]; do
    "$BB" sleep 1
    n=$((n + 1))
done
[ -b "$PART" ] || stop "$PART did not appear after ${n}s"
[ "$("$BB" dd if="$PART" bs=1 skip=3 count=8 2>/dev/null)" = "EXFAT   " ] || stop "p3 is not exFAT"
say "QEMU test gate: $PART is exFAT"
WC="write through"
case " $("$BB" cat /proc/cmdline) " in
*" wallace.writeback=1 "*) WC="write back" ;;
esac
echo "$WC" >/sys/block/vda/queue/write_cache 2>/dev/null
[ "$("$BB" cat /sys/block/vda/queue/write_cache)" = "$WC" ] ||
    stop "cannot set the virtio write cache to $WC"
say "virtio write_cache=$WC"
'''
SMPTEST = r'''# Ticket 5047: SMP self-test after kexec (wallace.smptest=1): no storage, never returns.
case " $("$BB" cat /proc/cmdline) " in
*" wallace.smptest=1 "*)
    [ -x /etc/wallace-smptest ] && exec "$BB" sh /etc/wallace-smptest
    stop "wallace.smptest=1 but /etc/wallace-smptest is missing" ;;
esac

'''


def main():
    s = (ROOT / 't6040-sdroot-init').read_text()

    def sub(old, new):
        nonlocal s
        if s.count(old) != 1:
            raise SystemExit(f'expected exactly one occurrence of: {old[:60]!r}')
        s = s.replace(old, new)

    sub('# Fail-closed /init for the ticket-204 SD root.\n#\n'
        '# SD64 remains one exFAT partition. wallace-root.img is a 6 GiB ext4 image\n'
        '# used as /.',
        '# Fail-closed /init for the NVMe daily root (ticket 5005), generated from\n'
        '# t6040-sdroot-init by t6040-gen-nvmeroot-init.py; only the storage gates\n'
        '# differ. The exFAT "linux" partition (nvme0n1p3) holds wallace-root.img,\n'
        '# a 16 GiB ext4 image used as /.')
    sub('PART=/dev/mmcblk0p1\nPCI_DEV=/sys/bus/pci/devices/0000:02:00.0\n'
        'ROOT_UUID=00000000-0000-4000-8000-000000000003\nROOT_BYTES=6442450944\n',
        f'PART=/dev/nvme0n1p3\nROOT_UUID={ROOT_UUID}\nROOT_BYTES={ROOT_BYTES}\n'
        f'ROOT_MAX_BYTES={ROOT_MAX_BYTES}\n')
    # The image may be grown in place, so the strict "exactly 16 GiB" test becomes a range test. The
    # image's identity is still proven by the UUID and ext4 state checks that follow it.
    sub('IMG_BYTES=$("$BB" stat -c %s "$IMG" 2>/dev/null || true)\n'
        'if [ "$IMG_BYTES" != "$ROOT_BYTES" ]; then\n'
        '    "$BB" umount /sd 2>/dev/null || true\n'
        '    stop "$IMG has size \'${IMG_BYTES:-unknown}\', expected $ROOT_BYTES"\n'
        'fi\n',
        SIZE_GATE)
    start = s.index('# PCIe is enumerated asynchronously')
    end = s.index('# exFAT VolumeFlags is the little-endian word at byte 106')
    s = s[:start] + GATE + s[end:]
    for old, new in (('SD64 exFAT is dirty', 'linux exFAT is dirty'),
                     ('SD64 exFAT still dirty', 'linux exFAT still dirty'),
                     ('"SD64 did not mount as exFAT read-only"', '"linux exFAT did not mount read-only"'),
                     ('"SD64 read-only identity mount would not unmount"',
                      '"linux exFAT read-only identity mount would not unmount"'),
                     ('"SD64 did not mount as exFAT read-write"', '"linux exFAT did not mount read-write"'),
                     ('"cannot move SD64 under the shutdown tmpfs"', '"cannot move the linux exFAT under the shutdown tmpfs"'),
                     ('"cannot expose SD64 at /mnt/sd"', '"cannot expose the linux exFAT at /mnt/linux"'),
                     # Mount point: /mnt/linux, with /mnt/sd kept as a symlink (see MNT_LINUX).
                     ('"$BB" umount /newroot/mnt/sd 2>/dev/null || true',
                      '"$BB" umount /newroot/mnt/linux 2>/dev/null || true'),
                     ('"$BB" mkdir -p /newroot/run /newroot/mnt/sd\n', MNT_LINUX),
                     ('# as /mnt/sd during normal operation; shutdown removes that view before pivot.',
                      '# as /mnt/linux during normal operation (/mnt/sd is a symlink to it); shutdown\n'
                      '# removes that view before pivot.'),
                     ('"$BB" mount --bind /newroot/run/initramfs/sd /newroot/mnt/sd \\\n',
                      '"$BB" mount --bind /newroot/run/initramfs/sd /newroot/mnt/linux \\\n')):
        sub(old, new)
    # NVMe-root only (2026-10-25): the host-built root has neither the trackpad
    # firmware nor powerctl's reboot/poweroff names. dockchannel-hid loads the
    # firmware on first open, after switch_root, so it must be on the new root;
    # plain BusyBox reboot skips the PID-1 pivot and leaves the exFAT dirty.
    sub('# These genuinely cannot be repaired from here.\n', NVME_EXTRA +
        '# These genuinely cannot be repaired from here.\n')
    # 5048: root image by boot argument; systemd root detection; home image at /root.
    sub('IMG=/sd/wallace-root.img\n', ROOT_SELECT)
    sub('"$BB" mount -t ext4 -o rw "$LOOP" /newroot || { cleanup_root; stop "cannot mount the ext4 root"; }\n',
        '"$BB" mount -t ext4 -o rw "$LOOP" /newroot || { cleanup_root; stop "cannot mount the ext4 root"; }\n\n'
        + SYSTEMD_DETECT + '\n' + HOME_MOUNT)
    sub('for pair in \\\n    "/usr/local/sbin/t6040-sdroot-early-console',
        'if [ "$SYSTEMD" = 1 ]; then\n'
        '    say "systemd root: not installing the BusyBox inittab and t6040 helpers"\n'
        'else\nfor pair in \\\n    "/usr/local/sbin/t6040-sdroot-early-console')
    sub('    install_helper "$1" "$2" || { cleanup_root; stop "cannot install $1 onto the new root"; }\ndone\n',
        '    install_helper "$1" "$2" || { cleanup_root; stop "cannot install $1 onto the new root"; }\ndone\nfi\n')
    # cleanup_root must also release the home image before the root it is mounted on.
    sub('cleanup_root() {\n    "$BB" sync\n',
        'cleanup_root() {\n    "$BB" sync\n    "$BB" umount /newroot/root 2>/dev/null || true\n'
        '    [ -z "${HOME_LOOP:-}" ] || "$BB" losetup -d "$HOME_LOOP" 2>/dev/null || true\n')
    # Ticket 5047: a kexec'd kernel booted with wallace.smptest=1 runs the SMP idle self-test
    # instead of touching storage (kernel 2 has no SMC/MTP; the verdict goes to tty0/ttydc0).
    sub('    say "WARNING: /etc/wallace-no.bmap missing; console stays US"\nfi\n',
        '    say "WARNING: /etc/wallace-no.bmap missing; console stays US"\nfi\n\n' + SMPTEST)
    leftovers = [l for l in s.splitlines() if any(k in l for k in ('GL9755', 'mmcblk', 'PCI_DEV', 'SD64'))]
    if leftovers:
        raise SystemExit('SD-specific lines remain:\n' + '\n'.join(leftovers))
    out = ROOT / 't6040-nvmeroot-init'
    out.write_text(s)
    out.chmod(0o755)
    print(f'{out} written')

    if '--qemu' in sys.argv:
        q = s
        def qsub(old, new):
            nonlocal q
            if q.count(old) != 1:
                raise SystemExit(f'qemu: expected exactly one occurrence of: {old[:60]!r}')
            q = q.replace(old, new)
        qsub('#!/bin/busybox sh\n', '#!/bin/busybox sh\n# QEMU TEST VARIANT of t6040-nvmeroot-init (t6040-gen-nvmeroot-init.py --qemu). NEVER SHIP.\n')
        qsub('PART=/dev/nvme0n1p3\n', 'PART=/dev/vda3\n')
        qsub(f'ROOT_BYTES={ROOT_BYTES}\n', 'ROOT_BYTES=2147483648\n')
        qsub(GATE, QEMU_GATE)
        qsub('[ -c /newroot/dev/ttydc0 ] || [ -c /newroot/dev/ttyDC0 ] ||',
             '[ -c /newroot/dev/ttydc0 ] || [ -c /newroot/dev/ttyDC0 ] || [ -c /newroot/dev/ttyAMA0 ] ||')
        qout = Path(sys.argv[sys.argv.index('--qemu') + 1])
        qout.write_text(q)
        qout.chmod(0o755)
        print(f'{qout} written (QEMU test variant)')


if __name__ == '__main__':
    main()
