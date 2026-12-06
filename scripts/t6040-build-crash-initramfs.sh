#!/usr/bin/env bash
# Build the crash-kernel initramfs (tickets 5026, 5041): static busybox, the crash /init
# (scripts/t6040-crash-init), vmcore-dmesg with its musl loader, and the Norwegian keymap.
# No chroot or container: the files come straight out of pinned Alpine v3.24 aarch64 apks.
# Builds twice, refuses unless both are byte-identical, then runs the image preflight.
#
#   FETCH=1 scripts/t6040-build-crash-initramfs.sh     # download missing apks first
#
# gzip implementations differ, so a Mac build and a Linux build may not be byte-identical
# to each other; each host reproduces itself. Stage the result in /Volumes/linux/wallace-crash/.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=${OUT:-$HOME/code/linux-build-out}
DEST=${DEST:-$OUT/wallace-crash/initramfs-crash.cpio.gz}
APKDIR=${APKDIR:-$OUT/crash-apks-v3.24-aarch64}
MIRROR=${MIRROR:-https://dl-cdn.alpinelinux.org/alpine/v3.24}
# name, repo, sha256 (checked 2026-11-03 against the v3.24 aarch64 index).
APKS="busybox-static-1.37.0-r31.apk main 965777e06b94bf11981d5f4ecdfcd577879f4b0dda544294d1dd3f72b217bc75
kexec-tools-2.0.32-r2.apk community bd8b6951f862af1123972b521c355c655b7a2f40c2bf9cfe700edd590a101c94
musl-1.2.6-r3.apk main 2e17864102278d9049c3a56f1bceed9e8cf287065617e579325123443daed8a5"
# Norwegian console keymap. MANDATORY in every image, no exceptions (AGENTS.md); the same
# pinned file as the other initramfs builders.
KEYMAP=${KEYMAP:-$OUT/no-latin1.bmap}
KEYMAP_PIN=606ecd98f83b72983f3cd35976df939dc9c7187283703736a81e89b65aee85a8
KEYMAP_SHA256=${KEYMAP_SHA256:-$KEYMAP_PIN}

sha256() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
check() { [ "$(sha256 "$1")" = "$2" ] || { echo "sha256 mismatch: $1" >&2; exit 1; }; }

mkdir -p "$APKDIR" "$(dirname "$DEST")"
while read -r name repo sum; do
    if [ ! -f "$APKDIR/$name" ]; then
        [ "${FETCH:-0}" = 1 ] || { echo "missing $APKDIR/$name (FETCH=1 downloads it)" >&2; exit 1; }
        curl -fsS -o "$APKDIR/$name.part" "$MIRROR/$repo/aarch64/$name"
        mv "$APKDIR/$name.part" "$APKDIR/$name"
    fi
    check "$APKDIR/$name" "$sum"
done <<<"$APKS"
[ -f "$KEYMAP" ] || { echo "missing Norwegian keymap: $KEYMAP" >&2; exit 1; }
check "$KEYMAP" "$KEYMAP_SHA256"
[ "$KEYMAP_SHA256" = "$KEYMAP_PIN" ] || {
    echo "WARNING: KEYMAP_SHA256 overrides the pinned keymap; this image is for host tests only, never stage it" >&2
}

WORK=$(mktemp -d "${TMPDIR:-/tmp}/crash-initramfs.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
# Alpine apks are concatenated gzip members; gzip -dc reads them all.
for name in $(cut -d' ' -f1 <<<"$APKS"); do
    mkdir -p "$WORK/apk/$name"
    gzip -dc "$APKDIR/$name" | tar -xf - -C "$WORK/apk/$name" 2>/dev/null
done

build() {
    local t=$WORK/tree-$1
    install -d -m 0755 "$t" "$t/bin" "$t/dev" "$t/etc" "$t/lib" "$t/proc" "$t/run" "$t/sys" \
        "$t/usr" "$t/usr/sbin"
    install -m 0755 "$ROOT/scripts/t6040-crash-init" "$t/init"
    install -m 0755 "$WORK/apk/busybox-static-1.37.0-r31.apk/bin/busybox.static" "$t/bin/busybox"
    install -m 0755 "$WORK/apk/kexec-tools-2.0.32-r2.apk/usr/sbin/vmcore-dmesg" "$t/usr/sbin/vmcore-dmesg"
    install -m 0755 "$WORK/apk/musl-1.2.6-r3.apk/lib/ld-musl-aarch64.so.1" "$t/lib/ld-musl-aarch64.so.1"
    ln -s ld-musl-aarch64.so.1 "$t/lib/libc.musl-aarch64.so.1"
    install -m 0644 "$KEYMAP" "$t/etc/wallace-no.bmap"
    # Fixed symlink and root modes, so a macOS tree and a Linux tree archive the same way.
    python3 "$ROOT/scripts/reproducible-newc.py" --symlink-mode 777 --root-mode 755 "$t" |
        gzip -n -9 >"$WORK/initramfs-$1.cpio.gz"
}
build 1
build 2
cmp "$WORK/initramfs-1.cpio.gz" "$WORK/initramfs-2.cpio.gz" ||
    { echo "the two builds differ; refusing" >&2; exit 1; }
echo "two builds byte-identical"

LIST=$(gzip -dc "$WORK/initramfs-1.cpio.gz" | cpio -it 2>/dev/null)
for m in init bin/busybox etc/wallace-no.bmap usr/sbin/vmcore-dmesg lib/ld-musl-aarch64.so.1 \
         lib/libc.musl-aarch64.so.1; do
    grep -qx "./$m" <<<"$LIST" || { echo "missing member: $m" >&2; exit 1; }
done
# The crash initramfs must be able to do nothing but show the record: no kexec, no storage tools.
if grep -Eq '^\./(usr/)?s?bin/(kexec|fsck|mkfs|e2fsck|fdisk|dd)' <<<"$LIST"; then
    echo "crash initramfs carries a kexec or storage tool; refusing" >&2
    exit 1
fi

cp "$WORK/initramfs-1.cpio.gz" "$DEST"
"$ROOT/scripts/t6040-image-preflight.sh" --initramfs "$DEST"
echo "crash initramfs -> $DEST"
echo "sha256 $(sha256 "$DEST")  $(wc -c <"$DEST") B"
