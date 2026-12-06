#!/usr/bin/env bash
# Ticket 5050. Runs on the M4's Linux root as root, under the rig lease, with CJ present.
# prep requires the test tools already installed and unpacks the two pinned packages into a NEW prefix.
# run writes a log bundle, uses the prefix without changing the root Mesa, and exits 0 PASS, 1 FAIL, 3 ABORT.
# selftest exercises offline checks. The CTS, Vulkan and GBM render executable hashes are required for prep/run.
# Env: PKG, MESA_PREFIX (default /run/mesa-aurora), LOOP_S (600), DEQP_BIN, DEQP_SHA256,
#      VK_RENDER_BIN, VK_RENDER_SHA256, GL_RENDER_BIN, GL_RENDER_SHA256. Use absolute paths outside PATH.
# Stops: die >= 100 C, any battery >= 45 C, sensor errors, kernel GPU fault, or unexpected timeout.
# Run detached: setsid nohup /root/t6040-gpu-smoke.sh run > /root/5050.out 2>&1 &
set -u
MESA_PREFIX=${MESA_PREFIX:-/run/mesa-aurora}; LOOP_S=${LOOP_S:-600}; WANT='G16S|T6040'
MESA_SHA=5412308ff05a9e9294e5e791965cf11a91db4f812722254924e90e32728ba743
VKA_SHA=c2e68f4c7c5baf802bdaa8bed87d05549ae9c3ab2ceba232c0a09597c0627c2f
FATAL='GPU fault|Interface is mismatched|Oops|BUG:|SError|Internal error|Call trace|Kernel panic'
GPUWORD='asahi|aurora|agx|gpu|rtkit|pmp'; GPUBAD='fault|crash|time(d)? ?out|error|fail'

scan() { awk -v F="$FATAL" -v W="$GPUWORD" -v B="$GPUBAD" \
    '{l=tolower($0)} $0 ~ F || (l ~ W && l ~ B) {print; n++} END {exit n ? 0 : 1}'; }

cts_pass() { awk '
    /^Test case / { cases++; if ($0 == "Test case '\''dEQP-VK.api.smoke.triangle'\''..") selected=1; else selected=0 }
    selected && /^[[:space:]]*Pass \(/ { passed++ }
    selected && /^[[:space:]]*(Fail|NotSupported|QualityWarning|CompatibilityWarning|InternalError|ResourceError|DeviceLost|Waiver|Crash|Timeout)([[:space:](]|$)/ { bad++ }
    /^[[:space:]]*Passed:[[:space:]]*1\/1([[:space:]]|$)/ { summary++ }
    END { exit !(cases == 1 && passed == 1 && summary == 1 && !bad) }'; }

render_pass() { awk -v api="$1" -v seconds="$2" -v want="$WANT" '
    $1 == api "_RENDER_DEVICE" {
        devices++
        name=tolower($0)
        if (name ~ tolower(want) && name !~ /llvmpipe|softpipe|lavapipe|swrast|software|cpu/) hardware++
    }
    $1 == api "_RENDER_PASS" {
        summaries++
        if (NF == 5 && $2 == "seconds=" seconds && $3 ~ /^frames=[1-9][0-9]*$/ &&
            $4 == "verified=" substr($3, 8) && $5 ~ /^elapsed_ms=[0-9]+$/ &&
            substr($5, 12) + 0 >= seconds * 1000) passed++
    }
    END { exit !(devices == 1 && hardware == 1 && summaries == 1 && passed == 1) }'; }

asahi_render_node() {
    local node driver found=
    for node in /dev/dri/renderD*; do
        [ -c "$node" ] || continue
        driver=$(readlink -f "/sys/class/drm/${node##*/}/device/driver") || continue
        case "${driver##*/}" in aurora|asahi) ;; *) continue ;; esac
        [ -z "$found" ] || return 1
        found=$node
    done
    [ -n "$found" ] && printf '%s\n' "$found"
}

sensor_kind() { case "$1" in
    'CPU Die '*|'E-cluster '*|'P-cluster '*|'GPU '*) echo die ;;
    'Battery Hotspot'|'Battery 1'|'Battery 2') echo battery ;;
    *) echo other ;;
