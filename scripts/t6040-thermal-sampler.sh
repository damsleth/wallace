#!/usr/bin/env bash
# 5078 thermal sampler. Runs on the M4 as root; requires the rig lease.
# Usage: t6040-thermal-sampler.sh <seconds> <outfile> [spinners] [-- command args...]
# Requires Bash >= 4.4, Python 3 and the adjacent t6040-thermal-watchdog.py. The independent
# watchdog owns all load, kills it if a complete sample is over 5 seconds old,
# and kills the sampler on stale monitoring. GPU workloads and descendants must
# remain in their sampler-owned process group. Never run external load separately.
# Abort at any die >= 100 C or battery >= 45 C, unreadable monitoring, a new
# WARN/Oops or a non-cpufreq cooling-device change. GPU-off errors are not exempt.
# Run detached (setsid nohup ... &). RESULT STOP is failure; RESULT OK is success.
set -u

read_value() {
    value=$(timeout 2 cat "$1" 2>/dev/null) || return 1
    [[ $value =~ ^-?[0-9]{1,6}$ ]] || return 1
}

thermal_main() {
    local sys=$1 proc=$2 secs=$3 out=$4 spin=$5 h l label name c ty v z tv
    shift 5
    local t0 wn on tn line p i watchdog="" watchdog_in watchdog_out reply script_dir gpu=""
    local -a pids=() dies=() bats=() load_pids=()
    local -A sensors=() cd0=()
    [[ $secs =~ ^[1-9][0-9]*$ && $spin =~ ^(0|[1-9][0-9]*)$ ]] || { echo 'invalid duration or spinner count' >&2; return 2; }
    script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
    command -v python3 >/dev/null && [ -r "$script_dir/t6040-thermal-watchdog.py" ] || { echo 'thermal watchdog unavailable' >&2; return 2; }
    if (( $# )); then
        [ "$1" = -- ] && (( $# > 1 )) || { echo 'expected -- command args...' >&2; return 2; }
        shift
        command -v "$1" >/dev/null || { echo 'GPU command unavailable' >&2; return 2; }
    fi
    parent_live() {
        local state
        kill -0 "$$" 2>/dev/null && state=$(timeout 2 ps -o stat= -p "$$" 2>/dev/null) && [[ -n $state && $state != *Z* ]]
    }
    stop() {
        trap '' INT TERM HUP
        for p in "${pids[@]}"; do kill "$p" 2>/dev/null || :; done
        for p in "${load_pids[@]}"; do kill -KILL "$p" 2>/dev/null || :; done
        [ -z "$gpu" ] || kill -KILL -- "-$gpu" 2>/dev/null || :
        if [ -n "$watchdog" ]; then
            kill -KILL "$watchdog" 2>/dev/null || :
            wait "$watchdog" 2>/dev/null || :
            watchdog=""
        fi
        wait 2>/dev/null || :
        echo "RESULT STOP $1 $2" | tee -a "$out"
        exit 3
    }
    trap 'stop 0 interrupted' INT TERM HUP
    h=""
    for l in "$sys"/class/hwmon/hwmon*/name; do
        [ "$(timeout 2 cat "$l" 2>/dev/null)" = macsmc_hwmon ] && h=${l%/name}
    done
    [ -n "$h" ] || { echo 'RESULT ABORT no macsmc_hwmon' | tee -a "$out"; return 2; }
    for l in "$h"/temp*_label; do
        label=$(timeout 2 cat "$l" 2>/dev/null) || { echo "RESULT ABORT unreadable label $l" | tee -a "$out"; return 2; }
        case "$label" in
            'CPU Die'*|'E-cluster '*|'P-cluster '*|'GPU '*)
                [ -z "${sensors[$label]+x}" ] || { echo "RESULT ABORT duplicate sensor $label" | tee -a "$out"; return 2; }
                sensors[$label]=${l%_label}_input
                dies+=("${l%_label}_input") ;;
            'Battery Hotspot'|'Battery 1'|'Battery 2')
                [ -z "${sensors[$label]+x}" ] || { echo "RESULT ABORT duplicate sensor $label" | tee -a "$out"; return 2; }
                sensors[$label]=${l%_label}_input ;;
        esac
    done
    for label in 'CPU Die Max' 'E-cluster Tex0' 'E-cluster Tex1' 'E-cluster Tex2' 'E-cluster Tex3' \
        'P-cluster Tpx0' 'P-cluster Tpx1' 'P-cluster Tpx2' 'P-cluster Tpx3' 'P-cluster Tpx4' 'P-cluster Tpx5' \
        'P-cluster Tpx8' 'P-cluster Tpx9' 'P-cluster TpxA' 'P-cluster TpxB' 'P-cluster TpxC' 'P-cluster TpxD' \
        'GPU Tg05' 'GPU Tg0S' 'GPU Tg0Y' 'GPU Tg0k' 'GPU Tg0z' 'GPU Tg1V' 'GPU Tg1l'; do
        [ -n "${sensors[$label]:-}" ] || { echo "RESULT ABORT missing die sensor $label" | tee -a "$out"; return 2; }
    done
    for label in 'Battery 1' 'Battery 2'; do
        [ -n "${sensors[$label]:-}" ] || { echo "RESULT ABORT missing battery sensor $label" | tee -a "$out"; return 2; }
        bats+=("${sensors[$label]}")
    done
    [ -z "${sensors[Battery Hotspot]:-}" ] || bats+=("${sensors[Battery Hotspot]}")
    for c in "$sys"/class/thermal/cooling_device*; do
        [ -e "$c" ] || continue
        read_value "$c/cur_state" || { echo "RESULT ABORT cooling device unreadable $c" | tee -a "$out"; return 2; }
        cd0[$c]=$value
    done
    read_value "$proc/sys/kernel/tainted" || { echo 'RESULT ABORT taint unreadable' | tee -a "$out"; return 2; }
    local taint0=$value warn0 oops0
    read_value "$sys/kernel/warn_count" || { echo 'RESULT ABORT warn_count unreadable' | tee -a "$out"; return 2; }; warn0=$value
    read_value "$sys/kernel/oops_count" || { echo 'RESULT ABORT oops_count unreadable' | tee -a "$out"; return 2; }; oops0=$value

    sample() {
        line="t=$SECONDS"
        for l in "${bats[@]}"; do
            read_value "$l" || stop 1 "battery sensor unreadable $l"
            v=$value; [[ $v == -* ]] || { (( 10#$v >= 45000 )) && stop 1 "battery $v mC on $l"; }
            line="$line $(basename "$l")=$v"
        done
        for l in "${dies[@]}"; do
            read_value "$l" || stop 2 "die sensor unreadable $l"
            v=$value
            [[ $v == -* ]] || { (( 10#$v >= 100000 )) && stop 2 "die $v mC on $l"; }
            line="$line $(basename "$l")=$v"
        done
        for z in "$sys"/class/thermal/thermal_zone*; do
            [ -e "$z" ] || continue
            ty=$(timeout 2 cat "$z/type" 2>/dev/null) || stop 3 "zone type unreadable $z"
            read_value "$z/temp" || stop 3 "zone unreadable $ty"
            tv=$value; line="$line z:$ty=$tv"
            case "$ty" in cpu-*|gpu-*|gpu[0-6]-thermal) [[ $tv == -* ]] || { (( 10#$tv >= 100000 )) && stop 2 "die zone $ty $tv mC"; } ;; esac
        done
        read_value "$sys/kernel/warn_count" || stop 3 'warn_count unreadable'; wn=$value
        read_value "$sys/kernel/oops_count" || stop 3 'oops_count unreadable'; on=$value
        read_value "$proc/sys/kernel/tainted" || stop 3 'taint unreadable'; tn=$value
        (( wn > warn0 )) && stop 3 'new kernel WARN'
        (( on > oops0 )) && stop 3 'new kernel Oops'
        (( (tn & ~taint0) & (512 | 128) )) && stop 3 'new kernel WARN/Oops taint'
        for c in "${!cd0[@]}"; do
            ty=$(timeout 2 cat "$c/type" 2>/dev/null) || stop 4 "cooling type unreadable $c"
            read_value "$c/cur_state" || stop 4 "cooling state unreadable $ty"
            line="$line cd:$ty=$value"
            case "$ty" in cpufreq-*) ;; *) [ "$value" = "${cd0[$c]}" ] || stop 4 "cooling device $ty changed state" ;; esac
        done
        echo "$line" >> "$out" || stop 3 'sample output unavailable'
    }
    trap '' PIPE
    coproc WATCH { exec python3 -u "$script_dir/t6040-thermal-watchdog.py" "$$" "$spin" "$out" "$@"; }
    watchdog=$WATCH_PID; watchdog_in=${WATCH[1]}; watchdog_out=${WATCH[0]}
    IFS= read -r -t 5 reply <&"$watchdog_out" && [ "$reply" = READY ] || stop 3 'thermal watchdog unavailable'
    echo "WATCHDOG pid=$watchdog" >> "$out" || stop 3 'sample output unavailable'
    sample
    printf H >&"$watchdog_in" && IFS= read -r -t 5 reply <&"$watchdog_out" && [ "$reply" = FRESH ] || stop 3 'thermal watchdog unavailable'
    # Keep slow diagnostic reads off the safety-monitoring path.
    (
        while parent_live; do
            line="telemetry t=$SECONDS"
            for l in "$h"/temp*_label; do
                label=$(timeout 2 cat "$l" 2>/dev/null) || label=ERR
                v=$(timeout 2 cat "${l%_label}_input" 2>/dev/null) || v=ERR
                line="$line ${label// /_}=$v"
            done
            for l in "$h"/fan*_input "$h"/power*_input; do
                [ -e "$l" ] || continue
                v=$(timeout 2 cat "$l" 2>/dev/null) || v=ERR
                line="$line $(basename "$l")=$v"
            done
            for l in "$sys"/devices/system/cpu/cpufreq/policy*; do
                [ -e "$l" ] || continue
                for name in scaling_max_freq scaling_cur_freq cpuinfo_cur_freq; do
                    v=$(timeout 2 cat "$l/$name" 2>/dev/null) || v=ERR
                    line="$line $(basename "$l"):$name=$v"
                done
            done
            line="$line pmp=$(timeout 2 find "$sys/kernel/debug/apple-pmp-report" -type f -exec cat {} + 2>/dev/null | tr -d ' ' | tr '\n' ',')"
            echo "$line" >> "$out" || exit 1
            sleep 1
        done
    ) &
    local logger=$!
    pids+=("$logger")
    printf S >&"$watchdog_in" && IFS= read -r -t 5 reply <&"$watchdog_out" && [[ $reply == LOAD* ]] || stop 3 'thermal watchdog unavailable'
    read -r -a load_pids <<< "${reply#LOAD }"
    if (( $# )); then gpu=${load_pids[${#load_pids[@]}-1]}; fi
    echo "LOAD pids=$logger ${reply#LOAD }" >> "$out" || stop 3 'sample output unavailable'
    t0=$SECONDS
    while :; do
        sample
        printf H >&"$watchdog_in" && IFS= read -r -t 5 reply <&"$watchdog_out" && [ "$reply" = FRESH ] || stop 3 'thermal watchdog unavailable'
        for p in "${pids[@]}"; do kill -0 "$p" 2>/dev/null || stop 3 'telemetry process stopped'; done
        (( SECONDS - t0 >= secs )) && break
        sleep 1
    done
    for p in "${pids[@]}"; do kill "$p" 2>/dev/null || :; done
    printf Q >&"$watchdog_in" && wait "$watchdog" || stop 3 'thermal watchdog failed'
    watchdog=""
    wait 2>/dev/null || :
    trap - INT TERM HUP PIPE
    echo 'RESULT OK' | tee -a "$out"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    thermal_main /sys /proc "${1:?seconds}" "${2:?outfile}" "${3:-0}" "${@:4}"
fi
