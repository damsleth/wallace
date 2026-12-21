#!/usr/bin/env bash
# Build the headless Vulkan graphics workload; no rig or lease, writes only the requested output.
# On the M1: podman build -t localhost/wallace-vkrender:trixie -f scripts/containers/vk-render-build.Containerfile scripts/containers,
# then podman run --rm -v "$PWD/scripts:/s:ro" -v <out-dir>:/out localhost/wallace-vkrender:trixie \
#   env VULKAN_INCLUDE=/usr/include GLSLANG=glslangValidator bash /s/t6040-build-vk-render.sh /out/t6040-vk-render
# Usage: VULKAN_INCLUDE=/path/to/include GLSLANG=/path/to/glslangValidator bash scripts/t6040-build-vk-render.sh /path/to/output
set -euo pipefail
src=$(cd "$(dirname "$0")" && pwd)
out=${1:?output path required}
: "${VULKAN_INCLUDE:?VULKAN_INCLUDE must contain vulkan/vulkan.h}"
: "${GLSLANG:?GLSLANG must name glslangValidator}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# bda (buffer device address) is a compute shader that needs Vulkan 1.2; the others stay at 1.0.
for stage in vert frag comp bda; do
    kind=$stage env=vulkan1.0; [ "$stage" = bda ] && kind=comp env=vulkan1.2
    "$GLSLANG" -V --target-env "$env" -S "$kind" -o "$tmp/$stage.spv" "$src/t6040-vk-render.$stage"
    { printf 'static const uint32_t %s_spv[] = {\n' "$stage"; od -An -v -t x4 "$tmp/$stage.spv" | awk '{for (i=1;i<=NF;i++) printf "0x%su,", $i; print ""}'; printf '};\n'; } > "$tmp/$stage.h"
done
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror -I"$VULKAN_INCLUDE" -I"$tmp" \
    "$src/t6040-vk-render.c" -Wl,-z,max-page-size=65536 -Wl,-l:libvulkan.so.1 -o "$out"
