#!/usr/bin/env bash
# t6040-s2idle-cycle.sh — helpers for attended s2idle tests on the M4 running Linux (tickets 5076, 2023).
# ssh only (scripts/m4-ssh.sh); no proxy, no MMIO, no SMC. The freeze itself must be inside an approved,
# attended rig ticket, with the lease held (rule 7); this script checks that you hold it before `freeze`.
#
#   L=<logdir> t6040-s2idle-cycle.sh snap   <tag>   per-CPU state0/1 s2idle usage+time, MONOTONIC/BOOTTIME,
#                                                   battery charge_counter (BAAC, mC) / energy_now / voltage,
#                                                   AC online, suspend_stats  -> $L/<tag>-snap.txt
#   r7-snap <tag>: same snapshot plus boot ID, charge/energy capacity and battery temperature for 7001 P3.
#   L=<logdir> t6040-s2idle-cycle.sh freeze <tag>   snap <tag>-before, then a backgrounded
#                                                   `sync; sleep 2; echo freeze > /sys/power/state` -> $L/<tag>-pre.txt
#   L=<logdir> t6040-s2idle-cycle.sh wake   <tag>   wait (rig-wait, 300 s) for ssh after the wake, then snap
#                                                   <tag>-after plus the last suspend window: entry/exit times,
#                                                   SMC HID events, wakeup sources, warn+ since entry, genpd -> $L/<tag>-wake.txt
#   L=<logdir> t6040-s2idle-cycle.sh check  <tag>   compare <tag>-before/<tag>-after: per-CPU state1 s2idle usage delta
#                                                   (pass: +>=1 on every CPU, state0 +0), BOOTTIME-MONOTONIC growth,
#                                                   ΔBAAC and ΔBAAC*V/Δt (W)
#
# Wake is physical (power-button tap, lid open, key): tell CJ after `freeze` returns and ssh times out.
set -euo pipefail
cd "$(dirname "$0")/.."
L=${L:?set L=<evidence log dir>}
cmd=${1:?usage: snap|r7-snap|freeze|wake|check <tag>}; tag=${2:?tag}
mkdir -p "$L"

snap() {
    local extra=''
    if [ "$cmd" = r7-snap ]; then
        extra='echo "R7 boot_id=$(cat /proc/sys/kernel/random/boot_id) kernel=$(uname -r) capacity=$(cat $b/capacity) charge_full=$(cat $b/charge_full) energy_full=$(cat $b/energy_full) temp=$(cat $b/temp)"'
    fi
    scripts/m4-ssh.sh 'date +%s.%N
python3 -c "import time;print(\"CLK\",time.clock_gettime(time.CLOCK_MONOTONIC),time.clock_gettime(time.CLOCK_BOOTTIME))"
for c in /sys/devices/system/cpu/cpu[0-9]*; do
  echo "CPU $(basename $c) s0u=$(cat $c/cpuidle/state0/s2idle/usage 2>/dev/null) s1u=$(cat $c/cpuidle/state1/s2idle/usage 2>/dev/null) s1t=$(cat $c/cpuidle/state1/s2idle/time 2>/dev/null)"
done
b=/sys/class/power_supply/macsmc-battery
echo "BAT baac=$(cat $b/charge_counter) energy=$(cat $b/energy_now) volt=$(cat $b/voltage_now) ac=$(cat /sys/class/power_supply/macsmc-ac/online) status=$(cat $b/status)"
'"$extra"'
echo "SUS success=$(cat /sys/power/suspend_stats/success) fail=$(cat /sys/power/suspend_stats/fail)"
echo "IRQ-BEGIN"; cat /proc/interrupts; echo "IRQ-END"' > "$L/$1-snap.txt" 2>&1
    cat "$L/$1-snap.txt"
}

case "$cmd" in
snap|r7-snap) snap "$tag" ;;
freeze)
    : "${RIG_AGENT:?set RIG_AGENT to the lease holder}"
    # shellcheck source=scripts/rig-guard.sh
    RIG_ENFORCE=1 RIG_BYPASS=0 RIG_ALLOW_RECOVERY=0 source scripts/rig-guard.sh
    snap "$tag-before" | grep -E '^(CLK|BAT|SUS)'
    scripts/m4-ssh.sh 'date +%s; dmesg | tail -1; nohup sh -c "sync; sleep 2; echo freeze > /sys/power/state" >/dev/null 2>&1 & echo TRIGGERED' \
        > "$L/$tag-pre.txt" 2>&1
    date +%s >> "$L/$tag-pre.txt"; grep TRIGGERED "$L/$tag-pre.txt"
    ;;
