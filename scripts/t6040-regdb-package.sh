#!/bin/sh
# Validate a pinned wireless-regdb package and install or verify its pair.
# Usage: sh t6040-regdb-package.sh PACKAGE SHA256 MANIFEST install|verify FIRMWARE_DIR
# No lease. Writes a temporary directory, and FIRMWARE_DIR in install mode.
set -eu
[ "$#" -eq 5 ] || { echo "usage: $0 PACKAGE SHA256 MANIFEST install|verify FIRMWARE_DIR" >&2; exit 2; }
pkg=$1 expected=$2 manifest=$3 action=$4 dest=$5
case "$action" in install|verify) ;; *) echo "invalid action: $action" >&2; exit 2 ;; esac
case "$expected" in *[!0-9a-f]*|'') echo "invalid package SHA256" >&2; exit 2 ;; esac
[ "${#expected}" -eq 64 ] || { echo "invalid package SHA256" >&2; exit 2; }
[ "$(sha256sum "$pkg" | cut -d' ' -f1)" = "$expected" ] || { echo "regdb package hash mismatch: $pkg" >&2; exit 1; }
tmp=$(mktemp -d "${TMPDIR:-/tmp}/wallace-regdb.XXXXXX")
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
bsdtar -xpf "$pkg" -C "$tmp" usr/lib/firmware/regulatory.db usr/lib/firmware/regulatory.db.p7s
for name in regulatory.db regulatory.db.p7s; do
    src=$tmp/usr/lib/firmware/$name
    [ -s "$src" ] && [ -f "$src" ] && [ ! -L "$src" ] && [ -n "$(find "$src" -perm 0644 -print)" ] || {
        echo "invalid package member $name (expected nonempty regular file mode 0644)" >&2; exit 1; }
done
(cd "$tmp/usr/lib/firmware" && sha256sum regulatory.db regulatory.db.p7s) > "$tmp/manifest"
cmp -s "$manifest" "$tmp/manifest" || { echo "regdb package differs from file manifest" >&2; exit 1; }
if [ -d "$dest" ]; then
    shadow=$(find -L "$dest" -mindepth 2 \( -name regulatory.db -o -name regulatory.db.p7s \) -print)
    [ -z "$shadow" ] || { echo "regdb files in firmware subdirectories can shadow the pinned pair: $dest" >&2; exit 1; }
fi
if [ "$action" = install ]; then
    mkdir -p "$dest"
    for name in regulatory.db regulatory.db.p7s; do install -m 0644 "$tmp/usr/lib/firmware/$name" "$dest/$name"; done
fi
for name in regulatory.db regulatory.db.p7s; do
    file=$dest/$name
    [ -s "$file" ] && [ -f "$file" ] && [ ! -L "$file" ] && [ -n "$(find "$file" -perm 0644 -print)" ] && cmp -s "$tmp/usr/lib/firmware/$name" "$file" || {
        echo "missing, mismatched or wrong-mode regdb file: $file" >&2; exit 1; }
    printf '%s  %s\n' "$(sha256sum "$file" | cut -d' ' -f1)" "$name"
done
