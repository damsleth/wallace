#!/usr/bin/env bash
# Build the offscreen GLES renderer; no rig or lease, writes only the requested output.
# Usage: GL_INCLUDE=/path/to/include LIBRARY_PATH=/path/to/lib bash scripts/t6040-build-gl-render.sh /path/to/output
set -euo pipefail
src=$(cd "$(dirname "$0")" && pwd)
out=${1:?output path required}
: "${GL_INCLUDE:?GL_INCLUDE must contain EGL, GLES2 and gbm headers}"
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror -I"$GL_INCLUDE" \
    "$src/t6040-gl-render.c" -Wl,-z,max-page-size=65536 \
    -Wl,-l:libEGL.so.1 -Wl,-l:libGLESv2.so.2 -Wl,-l:libgbm.so.1 -o "$out"
