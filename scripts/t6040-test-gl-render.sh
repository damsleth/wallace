#!/usr/bin/env bash
# Offline software EGL regression test; no rig or lease. Writes a temporary directory only.
# Usage: bash scripts/t6040-test-gl-render.sh /path/to/t6040-gl-render
set -euo pipefail
bin=$(realpath "${1:?renderer executable required}")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
"$bin" --seconds 2 --software >"$tmp/pass"
grep -Eiq '^GL_RENDER_DEVICE (llvmpipe|softpipe)' "$tmp/pass"
awk '/^GL_RENDER_PROGRESS frames=[1-9][0-9]* elapsed_ms=[0-9]+$/ { progress++ }
    /^GL_RENDER_PASS seconds=2 frames=[1-9][0-9]* verified=[1-9][0-9]* elapsed_ms=[0-9]+$/ {
        split($3, f, "="); split($4, v, "="); split($5, t, "="); ok = (f[2] == v[2] && t[2] >= 2000)
    } END { exit !(progress >= 2 && ok) }' "$tmp/pass"
for value in 0 601 -1 1x '' 999999999999999999999999; do
    if "$bin" --seconds "$value" --software >"$tmp/out" 2>&1 || grep -q '^GL_RENDER_PASS ' "$tmp/out"; then
        echo "invalid duration accepted: $value" >&2; exit 1
    fi
done
for args in '--seconds 1' '--seconds 1 --software --software' '--seconds 1 --software --render-node /dev/dri/renderD128' '--seconds 1 --render-node /dev/null' '--seconds 1 --render-node /dev/dri/renderD999999'; do
    if "$bin" $args >"$tmp/out" 2>&1 || grep -q '^GL_RENDER_PASS ' "$tmp/out"; then
        echo "invalid or missing node accepted: $args" >&2; exit 1
    fi
done
cat >"$tmp/nodraw.c" <<'EOF'
void glDrawArrays(unsigned mode, int first, int count) { (void)mode; (void)first; (void)count; }
EOF
"${CC:-cc}" -shared -fPIC -o "$tmp/nodraw.so" "$tmp/nodraw.c"
if LD_PRELOAD="$tmp/nodraw.so" "$bin" --seconds 1 --software >"$tmp/nodraw.out" 2>&1 || grep -q '^GL_RENDER_PASS ' "$tmp/nodraw.out"; then
    echo 'missing draw unexpectedly passed' >&2; exit 1
fi
grep -q 'pixel mismatch' "$tmp/nodraw.out"
cat "$tmp/pass"
echo 'GL_RENDER_TEST PASS: software draw/readback, progress, invalid CLI, missing node and suppressed draw'
