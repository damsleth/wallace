#!/bin/sh
# Wallace (R7/7001, 5060): macOS-side reference for Linux power numbers. Runs in macOS on the M4, no sudo, on AC or battery.
# SystemLoad is the whole-system draw (the battery-side counterpart of Linux PSTR). Leave the machine idle, fix the
# brightness, and note what is running: an interactive session reads 3-4x idle.
# Usage: scripts/t6040-macos-power-sample.sh [seconds, default 120]
# Results are also appended to $WALLACE_POWER_LOG (default ~/wallace-power-samples.log) so a run isn't lost with the terminal.
# Average system power on AC from AppleSmartBattery PowerTelemetryData accumulators over N seconds (no sudo).
N=${1:-120}
r() { ioreg -rn AppleSmartBattery | grep -o '"PowerTelemetryData" = {[^}]*}' | tr ',{}' '\n\n\n' | grep -E '"(AccumulatedSystemLoad|SystemLoadAccumulatorCount|AccumulatedSystemPowerIn|SystemPowerInAccumulatorCount)"' | sed 's/"//g'; }
t0=$(date '+%F %T'); a=$(r); sleep "$N"; b=$(r)
v() { echo "$1" | awk -F= -v k="$2" '$1==k{print $2}'; }
{ echo "# $t0, $(pmset -g batt | sed -n "1s/.*'\(.*\)'.*/\1/p")"
for k in SystemLoad SystemPowerIn; do
  s=$(( $(v "$b" Accumulated$k) - $(v "$a" Accumulated$k) )); c=$(( $(v "$b" ${k}AccumulatorCount) - $(v "$a" ${k}AccumulatorCount) ))
  [ "$c" -gt 0 ] && echo "$k: $(echo "scale=3; $s/$c/1000" | bc) W over $c samples ($N s)"
done; } | tee -a "${WALLACE_POWER_LOG:-$HOME/wallace-power-samples.log}"
