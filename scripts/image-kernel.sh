#!/usr/bin/env bash
# Build the kernel of the Wallace image: Aurora's tag aurora-7.3.0-beta3.3, patches/linux-wallace-beta3.3 and our options.
#
#   scripts/image-kernel.sh <empty out-dir>            # then scripts/pkg/linux-wallace/build.sh makes the packages
#   CONFIG_ONLY=1 scripts/image-kernel.sh <empty out-dir>   # stop when the options are set and checked
#
# Needs podman on an arm64 computer, and the network. The compilers (LLVM 22.1.6, Rust 1.97.1) and the kernel tree go into the
# podman volume wallace-kernel, 15 GB; remove it afterwards.
# The release name is 7.3.0-wallace-<hash of the options>-g<commit>. Our own build has the hash e7a1b3fe too, but another
# commit, because these patches have other texts than our private branch.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "${1:?usage: image-kernel.sh <empty out-dir>}"; OUT=$(cd "$1" && pwd)
[ -z "$(ls -A "$OUT")" ] || { echo "refusing: $OUT is not empty" >&2; exit 1; }
TAG=${TAG:-localhost/wallace-kbuild:trixie}
podman image exists "$TAG" || podman build -t "$TAG" -f "$ROOT/scripts/containers/kbuild-trixie.Containerfile" "$ROOT/scripts/containers"
cp -R "$ROOT/dts/aurora" "$OUT/dts-aurora"
podman run --rm -i -v "$ROOT:/w:ro" -v "$OUT:/out" -v wallace-kernel:/build -e CONFIG_ONLY="${CONFIG_ONLY:-0}" "$TAG" bash -s <<'E'
set -euo pipefail
get() { python3 -c 'import sys, urllib.request as u; u.urlretrieve(*sys.argv[1:])' "$1" "$2"; }
cd /build
if [ ! -e llvm.ok ]; then
    get https://github.com/llvm/llvm-project/releases/download/llvmorg-22.1.6/LLVM-22.1.6-Linux-ARM64.tar.xz llvm.tar.xz
    echo 'b67817634e8e1c2632dfc056af14d61b94f8e6502f4e557560eea227aa22ce37  llvm.tar.xz' | sha256sum -c -
    mkdir -p llvm; tar -xJf llvm.tar.xz -C llvm --strip-components=1 --wildcards '*/bin/clang' '*/bin/clang++' '*/bin/clang-[0-9]*' '*/bin/ld.lld' \
        '*/bin/lld' '*/bin/llvm-ar' '*/bin/llvm-config' '*/bin/llvm-link' '*/bin/llvm-nm' '*/bin/llvm-objcopy' '*/bin/llvm-objdump' \
        '*/bin/llvm-readelf' '*/bin/llvm-readobj' '*/bin/llvm-strip' '*/lib/libclang.so*' '*/lib/clang/*'
    rm llvm.tar.xz; touch llvm.ok
fi
if [ ! -e rust.ok ]; then
    get "https://static.rust-lang.org/rustup/dist/$(uname -m)-unknown-linux-gnu/rustup-init" rustup-init; chmod +x rustup-init
    RUSTUP_INIT_SKIP_PATH_CHECK=yes RUSTUP_HOME=/build/rustup CARGO_HOME=/build/cargo ./rustup-init -q -y --no-modify-path --profile minimal --default-toolchain 1.97.1 -c rust-src -c rustfmt
    ln -sfn /build/rustup/toolchains/1.97.1-* rust; touch rust.ok
fi
export PATH=/build/llvm/bin:/build/rust/bin:$PATH LIBCLANG_PATH=/build/llvm/lib

rm -rf linux; git init -q linux; cd linux
git fetch -q --depth=1 https://github.com/aurora-silicon/linux.git ad6dc4f47178648360be068abb3b4529fc669796   # aurora-7.3.0-beta3.3
git checkout -q FETCH_HEAD
# Always the same commits from the same patches.
git -c user.name=wallace -c user.email=wallace@example.com am -q --committer-date-is-author-date /w/patches/linux-wallace-beta3.3/0*.patch
[ -x /build/bindgen/bin/bindgen ] || python3 tools/aurora-bindgen/build.py --output-dir /build/bindgen   # Aurora's own version

export SRCREPO=/build/linux BUILD_DIR=/build/linux REF=HEAD BINDGEN=/build/bindgen/bin/bindgen ARTIFACT_SUFFIX=beta33
export AURORA_PROFILE=daily-dcp-isp EXTRA_CONFIG=wallace_distro.config RELEASE_TAG=wallace MODULES=1 ONLY_DTB=t6040-j614s-wallace-beta31-public
export KBUILD_BUILD_TIMESTAMP=2026-12-22T00:00:00+01:00
export WALLACE_IMAGE=1
export KO="drivers/usb/typec/tipd/tps6598x-core.ko drivers/usb/dwc3/dwc3-apple.ko drivers/usb/typec/tipd/sn201202x.ko"
exec bash /w/scripts/t6040-kbuild-aurora.sh
E
