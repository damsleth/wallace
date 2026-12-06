#!/usr/bin/env bash
# Host harness for scripts/t6040-crash-init (tickets 5026, 5041). Runs the init in its
# CRASH_TEST_ROOT mode (files instead of the kernel; no mounts, keymap load or shell; one
# paging pass) and checks what reaches the DockChannel and the screen. Linux only: it needs
# an aarch64 or matching busybox, e.g. the busybox.static from the pinned busybox-static apk.
#   scripts/t6040-test-crash-init.sh <busybox>
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
INIT=$ROOT/scripts/t6040-crash-init
BB=${1:?usage: $0 <busybox binary>}
WORK=$(mktemp -d "${TMPDIR:-/tmp}/crash-init-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
fails=0

ok() { echo "  ok   $*"; }
bad() { echo "  FAIL $*"; fails=$((fails + 1)); }

# A test root: pstore files as given, a fake cmdline and watchdog, and plain files standing in
# for ttydc0 and tty0.
mkroot() {
    local t=$WORK/$1
    mkdir -p "$t/sys/fs/pstore" "$t/proc" "$t/dev" "$t/run" "$t/sys/class/watchdog/watchdog0"
    echo "nr_cpus=1 maxcpus=1 reset_devices console=ttydc0 console=tty0 wallace.crash=1" >"$t/proc/cmdline"
    echo active >"$t/sys/class/watchdog/watchdog0/state"
    echo 30 >"$t/sys/class/watchdog/watchdog0/timeout"
    : >"$t/dev/ttydc0"; : >"$t/dev/tty0"
    echo "$t"
}
oops() {   # <lines> <tag>: a console log ending in an oops and a panic
    for i in $(seq 1 "$1"); do echo "[ $i.000000] $2 line $i"; done
    echo "[ 9999.000000] sysrq: Trigger a crash"
    echo "[ 9999.000001] Kernel panic - not syncing: sysrq triggered crash"
}
runinit() {
    CRASH_TEST_ROOT=$1 CRASH_BB=$BB CRASH_PAGE_SECS=0 "$BB" sh "$INIT" >"$1/init.out" 2>&1
}
# Cut the DockChannel transcript back into files; check each size and sha256.
check_transcript() {
    local t=$1 want=$2 got
    got=$(grep -c '^=== WALLACE-CRASH BEGIN ' "$t/dev/ttydc0" || true)
    [ "$got" = "$want" ] && ok "$want records on the DockChannel" || bad "expected $want records, got $got"
    grep -q "^=== WALLACE-CRASH DONE $want files ===" "$t/dev/ttydc0" && ok "DONE marker" || bad "no DONE marker"
    python3 -I - "$t/dev/ttydc0" "$t/run/crash" <<'EOF' || fails=$((fails + 1))
import hashlib, re, sys
data = open(sys.argv[1], "rb").read()
bad = 0
for m in re.finditer(rb"=== WALLACE-CRASH BEGIN (\S+) (\d+) ([0-9a-f]{64}) ===\n(.*?)\n=== WALLACE-CRASH END \1 ===", data, re.S):
    name, size, digest, body = m.group(1).decode(), int(m.group(2)), m.group(3).decode(), m.group(4)
    if len(body) != size or hashlib.sha256(body).hexdigest() != digest:
        print(f"  FAIL {name}: transcript body does not match its size/sha256"); bad = 1
    elif body != open(f"{sys.argv[2]}/{name}", "rb").read():
        print(f"  FAIL {name}: transcript body differs from the collected file"); bad = 1
    else:
        print(f"  ok   {name}: {size} B, sha256 verified from the transcript")
sys.exit(bad)
EOF
}

echo "== case 1: dmesg dump and console zone; the dmesg dump goes on screen"
t=$(mkroot c1)
oops 400 console >"$t/sys/fs/pstore/console-ramoops-0"
oops 50 dmesg >"$t/sys/fs/pstore/dmesg-ramoops-0"
runinit "$t" && ok "init returned in test mode" || bad "init failed: $(tail -3 "$t/init.out")"
check_transcript "$t" 2
grep -q 'WALLACE CRASH  dmesg-ramoops-0  page 1/1' "$t/dev/tty0" && ok "screen shows dmesg-ramoops-0 (52 lines, 1 page)" || bad "screen header"
grep -q 'Kernel panic - not syncing' "$t/dev/tty0" && ok "panic line on screen" || bad "panic line missing from screen"
grep -q 'Do NOT reboot' "$t/dev/tty0" && ok "banner on screen" || bad "banner missing"
grep -q 'watchdog0:    state=active timeout=30s' "$t/dev/ttydc0" && ok "watchdog state in the banner" || bad "watchdog state"

echo "== case 2: console zone only, 400+ lines; last 300 lines in 55-line pages"
t=$(mkroot c2)
oops 400 console >"$t/sys/fs/pstore/console-ramoops-0"
runinit "$t" && ok "init returned" || bad "init failed"
check_transcript "$t" 1
grep -q 'console-ramoops-0  page 6/6' "$t/dev/tty0" && ok "6 pages for 300 lines" || bad "page count: $(grep -o 'page [0-9]*/[0-9]*' "$t/dev/tty0" | tail -1)"
grep -q 'console line 103$' "$t/dev/tty0" && ok "first shown line is 103 (tail 300)" || bad "tail window"
grep -q 'console line 102$' "$t/dev/tty0" && bad "line 102 should be outside the tail" || ok "line 102 not shown"
grep -q 'Kernel panic - not syncing' "$t/dev/tty0" && ok "panic line on screen" || bad "panic line missing"

echo "== case 3: empty pstore; the screen says so"
t=$(mkroot c3)
runinit "$t" && ok "init returned" || bad "init failed"
check_transcript "$t" 0
grep -q 'No record found: pstore is empty' "$t/dev/tty0" && ok "no-record message on screen" || bad "no-record message missing"

echo "== case 4: vmcore-dmesg stub used when there is no pstore record"
t=$(mkroot c4)
mkdir -p "$t/usr/sbin"; : >"$t/proc/vmcore"
printf '#!%s sh\necho "[ 1.0] from vmcore: Kernel panic - not syncing: test"\n' "$BB" >"$t/usr/sbin/vmcore-dmesg"
chmod 0755 "$t/usr/sbin/vmcore-dmesg"
runinit "$t" && ok "init returned" || bad "init failed"
check_transcript "$t" 1
grep -q 'vmcore-dmesg.txt  page 1/1' "$t/dev/tty0" && ok "screen falls back to vmcore-dmesg.txt" || bad "vmcore fallback"

echo
[ "$fails" = 0 ] && echo "PASS: all crash-init checks" || { echo "FAIL: $fails check(s)"; exit 1; }
