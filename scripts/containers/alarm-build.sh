#!/usr/bin/env bash
# Arch Linux ARM (aarch64) build container for Wallace packages, from the official ALARM rootfs tarball, no third-party
# images. The tarball is the one in scripts/image/base.json. ALARM replaces it now and then under the same name: then the
# hash check stops, and a new hash belongs in both files.
#   scripts/containers/alarm-build.sh            # -> localhost/wallace-alarm-build:20260805
#   W=<dir>      where the 0.8 GB tarball goes, default below
#   TAG=<name>   name of the image
set -euo pipefail
HERE=$(dirname "$(realpath "$0")")
W=${W:-$HOME/wallace-build/pkgbuild}
T=ArchLinuxARM-aarch64-latest.tar.gz
SHA=42a4eeaa038994ffd31fa173256ef2f0ef511358eeb41b9ea1f8626391b9b319
TAG=${TAG:-localhost/wallace-alarm-build:20260805}
mkdir -p "$W"; cd "$W"
[ -f "$T" ] || curl -fL -o "$T" "http://os.archlinuxarm.org/os/$T"
echo "$SHA  $T" | sha256sum -c -
unset DOCKER_CONFIG  # it may point at a missing file
podman import --change 'CMD ["/bin/bash"]' "$T" "$TAG"
# pacman 7 sandbox needs Landlock, which the host's kernel may not have: DisableSandbox.
# pacman keyring + base-devel; the image is only a build environment, packages are pinned by the PKGBUILD.
podman run --name alarm-prep --security-opt seccomp="$HERE/seccomp-podman344-fchmodat2.json" \
    "$TAG" bash -c 'sed -i "/^\[options\]/a DisableSandbox" /etc/pacman.conf && pacman-key --init && pacman-key --populate archlinuxarm && pacman -Syu --noconfirm --needed base-devel git && useradd -m build'
podman commit alarm-prep "$TAG"
podman rm alarm-prep
