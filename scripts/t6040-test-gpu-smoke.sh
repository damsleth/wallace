#!/usr/bin/env bash
# Offline fixtures for 5050 preparation; never starts GPU work or accesses a VM.
# GPU_TEST_PKG points at the two real pinned 5049 packages for extraction tests.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
W=$(mktemp -d "${TMPDIR:-/tmp}/gpu-smoke-test.XXXXXX")
trap 'rm -rf "$W"' EXIT
mkdir "$W/bin" "$W/pkg"
for cmd in eglinfo vulkaninfo deqp-vk t6040-vk-render t6040-gl-render; do
    printf '#!/bin/sh\nexit 0\n' > "$W/bin/$cmd"; chmod +x "$W/bin/$cmd"
done
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "llvm-libs ${TEST_LLVM:-23.1.4-1.1}"\n' > "$W/bin/pacman"
printf '#!/bin/sh\nexec shasum -a 256 "$@"\n' > "$W/bin/sha256sum"
chmod +x "$W/bin/pacman" "$W/bin/sha256sum"
DEQP_SHA256=$(shasum -a 256 "$W/bin/deqp-vk" | cut -d' ' -f1); export DEQP_SHA256
VK_RENDER_SHA256=$(shasum -a 256 "$W/bin/t6040-vk-render" | cut -d' ' -f1); export VK_RENDER_SHA256
GL_RENDER_SHA256=$(shasum -a 256 "$W/bin/t6040-gl-render" | cut -d' ' -f1); export GL_RENDER_SHA256
export PATH="$W/bin:$PATH"
SMOKE=$ROOT/scripts/t6040-gpu-smoke.sh
bash "$SMOKE" selftest
if OUT="$W/short-loop" LOOP_S=1 bash "$SMOKE" run; then echo 'FAIL: accepted short soak'; exit 1; else
    code=$?; test "$code" -eq 3; grep -q '^RESULT ABORT$' "$W/short-loop/RESULT"
fi
tar -xOzf "$W/short-loop.tar.gz" short-loop/RESULT | grep -q '^RESULT ABORT$'
if [ -n "${GPU_TEST_PKG:-}" ]; then
    for f in "$GPU_TEST_PKG"/*.pkg.tar.xz; do cp "$f" "$W/pkg/"; done
    export PKG="$W/pkg" MESA_PREFIX="$W/prefix"
    if DEQP_BIN="$W/bin/missing-deqp" bash "$SMOKE" prep; then echo 'FAIL: accepted missing CTS'; exit 1; fi
    if DEQP_SHA256=0000000000000000000000000000000000000000000000000000000000000000 bash "$SMOKE" prep; then echo 'FAIL: accepted wrong CTS hash'; exit 1; fi
    if VK_RENDER_BIN="$W/bin/missing-render" bash "$SMOKE" prep; then echo 'FAIL: accepted missing renderer'; exit 1; fi
    if VK_RENDER_SHA256=0000000000000000000000000000000000000000000000000000000000000000 bash "$SMOKE" prep; then echo 'FAIL: accepted wrong renderer hash'; exit 1; fi
    if GL_RENDER_BIN="$W/bin/missing-gl" bash "$SMOKE" prep; then echo 'FAIL: accepted missing GL renderer'; exit 1; fi
    if GL_RENDER_SHA256=0000000000000000000000000000000000000000000000000000000000000000 bash "$SMOKE" prep; then echo 'FAIL: accepted wrong GL renderer hash'; exit 1; fi
    test ! -e "$MESA_PREFIX"
    bash "$SMOKE" prep
    test -e "$MESA_PREFIX/usr/lib/dri/asahi_dri.so"
    test -e "$MESA_PREFIX/usr/lib/libvulkan_asahi.so"
    test -f "$MESA_PREFIX/.5050-pinned"
    echo keep > "$MESA_PREFIX/keep"
    if bash "$SMOKE" prep; then echo 'FAIL: overwrote existing prefix'; exit 1; fi
    test "$(cat "$MESA_PREFIX/keep")" = keep
    export MESA_PREFIX="$W/incompatible" TEST_LLVM=wrong
    if bash "$SMOKE" prep; then echo 'FAIL: accepted incompatible llvm'; exit 1; fi
    test ! -e "$MESA_PREFIX"
    unset TEST_LLVM
    printf '#!/bin/sh\nexit 1\n' > "$W/bin/tar"; chmod +x "$W/bin/tar"
    # shellcheck disable=SC2329
    tar() { return 0; }; export -f tar
    export MESA_PREFIX="$W/extraction-failed"
    if bash "$SMOKE" prep; then echo 'FAIL: accepted extraction failure'; exit 1; fi
    test ! -e "$MESA_PREFIX/.5050-pinned"
    unset -f tar
    rm "$W/bin/tar"
    rm "$W/pkg"/vulkan-asahi-*.pkg.tar.xz
    cp "$W/pkg"/mesa-*.pkg.tar.xz "$W/pkg/duplicate.pkg.tar.xz"
    export MESA_PREFIX="$W/duplicate"
    if bash "$SMOKE" prep; then echo 'FAIL: accepted duplicate Mesa without Vulkan'; exit 1; fi
    test ! -e "$MESA_PREFIX"
else
    echo 'GPU_TEST_PKG unset: pinned-package extraction cases skipped'
fi
echo 'GPU smoke fixture tests OK'
