#!/bin/bash
# Offline test of scripts/pkg/wallace-sleep. 1: the command against a fake /sys (prefix WALLACE_SLEEP_TESTROOT), where the
# mock of timeout(1), which the command runs right before it suspends, plays the kernel. 2: in a throw-away container
# with systemd as PID 1 (argument "systemd"), that the package lifts masks in /etc and sets its own.
# Touches nothing outside a temporary directory. On a Mac:
#   podman run --rm -v "$PWD/scripts:/s:ro" localhost/wallace-alarm-build:av20261221 bash /s/t6040-test-wallace-sleep.sh
#   C=$(podman run -d --rm --systemd=always -v "$PWD/scripts:/s:ro" localhost/wallace-alarm-build:av20261221 /usr/lib/systemd/systemd)
#   podman exec $C bash /s/t6040-test-wallace-sleep.sh systemd; podman stop $C
set -eu
P=$(cd "$(dirname "$0")" && pwd)/pkg/wallace-sleep
if [ "${1:-}" = systemd ]; then
    st() { echo "$(systemctl show -p LoadState --value sleep.target) $(systemctl show -p LoadState --value suspend.target) $(systemctl show -p LoadState --value hibernate.target)"; }
    want() { [ "$(st)" = "$2" ] && echo "PASS $1: $2" || { echo "FAIL $1: $(st), want $2"; exit 1; }; }
    for t in sleep suspend hibernate hybrid-sleep suspend-then-hibernate; do ln -sfn /dev/null /etc/systemd/system/$t.target; done
    mkdir -p /usr/lib/systemd/sleep.conf.d; printf '[Sleep]\nAllowSuspend=no\n' > /usr/lib/systemd/sleep.conf.d/10-wallace-no-sleep.conf
    cp -rT "$P/root" /; mkdir -p /usr/lib/systemd/system/sleep.target.requires; ln -sf ../wallace-sleep-pre.service /usr/lib/systemd/system/sleep.target.requires/; systemd-analyze verify /usr/lib/systemd/system/wallace-sleep{,-pre}.service /usr/lib/systemd/system/wallace-sleep-test@30.service
    systemctl daemon-reload; want masked "masked masked masked"
    systemctl start systemd-logind; systemctl restart wallace-sleep && echo "PASS restart beside a running logind" || { echo "FAIL restart beside a running logind"; exit 1; }
    # The real functions, minus what needs the hardware.
    sed '/^\[ -n "\$R" \]/,$d; s/^    bind_rtc || return 1$//' /usr/bin/wallace-sleep > /tmp/f; . /tmp/f; set +u
    enable; want on "loaded loaded masked"
    systemd-analyze cat-config systemd/sleep.conf | grep -E '^(AllowSuspend|SuspendState)' | tail -2 | tr '\n' ' '; echo
    systemctl show -p Requires --value sleep.target | grep wallace-sleep-pre
    # A refusing pre keeps the Mac awake; a passing one lets the sleep start and gets its stop afterwards.
    printf '#!/bin/sh\necho "$1" >> /run/calls; [ "$1" != pre ] || [ ! -e /run/refuse ]\n' > /usr/bin/wallace-sleep
    mkdir -p /run/systemd/system/systemd-suspend.service.d
    printf '[Service]\nExecStart=\nExecStart=/bin/sh -c "echo slept >> /run/calls"\n' > /run/systemd/system/systemd-suspend.service.d/t.conf; systemctl daemon-reload
    touch /run/refuse; systemctl start suspend.target 2>/dev/null || true; sleep 1; [ "$(paste -sd ' ' /run/calls)" = pre ] && echo "PASS refusal blocks the sleep" || { echo "FAIL refusal: $(cat /run/calls)"; exit 1; }
    rm /run/refuse /run/calls; systemctl start suspend.target; sleep 1; [ "$(paste -sd ' ' /run/calls)" = "pre slept post" ] && echo "PASS pre, sleep, post" || { echo "FAIL order: $(cat /run/calls)"; exit 1; }
    rm /etc/systemd/system/{sleep,suspend}.target; systemctl daemon-reload   # a wallace-release without these two masks
    disable; want off "masked masked masked"; enable; want on-again "loaded loaded masked"
    exit