esac; }
zone_is_die() { case "$1" in cpu-*|gpu-*|cpu*-thermal|gpu*-thermal) return 0 ;; *) return 1 ;; esac; }
sample_fresh() {
    [[ $1 =~ ^[0-9]+$ && $2 =~ ^[0-9]+$ ]] && [ "$1" -ge "$2" ] && [ $(($1 - $2)) -lt 15 ]
}
fresh_sample() {
    local stamp now rest
    [ -f "$1" ] && read -r stamp < "$1" && read -r now rest < /proc/uptime || return 1
    sample_fresh "${now%%.*}" "$stamp"
}
monitor_ok() { kill -0 "$1" 2>/dev/null && kill -0 "$2" 2>/dev/null && fresh_sample "$3"; }
heartbeat() {
    local now rest
    read -r now rest < /proc/uptime || return 1
    printf '%s\n' "${now%%.*}" > "$1.next" && mv "$1.next" "$1"
}
stop_load() { if [ -s load.pid ]; then p=$(cat load.pid); kill -KILL -- "-$p" 2>/dev/null || kill -KILL "$p" 2>/dev/null; fi; }
watch_load() {
  heartbeat watchdog.time || { echo 'watchdog heartbeat write failed' > ABORT; stop_load; }
  ( count=0; last=$(cut -d. -f1 /proc/uptime)
  while kill -0 "$pid" 2>/dev/null; do
    if ! heartbeat watchdog.time; then echo 'watchdog heartbeat write failed' > ABORT; stop_load; exit; fi
    if ! monitor_ok "$SAMP" "$DMESG" sample.time; then
        [ -e ABORT ] || echo 'monitor stopped or sample stale' > ABORT; stop_load; exit
    fi
    if [ "${progress_log:-}" ]; then
        now=$(cut -d. -f1 /proc/uptime); n=$(grep -c '^GL_RENDER_PROGRESS ' "$progress_log" || true)
        if [ "$n" -gt "$count" ]; then count=$n; last=$now; fi
        if [ $((now - last)) -ge 45 ]; then echo 'GL soak made no progress for 45 s' > ABORT; stop_load; exit; fi
    fi
    sleep 1
  done ) & watchdog=$!; }
wait_load() {
    while kill -0 "$pid" 2>/dev/null; do
        if ! monitor_ok "$SAMP" "$DMESG" sample.time || ! kill -0 "$watchdog" 2>/dev/null || ! fresh_sample watchdog.time; then
            if kill -0 "$pid" 2>/dev/null; then
                [ -e ABORT ] || echo 'monitor or watchdog stopped or stale' > ABORT; stop_load
            fi
            break
        fi
        sleep 1
    done
    wait "$pid"; e=$?; stop_load; : > load.pid
    kill -KILL "$watchdog" 2>/dev/null; wait "$watchdog" 2>/dev/null
}

load_result() {
    local status=$1; shift
    [ -e ABORT ] && return 3
    case "$status" in
        124|137) echo "load timed out or was killed: $* (exit $status)" > ABORT; return 3 ;;
    esac
    return "$status"
}

pinned_tool() {
    local path actual
    [[ $2 =~ ^[0-9a-f]{64}$ ]] || { echo "missing or invalid $3 SHA-256" >&2; return 1; }
    path=$(command -v "$1") && [ -f "$path" ] && [ -x "$path" ] || { echo "missing executable $1" >&2; return 1; }
    actual=$(sha256sum -- "$path") && [ "${actual%% *}" = "$2" ] || { echo "$3 executable hash mismatch" >&2; return 1; }
    printf '%s\n' "$path"
}
tools() {
    local cmd
    for cmd in eglinfo vulkaninfo; do
        command -v "$cmd" >/dev/null || { echo "missing $cmd"; return 1; }
    done
    DEQP=$(pinned_tool "${DEQP_BIN:-deqp-vk}" "${DEQP_SHA256:-}" CTS) &&
        VK_RENDER=$(pinned_tool "${VK_RENDER_BIN:-t6040-vk-render}" "${VK_RENDER_SHA256:-}" Vulkan-render) &&
        GL_RENDER=$(pinned_tool "${GL_RENDER_BIN:-t6040-gl-render}" "${GL_RENDER_SHA256:-}" GL-render)
}

