#!/usr/bin/env bash
# Assemble a Wallace boot object on the Aurora 7.3 base, twice, then strict-verify and preflight it.
# Pieces: m1n1 af537009 (variant B, as 5034/bundle-2), the Aurora Image from t6040-kbuild-aurora.sh, the
# Wallace profile DTB, and the Aurora initramfs (inittab getty on ttyDC0; init accepts ttydc0 or ttyDC0).
#
#   usage: [M1N1=…] [EXTRA_BOOTARGS=…] t6040-aurora-object.sh <name> <Image> <dtb> <initramfs> [first|smp|smp-wfi]
#     first (default): nr_cpus=1 maxcpus=1 idle=nop  -- the first boot on this base
#     smp:             maxcpus=14 idle=nop           -- after "first" boots; Aurora's own M4 register-saving WFI
#                      is the next step (drop idle=nop, enable &cpuidle), not this one.
#     smp-wfi:         maxcpus=14, no idle=  -- that next step, minus &cpuidle (still DT-disabled): one variable at a time.
# Output: ~/code/linux-build-out/aurora73/stage/wallace-<name>/ with SHA256SUMS. Never enrolls anything.
set -euo pipefail
NAME=${1:?name}; IMAGE=${2:?Image}; DTB=${3:?dtb}; INITRAMFS=${4:?initramfs}; MODE=${5:-first}
WALLACE=$(cd "$(dirname "$0")/.." && pwd)
M1N1=${M1N1:-$HOME/code/linux-build-out/wallace-5034/m1n1.bin}
COMMON="nokaslr pd_ignore_unused clk_ignore_unused console=tty0 fbcon=font:TER16x32 ignore_loglevel printk.devkmsg=on console=ttyDC0 console=tty0 rdinit=/init"
case "$MODE" in
    first) BA="nr_cpus=1 maxcpus=1 idle=nop $COMMON" ;;
    smp)   BA="maxcpus=14 idle=nop $COMMON" ;;
    smp-wfi) BA="maxcpus=14 $COMMON" ;;  # no idle=: Aurora's default WFI with its M4 register/FP save (arch/arm64/kernel/idle.c)
    *) echo "mode must be first, smp or smp-wfi" >&2; exit 2 ;;
esac
# EXTRA_BOOTARGS (optional) is appended, e.g. "earlycon=dockchannel,0x50882c000" (the rig-proven DockChannel data block).
[ -n "${EXTRA_BOOTARGS:-}" ] && BA="$BA $EXTRA_BOOTARGS"
O=$HOME/code/linux-build-out/aurora73/stage/wallace-$NAME
rm -rf "$O"; mkdir -p "$O"
for b in 1 2; do
    python3 -I "$WALLACE/scripts/t6040-build-raw-object.py" "$O/wallace-$NAME.build$b.bin" --m1n1 "$M1N1" \
        --kernel "$IMAGE" --dtb "$DTB" --initramfs "$INITRAMFS" --bootargs "$BA" --kernel-output "$O/Image.gz" --force >/dev/null
done
cmp "$O/wallace-$NAME.build1.bin" "$O/wallace-$NAME.build2.bin"
rm "$O/wallace-$NAME.build2.bin"
cp "$M1N1" "$O/m1n1.bin"; cp "$DTB" "$O/board.dtb"; cp "$INITRAMFS" "$O/initramfs.cpio.gz"; printf '%s\n' "$BA" > "$O/bootargs.txt"
python3 "$WALLACE/scripts/t6040-raw-object-verify.py" --strict --m1n1 "$O/m1n1.bin" --kernel "$O/Image.gz" --dtb "$O/board.dtb" \
    --initramfs "$O/initramfs.cpio.gz" --expect-bootargs "$BA" "$O/wallace-$NAME.build1.bin" >/dev/null
"$WALLACE/scripts/t6040-image-preflight.sh" --kernel "$IMAGE" --initramfs "$O/initramfs.cpio.gz" --object "$O/wallace-$NAME.build1.bin" \
    --bootargs "$BA" --m1n1 "$O/m1n1.bin" | tail -3
(cd "$O" && sha256sum m1n1.bin board.dtb initramfs.cpio.gz bootargs.txt Image.gz "wallace-$NAME.build1.bin" > SHA256SUMS)
sha256sum "$O/wallace-$NAME.build1.bin"
