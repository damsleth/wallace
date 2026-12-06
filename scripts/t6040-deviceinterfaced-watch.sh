#!/bin/bash
# Keep macOS deviceinterfaced off the M4's "Debug USB" device so kisd can claim it
# (RUNBOOK §2, kisd error 0xe00002c5). Run by CJ, in its own terminal:
#
#   sudo bash scripts/t6040-deviceinterfaced-watch.sh [interval-seconds]
#
# Every interval (default 1 s) it reads every UsbExclusiveOwner under the Debug USB device in
# ioreg (the device AND its interfaces: deviceinterfaced sometimes holds only IOUSBHostInterface@0).
# When an owner is deviceinterfaced, it kills that pid with -9 and logs it.
# It does nothing while kisd (or nobody) owns the device, and nothing when no Debug
# USB device is enumerated. Ctrl-C to stop.
set -u

interval=${1:-1}
if [ "$(id -u)" -ne 0 ]; then
  echo "run with sudo: sudo bash $0 [interval]" >&2
  exit 1
fi

ts() { date '+%H:%M:%S'; }
echo "$(ts) watching Debug USB owner every ${interval}s (Ctrl-C to stop)"

last=""
while :; do
  owners=$(ioreg -w0 -l -r -n "Debug USB" 2>/dev/null \
    | sed -n 's/.*"UsbExclusiveOwner" = "\(.*\)"/\1/p')
  owner=$(printf '%s\n' "$owners" | grep deviceinterfaced | head -n1)
  [ -n "$owner" ] || owner=$(printf '%s\n' "$owners" | head -n1)
  state=${owner:-<none>}
  if [ "$state" != "$last" ]; then
    echo "$(ts) owner: $state"
    last=$state
  fi
  case "$owner" in
    *deviceinterfaced*)
      pid=$(printf '%s\n' "$owner" | sed -n 's/^pid \([0-9][0-9]*\),.*/\1/p')
      if [ -n "$pid" ] && kill -9 "$pid" 2>/dev/null; then
        echo "$(ts) killed deviceinterfaced pid $pid"
      fi
      ;;
  esac
  sleep "$interval"
done