wake)
    scripts/rig-wait.sh --timeout 300 m4 >/dev/null 2>&1 || { echo "NO SSH after 300 s" >&2; exit 1; }
    snap "$tag-after" | grep -E '^(CLK|BAT|SUS)'
    scripts/m4-ssh.sh 'cat /proc/sys/kernel/random/boot_id
e=$(dmesg | grep "PM: suspend entry" | tail -1 | sed "s/^\[ *\([0-9.]*\)\].*/\1/")
x=$(dmesg | grep "PM: suspend exit" | tail -1 | sed "s/^\[ *\([0-9.]*\)\].*/\1/")
echo "entry=$e exit=$x"
dmesg | awk -F"[][]" -v e="$e" "\$2+0>=e" | grep -E "SMC HID|Lid"
awk "NR==1||\$3>0" /sys/kernel/debug/wakeup_sources
echo "warn+:"; dmesg --level=emerg,alert,crit,err,warn | awk -F"[][]" -v e="$e" "\$2+0>=e" | grep -v "syslog message"
journalctl -b --no-pager -o short-monotonic | grep -iE "watchdog|dumped core" | tail -3
grep -E "^(pmp-gfx|gfx|ans) " /sys/kernel/debug/pm_genpd/pm_genpd_summary | tr -s " "' > "$L/$tag-wake.txt" 2>&1
    cat "$L/$tag-wake.txt"
    ;;
check)
    python3 - "$L/$tag-before-snap.txt" "$L/$tag-after-snap.txt" <<'PY'
import sys, re
def load(p):
    d = {"cpu": {}, "irq": {}}
    inirq = False
    for ln in open(p):
        t = ln.split()
        if not t: continue
        if t[0] == "IRQ-BEGIN": inirq = True; continue
        if t[0] == "IRQ-END": inirq = False; continue
        if inirq:
            if t[0].endswith(":"):
                cnt = [int(x) for x in t[1:15] if x.isdigit()]
                d["irq"][t[0][:-1] + " " + " ".join(t[15:])[:50]] = cnt[:2]
            continue
        if t[0] == "CLK": d["mono"], d["boot"] = float(t[1]), float(t[2])
        elif t[0] == "CPU": d["cpu"][t[1]] = {k: int(v or 0) for k, v in (x.split("=") for x in t[2:])}
        elif t[0] == "BAT": d["bat"] = dict(x.split("=") for x in t[1:])
        elif re.match(r"^\d+\.\d+$", t[0]): d["wall"] = float(t[0])
    return d
a, b = load(sys.argv[1]), load(sys.argv[2])
bad = []
for c in sorted(a["cpu"], key=lambda s: int(s[3:])):
    d1 = b["cpu"][c]["s1u"] - a["cpu"][c]["s1u"]; d0 = b["cpu"][c]["s0u"] - a["cpu"][c]["s0u"]
    dt = (b["cpu"][c]["s1t"] - a["cpu"][c]["s1t"]) / 1e6
    print(f"{c:6} state1 s2idle usage +{d1}  time +{dt:.1f} s  state0 +{d0}")
    if d1 < 1 or d0 != 0: bad.append(c)
wall = b["wall"] - a["wall"]; gap = (b["boot"] - b["mono"]) - (a["boot"] - a["mono"])
print(f"wall {wall:.1f} s, MONOTONIC +{b['mono']-a['mono']:.1f} s, BOOTTIME +{b['boot']-a['boot']:.1f} s, BOOTTIME-MONOTONIC grew {gap:.1f} s")
dq = int(b["bat"]["baac"]) - int(a["bat"]["baac"]); v = (int(a["bat"]["volt"]) + int(b["bat"]["volt"])) / 2e6
de = (int(b["bat"]["energy"]) - int(a["bat"]["energy"])) / 1e3
print(f"BAAC {dq:+d} mC -> {dq/1000*v/wall:+.3f} W over wall (V {v:.3f}); energy_now {de:+.1f} mWh -> {de*3.6/wall:+.3f} W; ac {a['bat']['ac']}->{b['bat']['ac']}")
deltas = []
for k, v in b["irq"].items():
    if k in a["irq"] and len(v) == 2 and len(a["irq"][k]) == 2:
        d0, d1 = v[0] - a["irq"][k][0], v[1] - a["irq"][k][1]
        if d0 or d1: deltas.append((d0 + d1, d0, d1, k))
for tot, d0, d1, k in sorted(deltas, reverse=True)[:8]:
    print(f"irq cpu0 +{d0:<6} cpu1 +{d1:<6} {k}")
print("s2idle per-CPU:", "PASS (every CPU entered state1 s2idle, state0 untouched)" if not bad else f"FAIL on {bad}")
PY
    ;;
*) echo "usage: snap|r7-snap|freeze|wake|check <tag>" >&2; exit 2 ;;
esac
