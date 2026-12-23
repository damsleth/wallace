#!/bin/sh
# Self-test of ./check on a fake root. Host only.
set -eu
cd "$(dirname "$0")"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; export CHECK_ROOT=$T
mkdir -p "$T/proc/sys/kernel" "$T/sys/kernel" "$T/usr/lib/modules/old"
echo new > "$T/proc/sys/kernel/osrelease"; echo id1 > "$T/sys/kernel/notes"
want() { rc=0; sh ./check > /dev/null 2>&1 || rc=$?; [ $rc = "$1" ] || { echo "FAIL: $2: exit $rc, want $1"; exit 1; }; echo "ok: $2"; }
want 1 "no modules for the running kernel"
mkdir "$T/usr/lib/modules/new"; : > "$T/usr/lib/modules/new/modules.dep.bin"
want 2 "modules without a build ID"
sha256sum < "$T/sys/kernel/notes" > "$T/usr/lib/modules/new/kernel-notes.sha256"
want 0 "matching build"
echo id2 > "$T/sys/kernel/notes"
want 2 "another build with the same name"