fi
C=$P/root/usr/bin/wallace-sleep; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; n=0
export WALLACE_SLEEP_TESTROOT PATH="$T/bin:$PATH"; mkdir -p "$T/bin"
cat > "$T/bin/timeout" <<'M'
#!/bin/bash
R=$WALLACE_SLEEP_TESTROOT; F=" $(cat "$R/fault") "; P=$R/sys/power
f() { [[ $F == *" $1 "* ]]; }
f busy && exit 124
: > "$R/log"
[ "$(cat "$P/pm_test")" = none ] && { f nosleep || { echo $(($(cat "$P/suspend_stats/success") + 1)) > "$P/suspend_stats/success"; echo $(($(cat "$R/slept") + 28)) > "$R/slept"; }; }
f failed && echo 1 > "$P/suspend_stats/fail"
f noalarm || echo " 77: $(($(awk '{print $2}' "$R/proc/interrupts") + 1)) 0 SPMI 2 pmu-rtc" > "$R/proc/interrupts"
f oops && echo "[ 9.9] Internal error: Oops" >> "$R/log"
f usbgone && rm -rf "$R/sys/bus/usb/devices/2-1"
f hdmigone && echo disconnected > "$R/sys/class/drm/card1-HDMI-A-1/status"
echo '[ 9.1] apple-aop 510600000.aop: RTKit: AP power state transition: 0x20 -> 0x201' >> "$R/log"
f aop || echo '[ 9.2] apple-aop 510600000.aop: RTKit: AP power state transition: 0x201 -> 0x20' >> "$R/log"
echo 5
M
cat > "$T/bin/sleep" <<'M'
#!/bin/bash
R=$WALLACE_SLEEP_TESTROOT
grep -q noawake "$R/fault" || echo " 77: 9$RANDOM 0 SPMI 2 pmu-rtc" > "$R/proc/interrupts"
M
printf '#!/bin/bash\ncd "$WALLACE_SLEEP_TESTROOT"; echo "WALLACE-SLEEP $([ -e var/lib/wallace/sleep-testing ] && cat var/lib/wallace/sleep-testing || echo real) begin"; cat log\n' > "$T/bin/dmesg"
printf '#!/bin/bash\ncat "$WALLACE_SLEEP_TESTROOT/slept"\n' > "$T/bin/python3"
# The alarm reads back as an absolute time: +N is the fake clock, 100, plus N.
printf '#!/bin/bash\n/usr/bin/cat "$@" | sed "s/^+\\([0-9]*\\)$/10\\1/"\n' > "$T/bin/cat"
printf '#!/bin/sh\n' > "$T/bin/sync"; chmod 755 "$T/bin/"*
put() { mkdir -p "$(dirname "$R/$1")"; echo "$2" > "$R/$1"; }
fresh() { # [faults]
    n=$((n + 1)); R=$T/r$n; WALLACE_SLEEP_TESTROOT=$R; local i d=sys/firmware/devicetree/base
    mkdir -p "$R/dev" "$R/var/tmp" "$R/proc/sys/vm" "$R/sys/bus/usb/devices/2-1" "$R/sys/class/sound/card0" "$R/usr/lib/systemd/system" "$R/$d/sleep-controller@502888000" "$R/$d/power-management@502800000/power-controller@350" "$R/$d/spmi@509014000/pmic@e/rtc" "$R/sys/devices/pmu-rtc/power"
    put fault "${1:-}"; put log ''; put slept 0; put sys/kernel/notes build-1; put $d/model "J614s test"; put proc/cmdline "a=1 wallace.root=x"
    for i in sleep-controller@502888000 power-management@502800000/power-controller@350; do put "$d/$i/status" disabled; done
    for i in 502800000/power-controller@{348,498} 508300000/power-controller@{118,120,140,148}; do put "$d/power-management@$i/apple,sleep-wakeup-path" ''; done
    put sys/power/mem_sleep '[s2idle]'; put sys/power/pm_test none; put sys/power/wakeup_count 5
    for i in success fail; do put sys/power/suspend_stats/$i 0; done; put sys/power/suspend_stats/last_failed_dev nvme
    put sys/module/apple_wdt/parameters/s2idle_timeout 0; put sys/module/appledrm/parameters/sleep_power_off N; put sys/module/suspend/parameters/pm_test_delay 5
    put sys/class/rtc/rtc1/name "apple-pmu-rtc 509014000.spmi:pmic@e:rtc"; put sys/class/rtc/rtc1/since_epoch 100; put sys/devices/pmu-rtc/power/wakeup enabled; ln -s "$R/sys/devices/pmu-rtc" "$R/sys/class/rtc/rtc1/device"
    put proc/interrupts ' 77: 1 0 SPMI 2 pmu-rtc'; put sys/kernel/debug/dynamic_debug/control ''
    put sys/class/drm/card1-HDMI-A-1/status connected; put sys/class/drm/card1-eDP-1/status connected; put sys/bus/usb/devices/2-1/idProduct 1234; mkdir -p "$R/run/wallace-sleep" "$R/var/lib/wallace"
    for i in sleep suspend; do put usr/lib/systemd/system/$i.target '[Unit]'; done
}
t() { # <name> <rc> <pattern> <args...>
    local name=$1 rc=$2 pat=$3 got=0; shift 3
    out=$("$C" "$@" 2>&1) || got=$?
    if [ $got = "$rc" ] && grep -qE -- "$pat" <<< "$out"; then echo "PASS $name"; else echo "FAIL $name: rc $got (want $rc), output:"; echo "$out"; exit 1; fi
}
blocks() { [ "$(readlink "$R/run/systemd/system.control/suspend.target")" = /dev/null ] && grep -q '^HandleLidSwitch=ignore' "$R/run/systemd/logind.conf.d/50-wallace-sleep.conf" && echo "PASS   the lid only locks" || { echo "FAIL   not blocked"; exit 1; }; }
clean() { [ "$(cat "$R/sys/power/pm_test") $(cat "$R/sys/module/apple_wdt/parameters/s2idle_timeout") $(cat "$R/sys/class/rtc/rtc1/wakealarm")" = "none 0 0" ] && echo "PASS   left clean" || { echo "FAIL   not left clean"; exit 1; }; }
fresh;            t boot-turns-it-on 0 'wallace-sleep: on' boot; [ -s "$R/run/systemd/system.control/suspend.target" ] && grep -q HandleLidSwitch=suspend "$R/run/systemd/logind.conf.d/50-wallace-sleep.conf"
                  t status-on 0 'on: lid' status
                  t off 0 'off until' off; blocks
                  t key-refuses 1 '' key
                  t off-survives-the-boot 0 'off: turned off' boot; blocks
                  t on-again 0 'on' on; [ ! -L "$R/run/systemd/system.control/suspend.target" ]
                  t test-passes 0 'PASSED' run-test 30; clean
