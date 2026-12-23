#!/usr/bin/env bash
# Build the mesa-aurora packages in the ALARM build container (scripts/containers/alarm-build.sh), on AArch64 Linux.
#   scripts/pkg/mesa-aurora/build.sh <out-dir>     # e.g. /mnt/work/pkgbuild/out1
# The build tree is always /build/mesa inside the container and SOURCE_DATE_EPOCH is the commit time, so two
# runs can be compared byte for byte.
set -euo pipefail
HERE=$(dirname "$(realpath "$0")")
OUT=$(realpath -m "${1:?out-dir}")
W=${W:-/mnt/work/pkgbuild}
TAG=${TAG:-localhost/wallace-alarm-build:20260805}
unset DOCKER_CONFIG
mkdir -p "$OUT"; podman unshare rm -rf "$OUT/build"; mkdir -p "$OUT/build"  # build/ ends up owned by the container user
cp "$HERE/PKGBUILD" "$OUT/build/"
cp "$W"/mesa-8ac88a263afc40ade915c7dfa2f0399f2e4b5558.tar.gz "$OUT/build/" 2>/dev/null || true
podman run --rm --security-opt seccomp="$HERE/../../containers/seccomp-podman344-fchmodat2.json" \
    -v "$OUT/build:/build/mesa" -v "$OUT:/out" -e SOURCE_DATE_EPOCH=1794076135 "$TAG" bash -c '
set -euo pipefail
cd /build/mesa
. ./PKGBUILD
pacman -S --noconfirm --needed "${makedepends[@]}" >/dev/null
chown -R build: /build/mesa
su -s /bin/bash build -c "set -o pipefail; cd /build/mesa && PACKAGER=\"Wallace <wallace@t6040-kbuild>\" MAKEFLAGS=-j2 nice -n 10 makepkg --noconfirm --nodeps 2>&1 | tail -40"
cp /build/mesa/*.pkg.tar.* /out/
'
(cd "$OUT" && sha256sum *.pkg.tar.* | tee SHA256SUMS)
