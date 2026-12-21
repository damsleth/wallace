#!/usr/bin/env bash
# Build the edge Mesa packages (mesa + vulkan-aurora, aurora-wip 39a87856) on an arm64 host in podman, in an ALARM
# aarch64 container made from the pinned rootfs tarball (same sha256 as scripts/t6040-arch-root.lock).
#   scripts/pkg/mesa-aurora-edge/build.sh <out-dir>    # e.g. ~/code/linux-build-out/pkg/mesa-aurora-edge/out1
# W must hold ArchLinuxARM-aarch64-latest.tar.gz and the mesa source tarball (both sha256-checked).
# Fixed build tree /build/mesa and SOURCE_DATE_EPOCH = the commit time, so two runs can be compared byte for byte.
# Toolchain: makedepends come from today's ALARM repos (ALARM keeps no archive).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${1:?out-dir}
W=${W:-$HOME/code/linux-build-out/pkg/mesa-aurora-edge}
TAG=${TAG:-localhost/wallace-alarm-build:edge20261218}
T=ArchLinuxARM-aarch64-latest.tar.gz
TSHA=42a4eeaa038994ffd31fa173256ef2f0ef511358eeb41b9ea1f8626391b9b319
SRC=mesa-39a87856c31fff4844dc1265901514b4f02d2c23.tar.gz
SSHA=ef3eeb852da9014321dd9f3928a600699b0e78d7539249b921be2417ddf0e2d3
(cd "$W" && printf '%s  %s\n%s  %s\n' "$TSHA" "$T" "$SSHA" "$SRC" | shasum -a 256 -c -)
if ! podman image exists "$TAG"; then
    podman import --change 'CMD ["/bin/bash"]' "$W/$T" "$TAG"
    podman rm -f alarm-prep-edge 2>/dev/null || true
    podman run --name alarm-prep-edge "$TAG" bash -c 'sed -i "/^\[options\]/a DisableSandbox" /etc/pacman.conf && pacman-key --init && pacman-key --populate archlinuxarm && pacman -Syu --noconfirm --needed base-devel git && useradd -m build'
    podman commit alarm-prep-edge "$TAG"; podman rm alarm-prep-edge
fi
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
[ -z "$(ls "$OUT")" ] || { echo "refusing: $OUT is not empty" >&2; exit 1; }
cp "$HERE/PKGBUILD" "$W/$SRC" "$OUT/"
podman run --rm -v "$OUT:/out" -e SOURCE_DATE_EPOCH=1797508367 "$TAG" bash -c '
set -euo pipefail
mkdir -p /build/mesa && cp /out/PKGBUILD /out/mesa-*.tar.gz /build/mesa/
cd /build/mesa
. ./PKGBUILD
pacman -Sy --noconfirm --needed "${makedepends[@]}" >/dev/null
chown -R build: /build/mesa
su -s /bin/bash build -c "set -o pipefail; cd /build/mesa && PACKAGER=\"Wallace <wallace@t6040-kbuild>\" MAKEFLAGS=-j8 nice -n 10 makepkg --noconfirm --nodeps 2>&1 | tail -60"
cp /build/mesa/*.pkg.tar.* /out/
for p in /out/*.pkg.tar.xz; do bsdtar -xOf "$p" .BUILDINFO > "${p%.pkg.tar.xz}.BUILDINFO"; bsdtar -tf "$p" | grep -v "^\." | sort > "${p%.pkg.tar.xz}.files"; done
pacman -Q > /out/container-pacman-Q.txt
'
rm -f "$OUT/$SRC"
(cd "$OUT" && shasum -a 256 *.pkg.tar.* | tee SHA256SUMS)
