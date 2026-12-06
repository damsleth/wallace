#!/usr/bin/env bash
# Build the headless Vulkan graphics workload; no rig or lease, writes only the requested output.
# Usage: VULKAN_INCLUDE=/path/to/include GLSLANG=/path/to/glslangValidator bash scripts/t6040-build-vk-render.sh /path/to/output
set -euo pipefail
src=$(cd "$(dirname "$0")" && pwd)
out=${1:?output path required}
: "${VULKAN_INCLUDE:?VULKAN_INCLUDE must contain vulkan/vulkan.h}"
: "${GLSLANG:?GLSLANG must name glslangValidator}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for stage in vert frag; do
    "$GLSLANG" -V --target-env vulkan1.0 -S "$stage" -o "$tmp/$stage.spv" "$src/t6040-vk-render.$stage"
    { printf 'static const uint32_t %s_spv[] = {\n' "$stage"; od -An -v -t x4 "$tmp/$stage.spv" | awk '{for (i=1;i<=NF;i++) printf "0x%su,", $i; print ""}'; printf '};\n'; } > "$tmp/$stage.h"
done
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror -I"$VULKAN_INCLUDE" -I"$tmp" \
    "$src/t6040-vk-render.c" -Wl,-z,max-page-size=65536 -Wl,-l:libvulkan.so.1 -o "$out"
