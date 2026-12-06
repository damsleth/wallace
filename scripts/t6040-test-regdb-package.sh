#!/bin/sh
# Host-only fixtures for the pinned package, initramfs install and root checks.
# Usage: sh scripts/t6040-test-regdb-package.sh; no lease, scratch files only.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
CHECK=$ROOT/scripts/t6040-regdb-package.sh
TMP=$(mktemp -d "${TMPDIR:-/tmp}/regdb-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
mkdir -p "$TMP/pkg/usr/lib/firmware" "$TMP/root"
fw=$TMP/pkg/usr/lib/firmware
printf 'fixture database\n' > "$fw/regulatory.db"
printf 'fixture signature\n' > "$fw/regulatory.db.p7s"
chmod 0644 "$fw"/regulatory.db*
(cd "$fw" && sha256sum regulatory.db regulatory.db.p7s) > "$TMP/manifest"
pack() { (cd "$TMP/pkg" && bsdtar -cf "$TMP/pkg.tar" usr/lib/firmware); sha=$(sha256sum "$TMP/pkg.tar" | cut -d' ' -f1); }
check() { sh "$CHECK" "$TMP/pkg.tar" "$sha" "$TMP/manifest" "$@"; }
expect_failure() { if "$@" > /dev/null 2>&1; then echo "unexpected success: $*" >&2; exit 1; fi; }
pack
check install "$TMP/root" > "$TMP/result"
cmp "$TMP/manifest" "$TMP/result"
check verify "$TMP/root" > /dev/null
python3 "$ROOT/scripts/reproducible-newc.py" "$TMP/root" | gzip -n > "$TMP/initramfs.cpio.gz"
mkdir "$TMP/unpacked"
gzip -dc "$TMP/initramfs.cpio.gz" | bsdtar -xpf - -C "$TMP/unpacked"
check verify "$TMP/unpacked" > /dev/null
rm "$TMP/root/regulatory.db"
expect_failure check verify "$TMP/root"
check install "$TMP/root" > /dev/null
printf 'another database\n' > "$TMP/root/regulatory.db"
expect_failure check verify "$TMP/root"
check install "$TMP/root" > /dev/null
rm "$TMP/root/regulatory.db.p7s"
expect_failure check verify "$TMP/root"
check install "$TMP/root" > /dev/null
printf 'another signature\n' > "$TMP/root/regulatory.db.p7s"
expect_failure check verify "$TMP/root"
check install "$TMP/root" > /dev/null
chmod 0600 "$TMP/root/regulatory.db"
expect_failure check verify "$TMP/root"
check install "$TMP/root" > /dev/null
rm "$TMP/root/regulatory.db"
ln -s "$fw/regulatory.db" "$TMP/root/regulatory.db"
expect_failure check verify "$TMP/root"
rm "$TMP/root/regulatory.db"
check install "$TMP/root" > /dev/null
mkdir -p "$TMP/root/updates"
cp "$fw/regulatory.db" "$TMP/root/updates/regulatory.db"
expect_failure check verify "$TMP/root"
expect_failure check install "$TMP/root"
rm "$TMP/root/updates/regulatory.db"
mkdir "$TMP/alternate"
cp "$fw/regulatory.db.p7s" "$TMP/alternate/regulatory.db.p7s"
ln -s "$TMP/alternate" "$TMP/root/vendor"
expect_failure check verify "$TMP/root"
rm "$TMP/root/vendor"
expect_failure sh "$CHECK" "$TMP/pkg.tar" 0000000000000000000000000000000000000000000000000000000000000000 "$TMP/manifest" verify "$TMP/root"
rm "$fw/regulatory.db"
pack
expect_failure check install "$TMP/root"
printf 'fixture database\n' > "$fw/regulatory.db"
chmod 0644 "$fw/regulatory.db"
rm "$fw/regulatory.db.p7s"
pack
expect_failure check install "$TMP/root"
printf 'another signature\n' > "$fw/regulatory.db.p7s"
chmod 0644 "$fw/regulatory.db.p7s"
pack
expect_failure check install "$TMP/root"
# Rejected packages must not alter an already installed pair.
(cd "$TMP/root" && sha256sum regulatory.db regulatory.db.p7s) | cmp - "$TMP/manifest"
printf 'fixture signature\n' > "$fw/regulatory.db.p7s"
chmod 0600 "$fw/regulatory.db.p7s"
pack
expect_failure check install "$TMP/root"
echo 'regdb package fixtures: PASS'