selftest() {
    for bad in "aurora 406400000.gpu: GPU fault at 0x1500000" "asahi: Interface is mismatched" \
               "rtkit: firmware crash detected" "asahi: Initialization timed out" "Internal error: Oops: 96000004"; do
        echo "$bad" | scan >/dev/null || { echo "selftest FAIL: missed '$bad'"; exit 1; }
    done
    for ok in "aurora 406400000.gpu: GPU firmware initialized" "wlan0: authentication timed out" "nvme0: 12 queues"; do
        echo "$ok" | scan >/dev/null && { echo "selftest FAIL: false hit '$ok'"; exit 1; }
    done
    sensor_value 99999 100000 && sensor_value 44999 45000 && sensor_value -4000 100000 || exit 1
    power_value 0 && power_value 12345 && ! power_value -1 && ! power_value broken || exit 1
    for value in 100000 '' broken --1; do sensor_value "$value" 100000 && { echo "selftest FAIL: sensor $value"; exit 1; }; done
    for label in 'CPU Die Max' 'CPU Die Extra' 'P-cluster TpxD' 'E-cluster Tex3' 'GPU Tg04'; do
        [ "$(sensor_kind "$label")" = die ] || { echo "selftest FAIL: ignored $label"; exit 1; }
    done
    [ "$(sensor_kind 'Battery 2')" = battery ] && [ "$(sensor_kind 'SMC TAOL')" = other ] || exit 1
    zone_is_die gpu0-thermal && zone_is_die cpu0-thermal && ! zone_is_die battery-thermal || exit 1
    sample_fresh 100 86 && ! sample_fresh 100 85 && ! sample_fresh 100 101 && ! sample_fresh 100 bad || exit 1
    if [ -r /proc/uptime ]; then
        file=$(mktemp) || exit 1
        read -r now rest < /proc/uptime; now=${now%%.*}
        printf '%s\n' "$now" > "$file"
        monitor_ok "$$" "$$" "$file" || { rm -f "$file"; exit 1; }
        printf '%s\n' "$((now + 60))" > "$file"
        if monitor_ok "$$" "$$" "$file"; then rm -f "$file"; exit 1; fi
        if [ "$now" -ge 15 ]; then
            printf '%s\n' "$((now - 15))" > "$file"
            if monitor_ok "$$" "$$" "$file"; then rm -f "$file"; exit 1; fi
        fi
        rm -f "$file"
        if [ "$now" -ge 15 ] && command -v setsid >/dev/null; then
            (
                dir=$(mktemp -d) || exit 1; cd "$dir" || exit 1
                sleep 30 & SAMP=$!; DMESG=$$
                # shellcheck disable=SC2030
                pid=
                trap 'kill -KILL "$SAMP" ${pid:+"$pid"} 2>/dev/null; rm -rf "$dir"' EXIT
                kill -STOP "$SAMP"; printf '0\n' > sample.time
                setsid sleep 3 & pid=$!; echo "$pid" > load.pid
                watch_load; wait "$watchdog"; wait "$pid" 2>/dev/null; load_rc=$?
                [ -f ABORT ] && kill -0 "$SAMP" 2>/dev/null && [ "$load_rc" -eq 137 ]
            ) || { echo 'selftest FAIL: stale monitor did not stop load'; exit 1; }
            (
                dir=$(mktemp -d) || exit 1; cd "$dir" || exit 1
                SAMP=$$; DMESG=$$; pid=; watchdog=
                trap 'kill -KILL ${pid:+"$pid"} ${watchdog:+"$watchdog"} 2>/dev/null; rm -rf "$dir"' EXIT
                read -r now rest < /proc/uptime; printf '%s\n' "${now%%.*}" > sample.time
                printf '0\n' > watchdog.time; sleep 30 & watchdog=$!; kill -STOP "$watchdog"
                setsid sleep 3 & pid=$!; echo "$pid" > load.pid
                wait_load; [ -f ABORT ] && [ "$e" -eq 137 ]
            ) || { echo 'selftest FAIL: stale watchdog did not stop load'; exit 1; }
        fi
    fi
    (
        dir=$(mktemp -d) || exit 1; cd "$dir" || exit 1
        trap 'rm -rf "$dir"' EXIT
        for status in 124 137; do
            load_result "$status" test-load; [ "$?" -eq 3 ] && grep -q "exit $status" ABORT || exit 1
            rm ABORT
        done
        load_result 1 test-load; [ "$?" -eq 1 ] && [ ! -e ABORT ]
    ) || { echo 'selftest FAIL: incorrect timeout verdict'; exit 1; }
    good="$(printf "Test case 'dEQP-VK.api.smoke.triangle'..\n  Pass (Rendering succeeded)\n\nDONE!\n\nTest run totals:\n  Passed:        1/1 (100.0%%)\n  Failed:        0/1 (0.0%%)\n")"
    printf '%s\n' "$good" | cts_pass || { echo 'selftest FAIL: CTS pass missed'; exit 1; }
    for bad in "$(printf "Test case 'dEQP-VK.api.smoke.other'..\n  Pass (Pass)\nPassed: 1/1\n")" \
               "$(printf "Test case 'dEQP-VK.api.smoke.triangle'..\n  Fail (Fail)\nPassed: 1/1\n")" \
               "$(printf "Test case 'dEQP-VK.api.smoke.triangle'..\n  Pass (Pass)\nPassed: 0/1\n")" \
               "$(printf "Test case 'dEQP-VK.api.smoke.triangle'..\n  Pass (Pass)\n  Fail (Fail)\nPassed: 1/1\n")" \
               "$(printf "Test case 'dEQP-VK.api.smoke.triangle'..\n  Pass (Pass)\n  DeviceLost (Lost)\nPassed: 1/1\n")"; do
        printf '%s\n' "$bad" | cts_pass && { echo 'selftest FAIL: false CTS pass'; exit 1; }
    done
    device='VK_RENDER_DEVICE Apple G16S'
    report='VK_RENDER_PASS seconds=60 frames=200 verified=200 elapsed_ms=60000'
    printf '%s\n' "$device" "$report" | render_pass VK 60 || { echo 'selftest FAIL: completed Vulkan run rejected'; exit 1; }
    printf '%s\n' 'GL_RENDER_DEVICE Apple G16S' 'GL_RENDER_PASS seconds=600 frames=400 verified=400 elapsed_ms=600000' |
        render_pass GL 600 || { echo 'selftest FAIL: completed GL soak rejected'; exit 1; }
    for bad in 'VK_RENDER_PASS seconds=60 frames=200 verified=199 elapsed_ms=60000' \
               'VK_RENDER_PASS seconds=60 frames=200 verified=200 elapsed_ms=59999' \
               'VK_RENDER_PASS seconds=59 frames=200 verified=200 elapsed_ms=60000' \
               'VK_RENDER_PASS seconds=60 frames=0 verified=0 elapsed_ms=60000'; do
        printf '%s\n' "$device" "$bad" | render_pass VK 60 && { echo 'selftest FAIL: incomplete Vulkan run accepted'; exit 1; }
    done
    if printf '%s\n' 'VK_RENDER_DEVICE llvmpipe G16S' "$report" | render_pass VK 60 ||
       printf '%s\n' "$device" "$report" "$report" | render_pass VK 60 ||
       printf '%s\n' 'GL_RENDER_DEVICE Apple G16S' 'GL_RENDER_PASS seconds=600 frames=400 verified=400 elapsed_ms=599999' | render_pass GL 600; then
        echo 'selftest FAIL: software, partial or duplicate render result accepted'; exit 1
    fi
    echo "selftest OK"
}

