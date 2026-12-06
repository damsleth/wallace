#!/usr/bin/env bash
# Offline: verify unsafe stages are refused before lease acquisition, including CONTINUE=1.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/scripts"
cp scripts/t6040-tethered-window.sh "$tmp/scripts/"
printf '#!/usr/bin/env bash\necho "unexpected lease call" >&2\nexit 99\n' > "$tmp/scripts/rig-lease.sh"
chmod +x "$tmp/scripts/rig-lease.sh"
for stage in smp freeze repark aura aurb aurc aurnosme aurfd aurp3 w73w1 aurdcp aurdcpmd; do
    rc=0
    message=$(STAGES="gpugate $stage" CONTINUE=1 RIG_AGENT=fixture bash "$tmp/scripts/t6040-tethered-window.sh" 2>&1) || rc=$?
    [ "$rc" -eq 2 ] && [[ $message == *"STOP: $stage needs an independently reviewed replacement"* ]] || {
        echo "FAIL: $stage rc=$rc: $message" >&2; exit 1;
    }
done
rc=0
message=$(CONTINUE=1 RIG_AGENT=fixture bash "$tmp/scripts/t6040-tethered-window.sh" 2>&1) || rc=$?
[ "$rc" -eq 2 ] && [[ $message == *"STOP: smp needs an independently reviewed replacement"* ]] || {
    echo "FAIL: default stages rc=$rc: $message" >&2; exit 1;
}
STAGES='gpugate pd rwfi2 rwfie2 rwfi14 gputrial pd71 rxcount' bash "$tmp/scripts/t6040-tethered-window.sh" --check-stages
echo 'tethered stage gates: PASS (blocked stages, default, CONTINUE=1, unrelated stages)'
cat > "$tmp/scripts/rig-lease.sh" <<'EOF'
#!/bin/sh
echo "$1" >> "$LEASE_CALLS"
case "$1" in
  acquire) exit "$ACQUIRE_RESULT" ;;
  renew) exit 98 ;;
  *) exit 99 ;;
esac
EOF
export LEASE_CALLS="$tmp/lease-calls"
for result in 3 0; do
    : > "$LEASE_CALLS"
    rc=0
    ACQUIRE_RESULT=$result STAGES=gpugate RIG_AGENT=fixture bash "$tmp/scripts/t6040-tethered-window.sh" >/dev/null 2>&1 || rc=$?
    if [ "$result" = 3 ]; then
        [ "$rc" = 3 ] && [ "$(cat "$LEASE_CALLS")" = acquire ] || exit 1
    else
        [ "$rc" = 98 ] && [ "$(cat "$LEASE_CALLS")" = "$(printf 'acquire\nrenew')" ] || exit 1
    fi
done
echo 'tethered lease gates: PASS (refused acquire and failed renewal)'
