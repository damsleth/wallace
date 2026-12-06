#!/usr/bin/env bash
# Offline software-ICD regression test; no rig or lease. Writes a temporary directory only.
# Usage: VK_ICD_FILENAMES=/path/to/lavapipe.json bash scripts/t6040-test-vk-render.sh /path/to/t6040-vk-render
set -euo pipefail
bin=$(realpath "${1:?renderer executable required}")
: "${VK_ICD_FILENAMES:?select the software Vulkan ICD}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
"$bin" --seconds 1 >"$tmp/pass"
grep -Eq '^VK_RENDER_DEVICE (llvmpipe|lavapipe)' "$tmp/pass"
awk '/^VK_RENDER_PASS seconds=1 frames=[1-9][0-9]* verified=[1-9][0-9]* elapsed_ms=[0-9]+$/ {
    split($3, f, "="); split($4, v, "="); split($5, t, "="); ok = (f[2] == v[2] && t[2] >= 1000)
} END { exit !ok }' "$tmp/pass"
for value in 0 61 -1 1x ''; do
    if "$bin" --seconds "$value" >"$tmp/out" 2>&1 || grep -q '^VK_RENDER_PASS ' "$tmp/out"; then
        echo "invalid duration accepted: $value" >&2; exit 1
    fi
done
cat >"$tmp/timeout.c" <<'EOF'
#include <stdint.h>
int vkWaitForFences(void *device, uint32_t count, const void *fences, uint32_t wait_all, uint64_t timeout) {
    (void)device; (void)count; (void)fences; (void)wait_all; (void)timeout; return 2;
}
EOF
cat >"$tmp/nodraw.c" <<'EOF'
#include <stdint.h>
void vkCmdDraw(void *cmd, uint32_t vertices, uint32_t instances, uint32_t first_vertex, uint32_t first_instance) {
    (void)cmd; (void)vertices; (void)instances; (void)first_vertex; (void)first_instance;
}
EOF
cat >"$tmp/nodevice.c" <<'EOF'
#include <stdint.h>
int vkEnumeratePhysicalDevices(void *instance, uint32_t *count, void *devices) {
    (void)instance; *count = devices ? 0 : 1; return 0;
}
EOF
for fault in timeout nodraw nodevice; do
    "${CC:-cc}" -shared -fPIC -o "$tmp/$fault.so" "$tmp/$fault.c"
    if LD_PRELOAD="$tmp/$fault.so" "$bin" --seconds 1 >"$tmp/$fault.out" 2>&1; then
        echo "$fault unexpectedly passed" >&2; exit 1
    fi
    if grep -q '^VK_RENDER_PASS ' "$tmp/$fault.out"; then echo "$fault printed a pass" >&2; exit 1; fi
done
grep -q 'vkWaitForFences.*failed: 2' "$tmp/timeout.out"
grep -q 'pixel mismatch' "$tmp/nodraw.out"
grep -q 'no Vulkan physical device' "$tmp/nodevice.out"
echo 'VK_RENDER_TEST PASS: software draw, duration validation, fence timeout, missing draw and disappearing device'
