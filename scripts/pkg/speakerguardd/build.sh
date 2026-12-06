#!/usr/bin/env bash
# Build the speakerguardd v2 package in the ALARM build container (scripts/containers/alarm-build.sh), on BUILDHOST.
#   scripts/pkg/speakerguardd/build.sh <out-dir>     # e.g. /mnt/work/pkgbuild/sgd-out1, then sgd-out2
# Same pattern as scripts/pkg/mesa-aurora/build.sh: the build tree is always /build/speakerguardd inside the
# container and SOURCE_DATE_EPOCH is the pinned commit's time, so two runs can be compared byte for byte.
# makepkg runs check() (cargo test --workspace --release plus the session script tests); a failing test fails the
# build. Network is needed once, for the source tarball and `cargo fetch --locked` in prepare().
set -euo pipefail
HERE=$(dirname "$(realpath "$0")")
OUT=$(realpath -m "${1:?out-dir}")
TAG=${TAG:-localhost/wallace-alarm-build:20260805}
unset DOCKER_CONFIG
mkdir -p "$OUT"; podman unshare rm -rf "$OUT/build"; mkdir -p "$OUT/build"  # build/ ends up owned by the container user
cp "$HERE/PKGBUILD" "$OUT/build/"
podman run --rm --security-opt seccomp="$HERE/../../containers/seccomp-podman344-fchmodat2.json" \
    -v "$OUT/build:/build/speakerguardd" -v "$OUT:/out" -e SOURCE_DATE_EPOCH=1794177087 "$TAG" bash -c '
set -euo pipefail
cd /build/speakerguardd
. ./PKGBUILD
pacman -S --noconfirm --needed "${makedepends[@]}" python >/dev/null
chown -R build: /build/speakerguardd
su -s /bin/bash build -c "set -o pipefail; cd /build/speakerguardd && PACKAGER=\"Wallace <wallace@t6040-kbuild>\" CARGO_HOME=/build/speakerguardd/.cargo-home MAKEFLAGS=-j2 nice -n 10 makepkg --noconfirm --nodeps 2>&1 | tail -60"
cp /build/speakerguardd/*.pkg.tar.* /out/
'
(cd "$OUT" && sha256sum *.pkg.tar.* | tee SHA256SUMS)
