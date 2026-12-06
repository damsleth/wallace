#!/usr/bin/env bash
# Offline check: package wrappers must propagate makepkg's exit status through tail.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
command=$(grep '^su -s /bin/bash build -c ' "${1:-$HERE/build.sh}")
command=${command//\/build\/speakerguardd/$HERE}
command=${command//\/build\/mesa/$HERE}

su() { [ "$1" = -s ] && [ "$2" = /bin/bash ] && [ "$3" = build ] && [ "$4" = -c ]; bash -c "$5"; }
nice() { return "$FAKE_MAKEPKG_RC"; }
export -f nice
export FAKE_MAKEPKG_RC=0
eval "$command"
FAKE_MAKEPKG_RC=42
if eval "$command"; then
    echo 'FAIL: makepkg failure was masked' >&2
    exit 1
else
    rc=$?
    [ "$rc" -eq 42 ] || { echo "FAIL: got exit $rc, expected 42" >&2; exit 1; }
fi
echo 'PASS: makepkg success and failure propagated'
