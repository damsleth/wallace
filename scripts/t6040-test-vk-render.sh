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

# Memory, sized-draw and fault modes. Small sizes: lavapipe's maxStorageBufferRange is 128 MiB.
"$bin" --alloc-mib 256 --chunk-mib 64 --seconds 2 >"$tmp/mem"
grep -Eq '^VK_MEM_HELD mib=256 chunks=4 ' "$tmp/mem"
grep -Eq '^VK_MEM_PASS mib=256 chunks=4 chunk_mib=64 iterations=[1-9][0-9]* ' "$tmp/mem"
"$bin" --size 512 --verify-every 10 --seconds 6 >"$tmp/size"
grep -Eq '^VK_RENDER_FPS t_s=5 frames=[1-9][0-9]* fps=' "$tmp/size"
awk '/^VK_RENDER_PASS size=512 seconds=6 frames=[1-9][0-9]* verified=[1-9][0-9]* elapsed_ms=[0-9]+$/ {
    split($4, f, "="); split($5, v, "="); ok = (v[2] == int((f[2] + 9) / 10))
} END { exit !ok }' "$tmp/size"
"$bin" --oob robust --i-am-attended >"$tmp/robust"
grep -qx 'VK_OOB_ROBUST_PASS near=0x00000000 far=0x00000000 past_write_word=0xa5a5a5a5' "$tmp/robust"
expect() {  # expect <exit code> <output ERE> <name> -- command...
    local code=$1 pattern=$2 name=$3 rc=0; shift 4
    "$@" >"$tmp/$name.out" 2>&1 || rc=$?
    if [ "$rc" -ne "$code" ] || ! grep -Eq "$pattern" "$tmp/$name.out"; then
        echo "$name: exit $rc, wanted $code and /$pattern/" >&2; cat "$tmp/$name.out" >&2; exit 1
    fi
}
for args in '--hang' '--oob robust' '--oob bda'; do
    expect 1 'add --i-am-attended' unattended -- "$bin" $args
done
for args in '--size 512' '--alloc-mib 64' '--chunk-mib 64' '--size 512 --seconds 1 --alloc-mib 64 --chunk-mib 64' \
            '--size 15 --seconds 1' '--hang --seconds 5 --i-am-attended' '--oob other --i-am-attended' '--verify-every 2'; do
    expect 1 'usage|must be an integer' usage -- "$bin" $args
done
expect 1 'exceeds maxStorageBufferRange' range -- "$bin" --alloc-mib 256 --chunk-mib 256
printf '%s\n' '#define _GNU_SOURCE' '#include <dlfcn.h>' '#include <vulkan/vulkan.h>' \
    '/* Refuses the third and later allocations of 32 MiB or more, as the kernel admission limit would. */' \
    'VkResult vkAllocateMemory(VkDevice d, const VkMemoryAllocateInfo *i, const VkAllocationCallbacks *a, VkDeviceMemory *m) {' \
    '    static int big;' \
    '    PFN_vkAllocateMemory real = (PFN_vkAllocateMemory)dlsym(RTLD_NEXT, "vkAllocateMemory");' \
    '    if (i->allocationSize >= (32u << 20) && ++big > 2) return VK_ERROR_OUT_OF_DEVICE_MEMORY;' \
    '    return real(d, i, a, m);' '}' >"$tmp/refuse.c"
printf '%s\n' '#define _GNU_SOURCE' '#include <dlfcn.h>' '#include <stdio.h>' '#include <stdlib.h>' '#include <string.h>' \
    'FILE *fopen(const char *path, const char *mode) {' \
    '    FILE *(*real)(const char *, const char *) = (FILE *(*)(const char *, const char *))dlsym(RTLD_NEXT, "fopen");' \
    '    return real(strcmp(path, "/proc/meminfo") ? path : getenv("FAKE_MEMINFO"), mode);' '}' >"$tmp/lowmem.c"
printf '%s\n' '#include <stdint.h>' \
    'int vkWaitForFences(void *d, uint32_t n, const void *f, uint32_t all, uint64_t t) { (void)d; (void)n; (void)f; (void)all; (void)t; return -4; }' \
    >"$tmp/lost.c"
printf '%s\n' '#define _GNU_SOURCE' '#include <dlfcn.h>' '#include <vulkan/vulkan.h>' \
    '/* A job the kernel killed whose fence still signalled: the loss shows on the next submit. */' \
    'VkResult vkWaitForFences(VkDevice d, uint32_t n, const VkFence *f, VkBool32 all, uint64_t t) { (void)d; (void)n; (void)f; (void)all; (void)t; return VK_SUCCESS; }' \
    'VkResult vkQueueSubmit(VkQueue q, uint32_t n, const VkSubmitInfo *s, VkFence f) {' \
    '    static int calls;' \
    '    PFN_vkQueueSubmit real = (PFN_vkQueueSubmit)dlsym(RTLD_NEXT, "vkQueueSubmit");' \
    '    return ++calls > 1 ? VK_ERROR_DEVICE_LOST : real(q, n, s, f);' '}' >"$tmp/recovered.c"
for shim in refuse lowmem lost recovered; do
    "${CC:-cc}" -shared -fPIC -I"${VULKAN_INCLUDE:-/usr/include}" -o "$tmp/$shim.so" "$tmp/$shim.c"
done
expect 3 '^VK_MEM_ENOMEM at=128 chunk=2 result=VK_ERROR_OUT_OF_DEVICE_MEMORY\(-2\) ' refused -- \
    env LD_PRELOAD="$tmp/refuse.so" "$bin" --alloc-mib 256 --chunk-mib 64 --seconds 1
if grep -q '^VK_MEM_PASS' "$tmp/refused.out"; then echo 'refusal printed a pass' >&2; exit 1; fi
printf 'MemTotal: 24037456 kB\nMemAvailable: 2097151 kB\n' >"$tmp/meminfo"
expect 4 '^VK_MEM_LOWMEM avail_kib=2097151 ' lowmem -- \
    env LD_PRELOAD="$tmp/lowmem.so" FAKE_MEMINFO="$tmp/meminfo" "$bin" --alloc-mib 256 --chunk-mib 64 --seconds 1
expect 5 '^VK_DEVICE_LOST call=vkWaitForFences ' lost -- env LD_PRELOAD="$tmp/lost.so" "$bin" --alloc-mib 64 --chunk-mib 64 --seconds 1
expect 1 'pixel mismatch' sizenodraw -- env LD_PRELOAD="$tmp/nodraw.so" "$bin" --size 64 --seconds 1
# lavapipe has no GPU timeout: the hang must end by the worker's own 30 s bound; `timeout` is only the backstop.
expect 6 '^VK_HANG_NO_LOSS result=2 ' hang -- timeout -k 5 60 "$bin" --hang --i-am-attended
expect 5 '^VK_DEVICE_LOST call=vkQueueSubmit ' recovered -- \
    timeout -k 5 60 env LD_PRELOAD="$tmp/recovered.so" "$bin" --hang --i-am-attended
echo 'VK_RENDER_TEST PASS: software draw, duration validation, fence timeout, missing draw and disappearing device;' \
    'memory ladder, forced refusal, MemAvailable stop, device loss, sized draw, robust OOB, hang bound, attended gate'