prep() {
    tools || { echo 'PREP FAIL: pinned test tools unavailable'; exit 1; }
    llvm=$(pacman -Q llvm-libs 2>/dev/null) || { echo "PREP FAIL: llvm-libs missing"; exit 1; }
    [ "$llvm" = 'llvm-libs 23.1.4-1.1' ] || { echo "PREP FAIL: incompatible $llvm"; exit 1; }
    PKG=${PKG:-$(findmnt -nt exfat -o TARGET | head -1)/pkg/mesa-aurora}
    mesa=; vka=
    for f in "$PKG"/*.pkg.tar.xz; do
        [ -f "$f" ] || continue
        case "$(sha256sum "$f" | cut -d' ' -f1)" in
            "$MESA_SHA") mesa=$f ;;
            "$VKA_SHA") vka=$f ;;
        esac
    done
    [ -n "$mesa" ] && [ -n "$vka" ] || { echo "PREP FAIL: both pinned packages required in $PKG"; exit 1; }
    tar_bin=$(type -P tar) || { echo 'PREP FAIL: tar not found'; exit 1; }
    mkdir "$MESA_PREFIX" || { echo "PREP FAIL: prefix must not already exist: $MESA_PREFIX"; exit 1; }
    if ! "$tar_bin" -xJf "$mesa" -C "$MESA_PREFIX" usr || ! "$tar_bin" -xJf "$vka" -C "$MESA_PREFIX" usr; then
        echo "PREP FAIL: extraction failed; discard the incomplete prefix manually"; exit 1; fi
    printf '%s\n%s\n' "$MESA_SHA" "$VKA_SHA" > "$MESA_PREFIX/.5050-pinned" || exit 1
    echo "PREP OK: G16 Mesa in $MESA_PREFIX"
}

mesa_env() {
    P=$MESA_PREFIX/usr
    [ "$(cat "$MESA_PREFIX/.5050-pinned" 2>/dev/null)" = "$(printf '%s\n%s' "$MESA_SHA" "$VKA_SHA")" ] &&
        [ -e "$P/lib/dri/asahi_dri.so" ] && [ -e "$P/lib/libvulkan_asahi.so" ] || {
        echo "ABORT: pinned Mesa missing from $MESA_PREFIX; run prep"; return 3; }
    export LD_LIBRARY_PATH=$P/lib LIBGL_DRIVERS_PATH=$P/lib/dri GBM_BACKENDS_PATH=$P/lib/gbm
    export __EGL_VENDOR_LIBRARY_FILENAMES=$P/share/glvnd/egl_vendor.d/50_mesa.json
    unset VK_ICD_FILENAMES VK_ADD_DRIVER_FILES VK_LOADER_DRIVERS_SELECT VK_LOADER_DRIVERS_DISABLE
    export VK_DRIVER_FILES=$P/share/vulkan/icd.d/asahi_icd.json
}

sensor_value() { [[ $1 =~ ^-?[0-9]+$ ]] && [ "$1" -lt "$2" ]; }
power_value() { [[ $1 =~ ^[0-9]+$ ]]; }

run() {
    OUT=${OUT:-/root/5050/$(date +%Y%m%d-%H%M%S)}
    if ! mkdir -p "$(dirname "$OUT")" || ! mkdir "$OUT" || ! cd "$OUT"; then
        echo "ABORT: cannot create new output directory $OUT"; exit 3; fi
    OUT=$(pwd); R=$OUT/RESULT; : > "$R"; rc=0; SAMP=; DMESG=
    say() { echo "== $(date +%T) $*"; }
    res() { echo "$*" | tee -a "$R"; case "$1" in FAIL) rc=1 ;; esac; }
    fin() {
        [ -n "$SAMP" ] && kill "$SAMP" 2>/dev/null
        [ -n "$DMESG" ] && kill "$DMESG" 2>/dev/null
        [ -n "$SAMP" ] && wait "$SAMP" 2>/dev/null
        [ -n "$DMESG" ] && wait "$DMESG" 2>/dev/null
        if [ -f dmesg.delta ]; then
            if scan < dmesg.delta > dmesg.bad; then echo "kernel fault: $(head -1 dmesg.bad)" > ABORT; res FAIL "5 dmesg: $(head -1 dmesg.bad)"; else res PASS "5 dmesg delta clean"; fi
        fi
        [ -e ABORT ] && { res ABORT "$(cat ABORT)"; rc=3; }
        case "$rc" in 0) result=PASS ;; 3) result=ABORT ;; *) result=FAIL ;; esac
        echo "RESULT $result" | tee -a "$R"
        tar -czf "$OUT.tar.gz" -C "$(dirname "$OUT")" "$(basename "$OUT")" || rc=3
        say "bundle $OUT.tar.gz"; exit "$rc"
    }
    abort() { echo "$*" > ABORT; fin; }
    trap 'stop_load; abort interrupted' HUP INT TERM
    case "$LOOP_S" in ''|*[!0-9]*|0) abort 'invalid LOOP_S' ;; esac
    [ "$LOOP_S" -eq 600 ] || abort 'LOOP_S must be 600 seconds'
    mesa_env || abort 'pinned Mesa unavailable'
    [ "$(pacman -Q llvm-libs 2>/dev/null)" = 'llvm-libs 23.1.4-1.1' ] || abort 'incompatible llvm-libs'
    tools || abort 'pinned test tools unavailable'
    H=; for h in /sys/class/hwmon/hwmon*; do [ "$(timeout 2 cat "$h/name" 2>/dev/null)" = macsmc_hwmon ] && H=$h; done
    [ -n "$H" ] || abort 'macsmc_hwmon missing'
    DIES=(); BATS=(); found='|'; PSTR=
    for l in "$H"/temp*_label; do
        [ -e "$l" ] || continue
        label=$(timeout 2 cat "$l" 2>/dev/null) || abort "unreadable sensor label $l"
        case "$(sensor_kind "$label")" in
            die) DIES+=("${l%_label}_input"); found="$found$label|" ;;
            battery) BATS+=("${l%_label}_input"); found="$found$label|" ;;
        esac
    done
    for label in 'CPU Die Max' 'E-cluster Tex0' 'E-cluster Tex1' 'E-cluster Tex2' 'E-cluster Tex3' \
        'P-cluster Tpx0' 'P-cluster Tpx1' 'P-cluster Tpx2' 'P-cluster Tpx3' 'P-cluster Tpx4' 'P-cluster Tpx5' \
        'P-cluster Tpx8' 'P-cluster Tpx9' 'P-cluster TpxA' 'P-cluster TpxB' 'P-cluster TpxC' 'P-cluster TpxD' \
        'GPU Tg05' 'GPU Tg0S' 'GPU Tg0Y' 'GPU Tg0k' 'GPU Tg0z' 'GPU Tg1V' 'GPU Tg1l' 'Battery 1' 'Battery 2'; do
        case "$found" in *"|$label|"*) ;; *) abort "required sensor missing: $label" ;; esac
    done
    for l in "$H"/power*_label; do
        [ "$(timeout 2 cat "$l" 2>/dev/null)" = 'Total System Power' ] && PSTR=${l%_label}_input
    done
    [ -n "$PSTR" ] || abort 'Total System Power sensor missing'
    dmesg > dmesg.start || abort 'cannot read kernel log'
    : > dmesg.delta
    stdbuf -oL dmesg --follow-new > dmesg.delta 2> dmesg.follow.err & DMESG=$!
    ( while :; do
        read -r sample_start rest < /proc/uptime || sample_start=
        sample_start=${sample_start%%.*}
        if [[ ! $sample_start =~ ^[0-9]+$ ]]; then echo 'monotonic clock unreadable' > ABORT; stop_load; exit 3; fi
        line="t=$sample_start"; why=
        for d in "${DIES[@]}"; do v=$(timeout 2 cat "$d" 2>/dev/null) || v=
            sensor_value "$v" 100000 || { why="die unsafe or unreadable: $d $v"; break; }
            line="$line $(basename "$d")=$v"
        done
        if [ -z "$why" ]; then for b in "${BATS[@]}"; do v=$(timeout 2 cat "$b" 2>/dev/null) || v=
            sensor_value "$v" 45000 || { why="battery unsafe or unreadable: $b $v"; break; }
            line="$line $(basename "$b")=$v"
        done; fi
        if [ -z "$why" ]; then for z in /sys/class/thermal/thermal_zone*; do
            [ -e "$z/type" ] || continue
            ty=$(timeout 2 cat "$z/type" 2>/dev/null) || { why="zone type unreadable: $z"; break; }
            if zone_is_die "$ty"; then
                v=$(timeout 2 cat "$z/temp" 2>/dev/null) || v=
                sensor_value "$v" 100000 || { why="die zone unsafe or unreadable: $ty $v"; break; }
                line="$line z:$ty=$v"
            fi
        done; fi
        if [ -z "$why" ]; then
            v=$(timeout 2 cat "$PSTR" 2>/dev/null) || v=
            if power_value "$v"; then line="$line power_uW=$v"; else why="system power unreadable: $PSTR $v"; fi
        fi
        echo "$line" >> samples.txt || why='sample log write failed'
        kill -0 "$DMESG" 2>/dev/null || why='kernel log monitor stopped'
        scan < dmesg.delta > dmesg.bad && why="kernel fault: $(head -1 dmesg.bad)"
        if [ -n "$why" ]; then echo "$why" > ABORT; echo "== ABORT $why"; stop_load; exit 3; fi
        if ! printf '%s\n' "$sample_start" > sample.time.next || ! mv sample.time.next sample.time; then
            echo 'sample heartbeat write failed' > ABORT; stop_load; exit 3
        fi
        sleep 5
      done ) & SAMP=$!
    load() {
        s=$1; log=$2; shift 2
        [ -e ABORT ] && return 3
        if ! monitor_ok "$SAMP" "$DMESG" sample.time; then echo 'monitor stopped or sample stale' > ABORT; return 3; fi
        command -v "$1" >/dev/null || { echo "missing: $1" > "$log"; return 127; }
        setsid timeout -k 5 "$s" "$@" > "$log" 2>&1 & pid=$!; echo "$pid" > load.pid
        watch_load; [ -e ABORT ] && stop_load
        wait_load
        load_result "$e" "$@"
    }
    hw() { grep -aEi 'renderer|deviceName' "$1" | grep -aEi "$WANT" | grep -avEi 'llvmpipe|softpipe|lavapipe|swrast' | head -1; }
    { uname -a; cat /proc/cmdline; ls -l /dev/dri/ 2>&1; cat /sys/module/{aurora,asahi}/parameters/debug_flags 2>&1
      env | grep -E 'LD_LIBRARY|LIBGL|GBM|EGL|VK_'; sha256sum -- "$DEQP" "$VK_RENDER" "$GL_RENDER"; pacman -Q mesa mesa-utils vulkan-tools llvm-libs 2>&1; } > env.txt 2>&1
    for ((attempt=0; attempt<15; attempt++)); do
        [ -e ABORT ] && fin
        monitor_ok "$SAMP" "$DMESG" sample.time && break
        if ! kill -0 "$SAMP" 2>/dev/null || ! kill -0 "$DMESG" 2>/dev/null; then abort 'monitor stopped'; fi
        sleep 1
    done
    monitor_ok "$SAMP" "$DMESG" sample.time || abort 'no fresh initial sample'
    sleep 6; [ -e ABORT ] && fin
    monitor_ok "$SAMP" "$DMESG" sample.time || abort 'monitor stopped or sample stale'
    cp samples.txt samples.idle; say "idle sample: $(tail -1 samples.idle)" | tee -a "$R"
    RN=$(asahi_render_node) || abort 'expected exactly one Asahi/Aurora DRM render node'
    say '1 eglinfo (default GBM probe, diagnostic)'
    load 60 1-eglinfo.txt eglinfo -B -p gbm; [ -e ABORT ] && fin
    say '1 direct GBM/EGL GLES draw and readback'
    load 20 1-gl-probe.txt "$GL_RENDER" --render-node "$RN" --seconds 1; e=$?; [ -e ABORT ] && fin
    if [ "$e" -ne 0 ] || ! render_pass GL 1 < 1-gl-probe.txt; then res FAIL '1 GL: no verified G16S draw on the render node'; fin; fi
    res PASS "1 GL: $(grep '^GL_RENDER_DEVICE ' 1-gl-probe.txt) on $RN"
    say "2 vulkaninfo"; load 60 2-vulkaninfo.txt vulkaninfo --summary; e=$?; [ -e ABORT ] && fin
    g=$(hw 2-vulkaninfo.txt)
    if [ "$e" -ne 0 ] || [ -z "$g" ]; then res FAIL '2 vulkaninfo: no G16S device'; fin; fi
    res PASS "2 vulkaninfo: $g"
    say '3 Vulkan CTS: one offscreen triangle'
    load 90 3-vk-triangle.txt "$DEQP" --deqp-case=dEQP-VK.api.smoke.triangle --deqp-log-filename="$OUT/3-vk-triangle.qpa" --deqp-log-images=disable --deqp-log-shader-sources=disable
    e=$?; [ -e ABORT ] && fin
    if [ "$e" -ne 0 ] || ! cts_pass < 3-vk-triangle.txt; then res FAIL '3 Vulkan CTS: one triangle did not pass'; fin; fi
    res PASS '3 Vulkan CTS: one verified triangle'
    say '3 sustained GBM GLES render, at least 60 s'
    load 90 3-gl-render.txt "$GL_RENDER" --render-node "$RN" --seconds 60
    e=$?; [ -e ABORT ] && fin
    if [ "$e" -ne 0 ] || ! render_pass GL 60 < 3-gl-render.txt; then
        res FAIL '3 GL load: incomplete render, wrong device or failed readback'; fin
    fi
    res PASS "3 GL load: $(grep '^GL_RENDER_PASS ' 3-gl-render.txt)"
    say '3 sustained Vulkan render, at least 60 s'
    load 90 3-vk-render.txt "$VK_RENDER" --seconds 60
    e=$?; [ -e ABORT ] && fin
    if [ "$e" -ne 0 ] || ! render_pass VK 60 < 3-vk-render.txt; then
        res FAIL '3 Vulkan load: incomplete render, wrong device or failed readback'; fin
    fi
    res PASS "3 Vulkan load: $(grep '^VK_RENDER_PASS ' 3-vk-render.txt)"
    say "4 GBM GLES soak ${LOOP_S} s"
    progress_log=4-gl-render.txt
    load 630 "$progress_log" "$GL_RENDER" --render-node "$RN" --seconds "$LOOP_S"
    e=$?; [ -e ABORT ] && fin
    if [ "$e" -eq 0 ] && render_pass GL "$LOOP_S" < "$progress_log"; then
        res PASS "4 GL soak: $(grep '^GL_RENDER_PASS ' "$progress_log"); last sample: $(tail -1 samples.txt)"
    else res FAIL "4 GL soak: incomplete render or failed readback (exit $e)"; fi
    fin
}

case "${1:-}" in prep) prep ;; run) run ;; selftest) selftest ;; *) sed -n '2,8p' "$0"; exit 2 ;; esac
