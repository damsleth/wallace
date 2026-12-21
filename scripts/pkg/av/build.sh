#!/usr/bin/env bash
# Build one package of the Wallace AV set (speakers + camera userland, 2026-12-21) on an arm64 host in podman, in the
# ALARM container scripts/pkg/mesa-aurora-edge/build.sh made (localhost/wallace-alarm-build:edge20261218).
#   scripts/pkg/av/build.sh <pkg> <empty out-dir>   # <pkg>: a directory beside this script
#   scripts/pkg/av/build.sh repo <empty out-dir>    # python-cffi, python-pycparser, spandsp from today's ALARM repo
# Read-only on the repo; writes only <out-dir>. Needs network (sources, cargo crates, makedepends).
# Fixed build tree /build/<pkg> and one fixed SOURCE_DATE_EPOCH, so two runs can be compared with cmp.
# Next to each package it writes <pkg>.BUILDINFO, .PKGINFO, .files and .needed (every ELF's NEEDED sonames:
# compare them with scripts/t6040-arch-root.lock, because the root runs the 2026-11-11 package set while the
# container builds against today's ALARM).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
PKG=${1:?usage: build.sh <pkg>|repo <out-dir>}
OUT=${2:?out-dir}
BASE=localhost/wallace-alarm-build:edge20261218   # made by scripts/pkg/mesa-aurora-edge/build.sh
TAG=${TAG:-localhost/wallace-alarm-build:av20261221}
SDE=1797832655   # speakerguardd 8fda6b07's commit time, for every package
if ! podman image exists "$TAG"; then
    # The base plus one full upgrade (a bare -Sy on it left unsatisfiable dependencies). Every package of the set
    # is built against this one snapshot of ALARM.
    podman image exists "$BASE" || { echo "no $BASE: make it with scripts/pkg/mesa-aurora-edge/build.sh" >&2; exit 1; }
    podman rm -f alarm-prep-av 2>/dev/null || true
    podman run --name alarm-prep-av "$BASE" bash -c 'pacman -Syu --noconfirm >/dev/null && pacman -Scc --noconfirm >/dev/null'
    podman commit alarm-prep-av "$TAG"; podman rm alarm-prep-av
fi
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
[ -z "$(ls -A "$OUT")" ] || { echo "refusing: $OUT is not empty" >&2; exit 1; }
if [ "$PKG" = repo ]; then
    # python-cryptography's runtime dependencies, not in the root's lock (Python 3.14 and libffi.so.8 match it), and
    # spandsp 3.1.2: our pipewire-audio links libspandsp.so.4, the lock's spandsp 0.0.6 has .so.2 (only pipewire uses it).
    podman run --rm -v "$OUT:/out" "$TAG" bash -c '
set -euo pipefail
pacman -Sw --noconfirm --cachedir /out python-cffi python-pycparser spandsp >/dev/null
cd /out && for p in *.pkg.tar.*; do case $p in *.sig) continue;; esac
    mkdir -p /tmp/x && bsdtar -xf "$p" -C /tmp/x
    find /tmp/x -type f -exec readelf -d {} \; 2>/dev/null | sed -n "s/.*(NEEDED).*\[\(.*\)\]/\1/p" | sort -u > "${p%.pkg.tar.*}.needed"
    rm -rf /tmp/x; done'
else
    [ -f "$HERE/$PKG/PKGBUILD" ] || { echo "no $HERE/$PKG/PKGBUILD" >&2; exit 1; }
    mkdir "$OUT/src"; cp -R "$HERE/$PKG/." "$OUT/src/"
    podman run --rm -v "$OUT:/out" -e SOURCE_DATE_EPOCH=$SDE -e PKG="$PKG" "$TAG" bash -c '
set -euo pipefail
mkdir -p "/build/$PKG" && cp -R /out/src/. "/build/$PKG/"
cd "/build/$PKG"
. ./PKGBUILD
# makedepends and checkdepends, plus the runtime depends the repo has (for check()); Wallace-built ones are not.
want=("${makedepends[@]}" "${checkdepends[@]}")
for d in "${depends[@]}"; do n=${d%%[<>=]*}; pacman -Si "$n" >/dev/null 2>&1 && want+=("$n"); done
pacman -S --noconfirm --needed "${want[@]}" >/dev/null
chown -R build: "/build/$PKG"
su -s /bin/bash build -c "set -o pipefail; cd /build/$PKG && PACKAGER=\"Wallace <wallace@t6040-kbuild>\" CARGO_HOME=/build/$PKG/.cargo-home MAKEFLAGS=-j8 nice -n 10 makepkg --noconfirm --nodeps 2>&1 | tail -40"
cp /build/$PKG/*.pkg.tar.* /out/
cd /out && for p in *.pkg.tar.*; do b=${p%.pkg.tar.*}
    bsdtar -xOf "$p" .BUILDINFO > "$b.BUILDINFO"; bsdtar -xOf "$p" .PKGINFO > "$b.PKGINFO"
    bsdtar -tf "$p" | { grep -v "^\." || true; } | sort > "$b.files"   # metapackages list nothing
    mkdir -p /tmp/x && bsdtar -xf "$p" -C /tmp/x
    find /tmp/x -type f -exec readelf -d {} \; 2>/dev/null | sed -n "s/.*(NEEDED).*\[\(.*\)\]/\1/p" | sort -u > "$b.needed"
    rm -rf /tmp/x; done
pacman -Q > /out/container-pacman-Q.txt
'
    rm -rf "$OUT/src"
fi
(cd "$OUT" && shasum -a 256 *.pkg.tar.* | grep -v '\.sig$' | tee SHA256SUMS)