for i in "failed suspend_stats/fail" "noalarm the.alarm.did.not.fire" "nosleep success.moved.by.0" "oops kernel.log" "usbgone USB.devices.changed" "hdmigone displays.were" "aop AOP.power.states" "noawake it.did.not.fire" "busy wake.source.stays"; do
    fresh "${i%% *}"; t "fails-on-${i%% *}" 1 "FAIL  .*${i#* }" run-test 30; clean
done;             t no-second-try 1 'failed in this boot' run-test 30
fresh; put sys/power/mem_sleep 's2idle [deep]';  t deep-sleep-blocked 0 'more than suspend-to-idle' status
fresh; put $'sys/firmware/devicetree/base/power-management@502800000/power-controller@350/status' okay; t dispext0-cpu-blocked 1 'DISPEXT0_CPU' run-test 30
fresh; rm "$R/sys/firmware/devicetree/base/power-management@508300000/power-controller@148/apple,sleep-wakeup-path"; t one-display-domain-missing 1 'cannot sleep yet: its device tree' run-test 30
# The state of the first public image: linux-wallace 7.3.0.beta3.1-5 with the public device tree.
fresh; rm "$R"/sys/firmware/devicetree/base/power-management@*/power-controller@*/apple,sleep-wakeup-path "$R/sys/module/appledrm/parameters/sleep_power_off"; put sys/firmware/devicetree/base/spmi@509014000/pmic@e/rtc/status disabled
                  t public-image-refuses 1 'no test: this version of Wallace cannot sleep yet' test; t public-image-says-so 0 'off: this version of Wallace cannot sleep yet' status
                  t public-image-boot 0 'off: this version' boot; blocks; t public-image-on 1 'cannot sleep yet' on; blocks
fresh; rm "$R/sys/module/appledrm/parameters/sleep_power_off"; t tree-without-its-kernel 1 "lacks Wallace's sleep support" run-test 30
fresh; put proc/cmdline 'x systemd.mask=suspend.target'; t cmdline-mask-honoured 1 'boot arguments' run-test 30
# --- a real sleep, and a hang in a test
S() { echo "$1" > "$R/sys/power/suspend_stats/$2"; }
fresh;            "$C" boot >/dev/null; "$C" pre; S 1 success; t slept 0 'slept and came back' post
                  "$C" pre; echo '[ 9.3] apple-dcp 402e00000.dcp: refusing system sleep: a commit on eDP-1 does not finish: -110' > "$R/log"; t refusal-is-named 0 'Did not sleep: apple-dcp .*does not finish' post
                  "$C" pre; S 2 success; echo 'x: SError' > "$R/log"; t fault-is-named 0 'had a fault: x: SError' post; t fault-leaves-it-on 0 'on: lid' status
                  put sys/class/typec/port0/contaminant unknown; t liquid-unknown 0 'port is held down; the Mac sleeps' status
fresh;            put var/lib/wallace/sleep-testing '3 of 3'; t hang-is-reported 0 'did not come back, .*3 of 3' boot; t hang-leaves-it-on 0 'on: lid' status
fresh; mkdir -p "$R/run/wallace-sleep"; touch "$R/run/wallace-sleep/testing"
put sys/devices/pci0/power/wakeup enabled; put sys/devices/macsmc/power/wakeup enabled; "$C" pre
[ "$(cat "$R/sys/devices/pci0/power/wakeup") $(cat "$R/sys/devices/macsmc/power/wakeup") $(cat "$R/sys/devices/pmu-rtc/power/wakeup")" = "disabled enabled enabled" ] && echo "PASS wake-sources" || { echo "FAIL wake-sources"; exit 1; }
