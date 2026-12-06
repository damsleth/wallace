#!/usr/bin/env bash
# One-command tethered (DebugUSB proxy) window for the queued hang-capable work (opus, 2026-11-02).
# Preconditions: CJ has re-enrolled the rollback m1n1 (1394c345) so the M4 boots to "Running proxy", CJ is present,
# and the M4 is on the M1's DebugUSB cable. Run on the M1 from ~/code/wallace:
#   STAGES="gpugate pd rwfi2 rwfie2 rwfi14 smp" bash scripts/t6040-tethered-window.sh
# --check-stages checks the stage gate without acquiring a lease or touching the rig.
# smp, freeze, repark and every aur_smp stage are blocked pending a reviewed thermal/storage-safe replacement.
# Other stages stop at the first unexpected result unless CONTINUE=1.
#   gpugate GPU gate 2 (m1n1 fill, no Linux GPU driver): chainload wallace-gpugate-2g 88bff0ca = m1n1 9febe9be
#           + the 2g kernel/initramfs/bootargs + the gate DTB
#           f5db10f6 (2g DT + gpu alias, gpu node without power-domains/mboxes/clpc, 6 reserved-memory and 16/8/8 OPP
#           placeholders). It checks the m1n1 log against the safety-review checklist (abort on Exception/SError/pmgr
#           timeout/restore failure/topology error; it requires "FDT: GPU: T6040 cores" and a handoff), then over ssh:
#           handoff-version 2, core-mask 0xfffff, max-power, the six reserved-memory regions okay, no driver bound,
#           no new SError/DART/RTKit lines, 5 min idle power.
#   pd      USB2 PD bind with the fixed tipd driver (T6040_TYPEC_PD_FWNODE) on bundle-2g 0bc4de56: write_window 0xa0,
#           wake_ms 100, bind=1, bind 0-0c, read the diag lines; then CJ plugs a bus-powered stick into the RIGHT
#           port within 60 s, and the dmesg/typec/power_supply state is captured. Attended (SPMI writes to hpm2).
#   rwfi2   fpfix earlycon harness Image 4840d448, idle=rwfi,  maxcpus=2  (storage-free cow-report)
#   rwfie2  same, idle=rwfie (SError masked across WFI, DISR logged)
#   rwfi14  same, idle=rwfi, maxcpus=14
#   smp     chainload wallace-bundle-1b-smp 0181a8a1 (NVMe root, maxcpus=14 idle=rwfi), then over ssh: rwfi_lost,
#           5 min idle power (log_power), 2 min 14-way CPU + NVMe load, clean reboot. Compare with wfe 5.68 W.
# Aurora 7.3 SMP ladder (not in the default order; attended; GPU stages use the PMP/PMC write exception):
#   STAGES="aura aurb aurc" bash scripts/t6040-tethered-window.sh     (CONTINUE=1 to run c even if b fails)
#   aura      gpu-smp-nop 78c7f326: maxcpus=14 idle=nop + GPU driver. Do all 14 CPUs come up under Aurora? (~15 W idle expected)
#   aurb      gpu-smp-wfi 3b228fa9: Aurora's M4 register-saving WFI + GPU. Idle power with the GPU firmware up is
#             unmeasured: record it (c's figure + the GPU's cost), not a pass/fail threshold.
#   aurc      smp-wfi cbf8fb09: b with GPU/PMP/PMC off, the attribution twin for b. Expect ~4.5-4.8 W (rwfi level).
#   aurnosme  smp-wfi-nosme 50f1c8d5: c + arm64.nosme. Run ONLY if b or c hang/oops with secondaries up (SME is on in 7.3).
#   aurfd     gpu-smp-wfi-fd110 82dbd6a5: b with GPU fast-die caps (power state 110/80 C).
#             Pass = b-equivalent; compare idle Sys with b by hand (run aurb first in the same window for a baseline).
#             Needs CJ's go and a proxy m1n1 enrolled (evidence/2026-11-06-t6040-aurora-gpu-fd110-object.md).
#   aurp3     p3-smp-wfi 33305974: aurc (GPU/PMP/PMC off) + profile 3, the AOP headphone jack, speakers off (5044).
#             Read-only capture: m1n1 log AOP reservations, DT aop status, AOP/macaudio/cs42l84/admac dmesg, ALSA cards.
#             STOP on an AOP crash, a bound amp codec or a speaker card. Needs CJ present, a proxy m1n1, and an approved rig ticket
#             (evidence/2026-11-06-t6040-5044-aurora-p3-audio-object.md).
#   aurdcp    gpu-smp-wfi-dcp d513567c: b + the internal display adopted from iBoot on 26.5.2 (5043): m1n1 b5264256
#             (Aurora's T6041 handoff, J614s + 26.5.2), kernel bf5a90e0 (the two 26.6.2 pins relaxed for the J614s
#             internal DCP), DT b + dcp/disp0/disp0-piodma aliases. Read-only capture: m1n1 handoff log, display node
#             status, display dmesg, DRM connectors. A refused handoff (boot framebuffer kept) is a clean no-go, not a STOP.
#             STOP on a DCP crash or an invalid IOMFB callback. Needs CJ present (watch the panel), a proxy m1n1, an approved
#             rig ticket (evidence/2026-11-06-t6040-5043-aurora-dcp-object.md).
#   aurdcpmd  gpu-smp-wfi-dcpmd 1427c3f7: aurdcp's object with only the kernel changed (f1c4e96a57b2): D452/D453 MemDescRelay
#             prepare/complete answered as the firmware sends them (8/4), so they no longer trip "invalid desktop IOMFB
#             callback". Logs "MemDescRelay prepare/complete" once each if the path runs. Runs in
#             aurdcp's slot in the 2026-11-07 window; aurdcp stays as the fallback.
#   ---- proxy window 2026-11-07 (one proxy enrollment, every ready chainload ticket; plan in
#   evidence/2026-11-06-t6040-proxy-window-batch-plan.md). Attended block first (CJ seated), then the unattended block:
#     SOAK_MIN=3 POWER_SEC=120 STAGES="aurp3 aurdcpmd pd71 freeze repark arch" ARCH_OBJ=... ARCH_SHA=... bash ...
#     STAGES="aurb aurfd rxcount post71" bash ...
#   pd71      305 on 2g-rwfi 7a325c66 (the 'pd' steps on the enrolled daily's object). Attended: CJ plugs the stick.
#   freeze    5045: one s2idle cycle on 2g-rwfi; CJ wakes it with a short power-button press. Checks NVMe I/O, WiFi, input.
#   repark    2005 on object C 1c7721de: cpu1 off/on x10 under load, all 13 off/on, then kexec into the same kernel with a
#             dmesg -w tail for "kexec: SMC/MTP RTKit quiesced (0)"; kernel 2 must have 14 CPUs, keyboard, WiFi. Attended.
#   arch      5048: first bare-metal boot of the Arch (systemd) root, object ARCH_OBJ/ARCH_SHA (wallace-bundle-2g-rwfi-arch
#             0a7387d9), then a systemd reboot with the console captured and a second boot that must find the exFAT clean.
#   rxcount   2004: RX_N (25) boots of the rx-rearm twin d49c2b91 + RX_CTRL (8) interleaved 2g-rwfi control boots; counts
#             boots without "input: Apple DockChannel Keyboard". Unattended, ~3 min a boot.
#   Each: 14 online, no errors, WFI-save marker (b/c), GPU init (a/b), 5 min idle power, 2 min 14-way CPU + /mnt/linux
#   write/reread load, SOAK_MIN (10) min idle soak with an ssh poll each minute, clean reboot. Markers logged: wfi-save,
#   ISAR2 forced (WFxT off), SME2, "WFx with timeout" (expect 0).
#   post71    run LAST, after the GPU stages: chainload the 7.1 daily wallace-bundle-2g-rwfi 7a325c66 (no PMC/PMP/GPU
#             drivers) and check whether Aurora's PMC enables / CLPC floors / PTD claims outlived the reboot.
#             Logs per-policy cpufreq after 60 s idle, 5 min idle power vs the 4.53 W
#             2g-rwfi baseline, errors; WARN (not STOP) above 5.0 W. KEEP_UP=1 (default) leaves it up so
#             the daily object can be copied and verified on /mnt/linux. The reboot in between is fresh_proxy's DebugUSB reboot.
#   Aurora stages also capture the PMC/CLPC debugfs status ("saved" = the previous boot's state after the reset) and the
#   PMP dmesg lines (expect "PMP running (status 0x1, requests 0x3c00"). Write down what booted before aura: its saved
#   values are the baseline only after a power cycle or a non-Aurora boot. post71 cannot see PMC state (no driver); a
#   proxy MMIO read of the PMC rails would be new rig MMIO and needs review and CJ's go, so it is not here.
#   Never sysfs-unbind the PMP on T6040 (it frees RTKit buffers while the firmware runs; REX audit).
# Everything lands in evidence/logs/tethered-<date>/; commit it afterwards.
set -uo pipefail
cd "$(dirname "$0")/.."
DEFAULT_STAGES="gpugate pd rwfi2 rwfie2 rwfi14 smp"
# Historical load/soak and storage checks lack the current floor safeguards.
for st in ${STAGES:-$DEFAULT_STAGES}; do
    case $st in
        smp|freeze|repark|aura|aurb|aurc|aurnosme|aurfd|aurp3|w73w1|aurdcp|aurdcpmd)
            echo "STOP: $st needs an independently reviewed replacement with thermal and storage guards" >&2
            exit 2 ;;
    esac
done
[ "${1:-}" != --check-stages ] || exit 0
AGENT=${RIG_AGENT:?set RIG_AGENT to your own lease handle}
OUT=$HOME/code/linux-build-out
LOG=evidence/logs/tethered-$(date +%Y%m%d-%H%M)
PY=$HOME/code/m1n1/venv/bin/python
# The M4 accepts only the dedicated agent key (root@wallace, pinned host key; added 2026-11-02).
SSH="ssh -o IdentitiesOnly=yes -i $HOME/.ssh/wallace_m4_ed25519 -o BatchMode=yes -o ConnectTimeout=8 root@192.0.2.12"
SCP="scp -o IdentitiesOnly=yes -i $HOME/.ssh/wallace_m4_ed25519 -o BatchMode=yes -o ConnectTimeout=8"
HIMG=bundle-1-rwfiesb-earlycon-fpfix/Image
HIMG_SHA=4840d44837dafb22f731f34214cd12db5d1ec7b3123497e6b84a0b411212406f
HDTB=t6040-bundle1-board-c98e66fe.dtb
HDTB_SHA=c98e66fed0f5a24d8291f0fca5e25412a7de25623861860f486d50bfe18e17a0
EARLY='earlycon=dockchannel,0x50882c000 keep_bootcon initcall_blacklist=apple_dctty_init'
SMP_OBJ=$OUT/bundle-1b/wallace-bundle-1b-smp/wallace-bundle-1b-smp.build1.bin
SMP_SHA=0181a8a12acefc742a23e8a54661fcf300ac676ad7e63b859b66e9d0012b4d2f
GATE_OBJ=$OUT/gpugate-2g/wallace-gpugate-2g/wallace-gpugate-2g.build1.bin
GATE_SHA=88bff0ca1f9550de7f59f27c790c0e9de5176e9f4f1dcb1e48f8349d01780aac
B2G_OBJ=$OUT/bundle-2g/wallace-bundle-2g/wallace-bundle-2g.build1.bin
B2G_SHA=0bc4de56656d4e7b2ab21e52b7421559a35ca6b22a3580c3d1d8f61be8457838
mkdir -p "$LOG"
say() { echo "== $(date +%H:%M:%S) $*" | tee -a "$LOG/window.log"; }
fail() { say "STOP: $*"; [ "${CONTINUE:-0}" = 1 ] || exit 1; }

scripts/rig-lease.sh acquire "$AGENT" "tethered window: ${STAGES:-$DEFAULT_STAGES}" || exit $?
fresh_proxy() {
    scripts/rig-lease.sh renew "$AGENT" >/dev/null || exit $?
    pkill -f "^cat /tmp/m1n1$" 2>/dev/null
    # KEEP_PROXY_ONCE=1: the first stage reuses the live proxy instead of a DebugUSB reboot, so proxy-side setup done
    # just before the window (2003: scripts/t6040-proxy-dapf-aop.py --write) survives into that stage's chainload.
    if [ "${KEEP_PROXY_ONCE:-0}" = 1 ]; then
        KEEP_PROXY_ONCE=0
        "$PY" scripts/t6040-proxy-alive.py --device /tmp/m1n1 --timeout 8 && { say "$1: reusing the live proxy (KEEP_PROXY_ONCE)"; return 0; }
        fail "no live proxy before $1 (KEEP_PROXY_ONCE: not rebooting, proxy-side setup would be lost)"; return 1
    fi
    RIG_AGENT=$AGENT bash scripts/t6040-debugusb-console.sh reboot >"$LOG/recover-$1.log" 2>&1
    for _ in 1 2 3; do
        pkill -f "^cat /tmp/m1n1$" 2>/dev/null
        "$PY" scripts/t6040-proxy-alive.py --device /tmp/m1n1 --timeout 8 && return 0
        sleep 10; RIG_AGENT=$AGENT bash scripts/t6040-debugusb-console.sh >>"$LOG/recover-$1.log" 2>&1
    done
    fail "no proxy before $1"; return 1
}
harness() {  # $1 stage $2 idle $3 maxcpus
    fresh_proxy "$1" || return
    local res
    res=$(RIG_AGENT=$AGENT IDLE=$2 XARGS_EXTRA="$EARLY" IMAGE=$HIMG IMAGE_SHA256=$HIMG_SHA DTB=$HDTB DTB_SHA256=$HDTB_SHA \
        bash scripts/t6040-run-cow-report.sh b "$3" "$OUT/tw-$1-$(date +%H%M%S)" 2>&1 | tail -1)
    say "$1: $res"
    cp -r "$OUT"/tw-"$1"-* "$LOG/" 2>/dev/null
    case "$res" in *"valid=yes"*"CPUs'"*"report_end=1 faults_total=0"*) say "$1 PASS" ;; *) fail "$1 did not pass" ;; esac
}
# Remote helper: CPU Die Max in millidegrees from macsmc_hwmon (0 if absent). WALLACE-ACTUAL saw 92 C at idle=nop with the
# fans at 0 rpm (2026-11-03 22:58), so every Aurora stage watches it: STOP above DIE_STOP (100 C).
DIE='die() { for h in /sys/class/hwmon/hwmon*; do [ "$(cat $h/name)" = macsmc_hwmon ] || continue; for l in $h/temp*_label; do [ "$(cat $l)" = "CPU Die Max" ] && { cat ${l%_label}_input; return; }; done; done; echo 0; }'
DIE_STOP=${DIE_STOP:-100000}
idle_power() {  # $1 = output file, $2 = seconds (300): macsmc_power log_power, medians to window.log
    $SSH "echo 1 > /sys/module/macsmc_power/parameters/log_power; sleep ${2:-300}; echo 0 > /sys/module/macsmc_power/parameters/log_power; uptime; ps -o pid,comm,args 2>/dev/null | grep -v -E '\\[|ps -o' | tail -n +2 | head -40; dmesg | grep macsmc-power" \
        >"$1" 2>&1
    python3 - "$1" <<'EOF' | tee -a "$LOG/window.log"
import re, statistics as st, sys
v = {k: [] for k in ("Sys", "CPU")}
for l in open(sys.argv[1]):
    for k in v:
        m = re.search(r"\b" + k + r"\s+([\d.]+)W", l)
        if m: v[k].append(float(m.group(1)))
print(sys.argv[1].rsplit("/", 1)[-1] + ": " + " ".join(f"{k} median {st.median(a):.2f} W (n={len(a)})" for k, a in v.items() if a))
EOF
}
boot_obj() {  # $1 stage $2 object $3 sha: chainload, then wait for ssh
    RIG_AGENT=$AGENT CONLOG="$LOG/$1-console.log" CHAINLOAD_LOG="$LOG/$1-chainload.log" \
        scripts/t6040-boot-raw-object.sh "$2" "$3" >"$LOG/$1-boot.log" 2>&1
    for _ in $(seq 1 30); do $SSH true 2>/dev/null && return 0; sleep 10; done
    return 1
}
# Aurora 7.3 SMP ladder (REX objects, wallace d5d84e3 / 12f00e1; verified against their SHA256SUMS 2026-11-03).
AUR=$OUT/aurora73/stage
AUR_A_SHA=78c7f326ab96f944b3c627969d9d93ea7e5961f1dcb226a80bd181a013f547b1  # gpu-smp-nop
AUR_B_SHA=3b228fa91ae761fa8ce7cf089b94690a739ba28fbf59ec6a0fe21663f6502699  # gpu-smp-wfi
AUR_C_SHA=cbf8fb094b1538d1f8d5ebae367fe7890263e2e44430d411f8cf445197103859  # smp-wfi (GPU, PMP, PMC off)
AUR_N_SHA=50f1c8d5d15683dea756db2e59eb701e99d6d5140db8933a39ce81fd24224aae  # smp-wfi-nosme (c + arm64.nosme)
AUR_FD_SHA=82dbd6a56fba60d80e2e6625af572c1b96d713074386c4bfcfdab4d161b71994  # gpu-smp-wfi-fd110 (b + GPU fast-die caps 110/80 C)
AUR_P3_SHA=33305974d4100fb999f339a90f020b467b2f86b4096240b5d042935958c44c54  # p3-smp-wfi (aurc + AOP headphone jack, speakers off)
AUR_P3_POST='echo "## m1n1 log"; strings /dev/mtd0ro 2>/dev/null | grep -i -E "aop|asc-mem" | tail -20; echo "## dt aop status"; for d in /sys/firmware/devicetree/base/aop@* /sys/firmware/devicetree/base/sound*; do [ -e $d/status ] && echo "$d $(tr -d "\\0" <$d/status)"; done; echo "## dmesg"; dmesg | grep -i -E "aop|macaudio|cs42l84|admac|asc-mem|tas27|sn012776" | tail -60; echo "## cards"; cat /proc/asound/cards 2>&1; aplay -l 2>&1 | head -20'
AUR_DCP_SHA=d513567c21de62276bb450376f2bbdd628508de5bd6785a4727ced888862b95b  # gpu-smp-wfi-dcp (b + internal DCP on 26.5.2)
# gpu-smp-wfi-dcpmd: dcp + D452/D453 MemDescRelay 8/4 answered as link status (0 / 14), kernel cbe5283dd057, Image.gz cf02ae40;
# only the Image differs from d513567c. Supersedes 1427c3f7 (raw IOReturn, read as success by the firmware).
AUR_DCPMD_SHA=9898d699286b601af7351c917e91e5bf3a04450a42748682e962ee3259980b5b
AUR_DCP_POST='echo "## m1n1 log"; strings /dev/mtd0ro 2>/dev/null | grep -E "DCP: T6041|display handoff|dart-dcp|disp0" | tail -40; echo "## dt display status"; for d in /sys/firmware/devicetree/base/dcp@402e00000 /sys/firmware/devicetree/base/display-subsystem; do [ -e $d/status ] && echo "$d $(tr -d "\\0" <$d/status)"; [ -e $d/apple,t6041-handoff ] && echo "$d handoff marker present"; done; echo "## dmesg"; dmesg | grep -i -E "MemDescRelay (prepare|complete)|t6041-display|dcp|iomfb|apple_drv|apple-drm|simple-framebuffer|simpledrm|fbcon|\\[drm\\]" | tail -80; echo "## drm"; for c in /sys/class/drm/card*-*; do [ -e $c/status ] && echo "$c $(cat $c/status) $(cat $c/enabled 2>/dev/null)"; done'
# STOP: an AOP crash, a bound TAS27xx/SN012776 amp ("tas2764 1-0038: ..."), or a speaker CARD in /proc/asound/cards. The
# t6040-aop-spkr ASoC component is expected and inert (no card binds it while `sound` is disabled; REX review 2026-11-06), and
# "disabling the AOP node" in the m1n1 log is a clean fail-closed outcome, not a STOP.
# aurdcp adds: a DCP crash or Aurora's strict-callback refusal ("invalid desktop IOMFB callback").
AUR_POST_STOP='aop.*(crash|panic|fatal)|RTKit: .*crash|(tas27[0-9]+|sn012776)[^ ]* [0-9]+-00[0-9a-f]+|^ *[0-9]+ \[[^]]*speaker|invalid desktop IOMFB callback|dcp[^ ]*: .*(crashed|panic)'
# Wallace 7.3.0-w1 (e9accf0e) daily object, ticket 2015 (REX exact review 2026-11-08): aur_smp with GPU=1, WFI, and this post.
W73_W1_SHA=790aa23f8613c4f3fdf059f9d94cabffe9a0a51682fcf1807d5602372da7bc71
# Post, in order: (1) the no-suspend pre-step (wallace-d0 7556ba0 + REX's sleep.conf belt), verified, before anything else;
# (2) read-only captures: m1n1 DAPF lines, AFE/gp1c, GPU + fast-die view, AOP/jack + wallace-d0's 5054 mixer list, inputs,
# radios, charge threshold. No playback/capture/sset, no freeze.
W73_POST='mkdir -p /etc/systemd/logind.conf.d /etc/systemd/sleep.conf.d
printf "[Login]\nHandleSuspendKey=ignore\nHandleSuspendKeyLongPress=ignore\nHandleHibernateKey=ignore\nHandleHibernateKeyLongPress=ignore\nHandleLidSwitch=ignore\nHandleLidSwitchExternalPower=ignore\nHandleLidSwitchDocked=ignore\nIdleAction=ignore\n" >/etc/systemd/logind.conf.d/10-wallace-no-suspend.conf
printf "[Sleep]\nAllowSuspend=no\nAllowHibernation=no\nAllowSuspendThenHibernate=no\nAllowHybridSleep=no\n" >/etc/systemd/sleep.conf.d/10-wallace-no-suspend.conf
systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target suspend-then-hibernate.target >/dev/null 2>&1
systemctl restart systemd-logind; sleep 2
echo "## no-suspend lid=$(busctl get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager HandleLidSwitch 2>&1) sleepkey=$(busctl get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager HandleSuspendKey 2>&1) suspend.target=$(systemctl is-enabled suspend.target 2>&1)"
echo "## m1n1 log"; strings /dev/mtd0ro 2>/dev/null | grep -E "dapf:|m1n1 v|asc-mem|AOP" | tail -20
echo "## afe"; dmesg | grep -i -E "AFE power sequence|afe-smc|gp1c" | tail -10
echo "## gpu"; dmesg | grep -E "GPU firmware build|Initialized aurora|asahi|agx|pmp|pmc" | grep -v -i "pmc_" | tail -30
grep -q " /sys/kernel/debug " /proc/mounts || mount -t debugfs none /sys/kernel/debug
for f in $(find /sys/kernel/debug -ipath "*fast*die*" -type f 2>/dev/null | head -5); do echo "## $f"; cat "$f"; done
echo "## dmesg aop/audio"; dmesg | grep -i -E "aop|macaudio|cs42l84|admac|tas27|sn012776" | tail -40
echo "## cards"; cat /proc/asound/cards; aplay -l 2>&1; arecord -l 2>&1; ls -l /sys/class/sound/; cat /proc/asound/card1/id 2>&1
echo "## amixer c0"; amixer -c0 contents 2>&1; echo "## amixer c1"; amixer -c1 contents 2>&1
echo "## inputs"; grep -E "^N:" /proc/bus/input/devices
echo "## radios"; ip -4 -br addr show wlan0; ls /sys/class/bluetooth 2>&1
echo "## charge"; cat /sys/class/power_supply/macsmc-battery/charge_control_end_threshold 2>&1
echo "## kbd wake"; cat /sys/bus/platform/drivers/dockchannel-hid/*/power/wakeup 2>&1'
W73_POST_STOP='AFE power sequence failed|lid=s "(suspend|hibernate|lock)"|pmp.*(crash|panic)|pmc.*(crash|panic)'
D71_OBJ=$OUT/bundle-2g-rwfi/stage/wallace-bundle-2g-rwfi/wallace-bundle-2g-rwfi.build1.bin
D71_SHA=7a325c663cd54e5213bcfb0698d12a74f4ef9292ed2dbd1dd3bd393287e65054
# 2g-rwfi one-change twins.
TW=$OUT/bundle-2g-rwfi-twins/stage
RX_OBJ=$TW/wallace-bundle-2g-rwfi-rxrearm/wallace-bundle-2g-rwfi-rxrearm.build1.bin
RX_SHA=d49c2b91a9540657636e39ca98d14c35b41f9f4e3d90d7eafbdfae013e4473ea
RPK_OBJ=$TW/wallace-bundle-2g-rwfi-repark-kh/wallace-bundle-2g-rwfi-repark-kh.build1.bin
RPK_SHA=1c7721ded151165d14dc5c1a5f9a69beb8ae7b25f0b559a18acda8ca8d1f74b5
ERRS='Internal error|Oops|BUG:|SError|DART.*fault|soft lockup|rcu_.*stall|crashed|Unable to handle'
aur_smp() {  # $1 stage $2 object name $3 expected sha256 $4 gpu (1/0) $5 idle (nop/wfi)
    local st=$1 obj=$AUR/$2/$2.build1.bin
    fresh_proxy "$st" || return
    if ! boot_obj "$st" "$obj" "$3"; then
        grep -a -h -E "$ERRS|smp: |CPU[0-9]+: |Exception|panic" "$LOG/$st-chainload.log" "$LOG/$st-console.log" 2>/dev/null |
            grep -a -v "dapf: Skipping" | tail -60 >"$LOG/$st-hang.txt"
        fail "$st: no ssh (hang or oops with secondaries up? last console lines in $st-hang.txt)"; return
    fi
    [ "$4" = 1 ] && sleep 20  # GPU firmware init
    $SSH 'dmesg' >"$LOG/$st-dmesg-full.txt" 2>&1 || true
    $SSH "nproc; echo online=\$(cat /sys/devices/system/cpu/online); cat /proc/cmdline; echo errors=\$(dmesg | grep -c -E '$ERRS'; true)" \
        >"$LOG/$st-state.txt" 2>&1 || true
    local D="$LOG/$st-dmesg-full.txt"
    say "$st state: $(tr '\n' ' ' <"$LOG/$st-state.txt" | head -c 400)"
    say "$st markers: wfi-save=$(grep -a -c 'Apple: preserving registers across WFI' "$D") isar2-forced=$(grep -a -c 'ISAR2_EL1\[3:0\]: forced to 0' "$D") sme2=$(grep -a -c 'detected: SME2' "$D") wfxt=$(grep -a -c 'WFx with timeout' "$D") $(grep -a -o 'smp: Brought up [^[:cntrl:]]*' "$D" | head -1)"
    # PMC/CLPC reboot survival (REX, pmc.c ~915-1023, clpc.c:622): "saved" = what the previous boot left after the reset.
    # Read-only debugfs, captured before the load. aura's saved values are the baseline only if aura follows a power cycle
    # or a non-Aurora boot (note what booted before). Saved rail enables with bits 0/1/3 or a nonzero agent-1 floor in
    # aurb/aurc that aura lacked = PMC state survives the fresh_proxy reset.
    $SSH 'grep -q " /sys/kernel/debug " /proc/mounts || mount -t debugfs none /sys/kernel/debug; for f in /sys/kernel/debug/apple-pmc/*/status $(find /sys/kernel/debug -path "*clpc*" -name status 2>/dev/null); do [ -e "$f" ] && { echo "## $f"; cat "$f"; }; done; true' \
        >"$LOG/$st-pmc.txt" 2>&1 || true
    say "$st pmc/clpc: $(grep -a -E 'saved|honoured' "$LOG/$st-pmc.txt" | tr '\n' ';' | head -c 600)"
    grep -a -E "PMP running \(status|PMP firmware and endpoint ready|did not stick|is not enabled on rail|PMP did not acknowledge|PMP not started" "$D" \
        >"$LOG/$st-pmp.txt"
    say "$st pmp: $(tr '\n' ';' <"$LOG/$st-pmp.txt" | head -c 400)"
    grep -a -q -E "did not stick|is not enabled on rail|PMP did not acknowledge|PMP not started" "$LOG/$st-pmp.txt" &&
        say "$st WARN: PMP/PMC error lines (see $st-pmp.txt)"
    grep -q "online=0-13" "$LOG/$st-state.txt" || { fail "$st: not 14 CPUs online"; return; }
    grep -q "errors=0" "$LOG/$st-state.txt" || { fail "$st: kernel errors in dmesg (see $st-dmesg-full.txt)"; return; }
    if [ "$5" = wfi ]; then
        grep -q -w "idle=nop" "$LOG/$st-state.txt" && { fail "$st: cmdline has idle=nop, wrong object"; return; }
        grep -a -q 'Apple: preserving registers across WFI' "$D" || { fail "$st: no Aurora WFI-save marker"; return; }
    fi
    if [ "$4" = 1 ]; then
        if grep -a -q -E "Interface is mismatched|did not accept its initialization|unsupported GPU firmware build|crashed, device lost|GPU fault|GPU timeout" "$D"; then
            fail "$st: GPU firmware refused or faulted"; return
        fi
        grep -a -q -E "\[drm\] Initialized aurora .* for 28a600000.gpu" "$D" || { fail "$st: GPU driver did not initialize"; return; }
        say "$st gpu: $(grep -a -o -E '\[drm\] Initialized aurora [^[:cntrl:]]*' "$D" | head -1)"
    fi
    # Optional read-only per-stage capture ($6), run before the power/load/soak so a later STOP cannot lose it (aurp3: AOP audio).
    if [ -n "${6:-}" ]; then
        $SSH "$6" >"$LOG/$st-post.txt" 2>&1 || true
        say "$st post: $(tr '\n' ' ' <"$LOG/$st-post.txt" | head -c 700)"
        grep -a -q -i -E "$AUR_POST_STOP" "$LOG/$st-post.txt" && { fail "$st: post-capture STOP pattern (see $st-post.txt)"; return; }
    fi
    say "$st die: $($SSH "$DIE; echo \$(die)" 2>/dev/null) mC at start"
    if [ "$5" = nop ]; then
        # idle=nop spins all 14 cores (~22-26 W, 92 C with the fans at 0 rpm on aura): 2 min power sample, no load, no soak.
        idle_power "$LOG/$st-power.dmesg" 120
        say "$st die: $($SSH "$DIE; echo \$(die)" 2>/dev/null) mC after 2 min; nop stage ends here (no load/soak)"
        say "$st PASS (nop: 14 CPUs, errors=0, power sampled)"
        $SSH 'dmesg' >"$LOG/$st-dmesg-end.txt" 2>&1 || true
        $SSH 'sync; nohup sh -c "sleep 1; reboot" >/dev/null 2>&1 </dev/null &'
        return
    fi
    [ "${POWER_SEC:-300}" -gt 0 ] && idle_power "$LOG/$st-power.dmesg" "${POWER_SEC:-300}"
    local t; t=$($SSH "$DIE; echo \$(die)" 2>/dev/null); say "$st die: ${t:-?} mC before load"
    [ "${t:-0}" -gt "$DIE_STOP" ] 2>/dev/null && { fail "$st: CPU Die Max ${t} mC before the load"; return; }
    $SSH "$DIE; T=/mnt/linux; end=\$(( \$(cut -d. -f1 /proc/uptime) + 120 )); C=/sys/devices/system/cpu/cpufreq; H=/tmp/tw-hot; rm -f \$H; (while [ \$(cut -d. -f1 /proc/uptime) -lt \$end ]; do d=\$(die); [ \$d -gt $DIE_STOP ] && touch \$H; echo \"\$(cut -d. -f1 /proc/uptime) die=\$d max0=\$(cat \$C/policy0/scaling_max_freq) max1=\$(cat \$C/policy1/scaling_max_freq) max9=\$(cat \$C/policy9/scaling_max_freq) cur0=\$(cat \$C/policy0/scaling_cur_freq) cur9=\$(cat \$C/policy9/scaling_cur_freq) hw0=\$(cat \$C/policy0/cpuinfo_cur_freq 2>/dev/null) hw9=\$(cat \$C/policy9/cpuinfo_cur_freq 2>/dev/null) pmp=\$(find /sys/kernel/debug/apple-pmp-report -type f 2>/dev/null | xargs cat 2>/dev/null | tr -d ' ' | tr '\\n' ',')\"; sleep 1; done) >/tmp/tw-therm.txt & for i in \$(seq 1 14); do (while [ ! -e \$H ] && [ \$(cut -d. -f1 /proc/uptime) -lt \$end ]; do :; done) & done; hot=0; maxt=0; n=0; bad=0; while [ \$(cut -d. -f1 /proc/uptime) -lt \$end ]; do t=\$(die); [ \$t -gt \$maxt ] && maxt=\$t; [ \$t -gt $DIE_STOP ] && touch \$H; [ -e \$H ] && { hot=\$maxt; break; }; n=\$((n+1)); dd if=/dev/urandom of=\$T/tw-load.bin bs=1M count=32 conv=fsync 2>/dev/null; a=\$(sha256sum \$T/tw-load.bin|cut -c1-64); echo 3 > /proc/sys/vm/drop_caches; b=\$(sha256sum \$T/tw-load.bin|cut -c1-64); [ \"\$a\" = \"\$b\" ] || bad=\$((bad+1)); done; wait; rm -f \$T/tw-load.bin; echo \"io_loops=\$n mismatches=\$bad online=\$(cat /sys/devices/system/cpu/online) errors=\$(dmesg | grep -c -E '$ERRS') die_max=\$maxt hot=\$hot\"" \
        >"$LOG/$st-load.txt" 2>&1
    say "$st load: $(tr '\n' ' ' <"$LOG/$st-load.txt")"
    # Timing uses /proc/uptime: chronyd steps the wall clock ~1 min after boot (a 96 s jump cut the 0007 load to 22 s).
    # 1 Hz die + cpufreq QoS trace (REX: a scaling_max_freq drop below 4512000 near the peak = Aurora's fast-die limit acted).
    $SSH 'cat /tmp/tw-therm.txt' >"$LOG/$st-therm.txt" 2>&1
    say "$st therm: $(wc -l <"$LOG/$st-therm.txt") samples; min max0/max1/max9 = $(awk '{for(i=2;i<=NF;i++){split($i,a,"="); if(!(a[1] in m)||a[2]<m[a[1]])m[a[1]]=a[2]; if(a[2]>M[a[1]])M[a[1]]=a[2]}} END{printf "%s/%s/%s, die max %s", m["max0"], m["max1"], m["max9"], M["die"]}' "$LOG/$st-therm.txt")"
    # aurb 23:09: the 14-way spin reached 100.25 C at ~119 s, while the SMC fans were still ramping (2311/2503 rpm right after, die
    # 75 C 15 s later). A trip under load kills the spinners, which removes the heat, so it is a WARN; idle/soak trips still STOP.
    grep -q "hot=0" "$LOG/$st-load.txt" || say "$st WARN: CPU Die Max passed $DIE_STOP mC under load; spinners killed, continuing"
    # Hard line (REX): Linux has no thermal response on this kernel, so this guard is the only one. STOP if the load sample ever
    # reached DIE_HARD (105 C) or the die is still above DIE_STOP 15 s after the spinners were killed (fans not ramping/no throttle).
    # 0010: the trace saw 105.7 C while the loop's own samples peaked at 101.6 C, so use the max over both.
    local dmax; dmax=$( { grep -o 'die_max=[0-9]*' "$LOG/$st-load.txt"; grep -o 'die=[0-9]*' "$LOG/$st-therm.txt"; } | cut -d= -f2 | sort -n | tail -1)
    [ "${dmax:-0}" -ge "${DIE_HARD:-105000}" ] && { fail "$st: CPU Die Max ${dmax} mC under load >= DIE_HARD"; return; }
    sleep 15
    local after; after=$($SSH 'echo die=$(cat /sys/class/hwmon/hwmon2/temp1_input) fan1=$(cat /sys/class/hwmon/hwmon2/fan1_input) fan2=$(cat /sys/class/hwmon/hwmon2/fan2_input)' 2>/dev/null)
    say "$st 15 s after load: $after"
    t=$(echo "$after" | sed -n 's/.*die=\([0-9]*\).*/\1/p')
    [ "${t:-0}" -gt "$DIE_STOP" ] && { fail "$st: die still ${t} mC 15 s after the load (no cooling)"; return; }
    grep -q "mismatches=0 online=0-13 errors=0" "$LOG/$st-load.txt" || { fail "$st: load check failed"; return; }
    # Idle soak: WFI-retention bugs showed up as hangs after quiet periods, so poll ssh once a minute.
    local m=0
    while [ "$m" -lt "${SOAK_MIN:-10}" ]; do
        m=$((m + 1)); sleep 60; t=$($SSH "$DIE; echo \$(die)" 2>/dev/null) || { fail "$st: ssh lost after $m min of idle soak"; return; }
        echo "soak min $m die $t" >>"$LOG/$st-soak-die.txt"
        [ "${t:-0}" -gt "$DIE_STOP" ] 2>/dev/null && { fail "$st: CPU Die Max ${t} mC during the idle soak"; return; }
    done
    $SSH "echo online=\$(cat /sys/devices/system/cpu/online) errors=\$(dmesg | grep -c -E '$ERRS')" >"$LOG/$st-soak.txt" 2>&1
    say "$st soak ${SOAK_MIN:-10} min: $(cat "$LOG/$st-soak.txt")"
    grep -q "online=0-13 errors=0" "$LOG/$st-soak.txt" || { fail "$st: soak check failed"; return; }
    say "$st PASS"
    $SSH 'dmesg' >"$LOG/$st-dmesg-end.txt" 2>&1 || true
    $SSH 'sync; nohup sh -c "sleep 1; reboot" >/dev/null 2>&1 </dev/null &'
}
for st in ${STAGES:-$DEFAULT_STAGES}; do
    case $st in
    gpugate)
        fresh_proxy gpugate || continue
        boot_obj gpugate "$GATE_OBJ" "$GATE_SHA"; ssh_ok=$?
        CL="$LOG/gpugate-chainload.log"
        grep -a -h -E "OS FW version|System FW version|FDT: GPU|pmgr: [0-9]+\.(AFR|GFX)|pmgr: (timeout|failed to restore|Invalid ADT)|Exception|SError|Unhandled exception|AOP|Vectoring" \
            "$CL" "$LOG/gpugate-console.log" >"$LOG/gpugate-m1n1.txt" 2>/dev/null
        # dapf's routine "Skipping /arm-io/dart-… (async L2C SError on this M4 SoC)" lines are not errors.
        if grep -a -v "dapf: Skipping" "$LOG/gpugate-m1n1.txt" |
            grep -a -q -E "Exception|SError|Unhandled exception|pmgr: timeout while trying to set mode|pmgr: failed to restore|Invalid ADT power-state topology"; then
            fail "gpugate: m1n1 error, see gpugate-m1n1.txt (do not move this m1n1 into an object)"; continue
        fi
        grep -a -q "FDT: GPU: invalid T6040" "$LOG/gpugate-m1n1.txt" && { fail "gpugate: fill disabled the GPU (a check fired; safe, but the gate failed)"; continue; }
        grep -a -q "FDT: GPU: T6040 cores" "$LOG/gpugate-m1n1.txt" || { fail "gpugate: no 'FDT: GPU: T6040 cores' line"; continue; }
        grep -a -q "Vectoring to next stage" "$CL" || { fail "gpugate: no handoff (hang after the fill? DebugUSB reboot)"; continue; }
        say "gpugate m1n1: $(grep -a -o 'FDT: GPU: T6040 cores[^[:cntrl:]]*' "$LOG/gpugate-m1n1.txt" | head -1)"
        [ $ssh_ok = 0 ] || { fail "gpugate: Linux up but no ssh"; continue; }
        $SSH 'd=/proc/device-tree/soc/gpu@288000000; h() { od -An -tx1 "$1" 2>/dev/null | tr -d " \n"; }; for p in apple,t6040-handoff-version apple,core-mask apple,max-power-mw; do echo "$p=$(h $d/$p)"; done; for r in gpu-fw-text gpu-fw-data uat-ttbs uat-pagetables uat-l2-pagetables uat-handoff; do echo "$r status=$(tr -d "\0" < /proc/device-tree/reserved-memory/$r/status) reg=$(h /proc/device-tree/reserved-memory/$r/reg)"; done; [ -e /sys/bus/platform/devices/288000000.gpu/driver ] && echo "DRIVER BOUND" || echo "no driver bound"; echo "new_errors=$(dmesg | grep -c -E "SError|Internal error|DART.*fault|crashed")"' \
            >"$LOG/gpugate-state.txt" 2>&1
        say "gpugate state: $(tr '\n' ' ' <"$LOG/gpugate-state.txt")"
        grep -q "apple,t6040-handoff-version=00000002" "$LOG/gpugate-state.txt" || fail "gpugate: handoff-version is not 2"
        grep -q "apple,core-mask=000fffff" "$LOG/gpugate-state.txt" || fail "gpugate: core mask is not 0xfffff (do not proceed to the GPU driver)"
        [ "$(grep -c "status=okay" "$LOG/gpugate-state.txt")" = 6 ] || fail "gpugate: not all six reserved regions okay"
        grep -q "no driver bound" "$LOG/gpugate-state.txt" || fail "gpugate: a driver bound to the gpu node"
        grep -q "new_errors=0" "$LOG/gpugate-state.txt" || fail "gpugate: new SError/DART/RTKit lines in dmesg"
        idle_power "$LOG/gpugate-power.dmesg"
        $SSH 'sync; nohup sh -c "sleep 1; reboot" >/dev/null 2>&1 </dev/null &' ;;
    pd)
        fresh_proxy pd || continue
        boot_obj pd "$B2G_OBJ" "$B2G_SHA" || { fail "pd: no ssh on bundle-2g"; continue; }
        $SSH 'P=/sys/module/tps6598x/parameters; echo 0xa0 > $P/write_window; echo 100 > $P/wake_ms; echo 1 > $P/bind; D=; for d in /sys/bus/spmi/devices/*-0c; do case $(readlink -f $d/of_node) in */spmi@509198000/usb-pd@c) D=${d##*/};; esac; done; echo hpm2_dev=$D; [ -n "$D" ] && echo $D > /sys/bus/spmi/drivers/tps6598x-spmi/bind; sleep 3; dmesg | grep -E -i "tps6598x|tipd|typec|Internal error|Unable to handle" | tail -40; ls /sys/class/typec 2>&1' \
            >"$LOG/pd-bind.txt" 2>&1
        say "pd bind: $(grep -c -E "Internal error: Oops|Unable to handle" "$LOG/pd-bind.txt") oops lines; $(grep -a -c -i "tps6598x" "$LOG/pd-bind.txt") tps lines"
        grep -q -E "Internal error: Oops|Unable to handle" "$LOG/pd-bind.txt" && { fail "pd: Oops on bind (see pd-bind.txt)"; continue; }
        say "pd: CJ, plug the bus-powered stick into the RIGHT port now (60 s)"; sleep 60
        $SSH 'dmesg | tail -40; for c in /sys/class/typec/*; do echo "$c: $(cat $c/power_role $c/data_role 2>/dev/null | tr "\n" " ")"; done; cat /sys/class/power_supply/*/online 2>/dev/null' \
            >"$LOG/pd-stick.txt" 2>&1
        say "pd stick: captured $(wc -l <"$LOG/pd-stick.txt") lines (check VBUS / enumeration by eye)"
        $SSH 'sync; nohup sh -c "sleep 1; reboot" >/dev/null 2>&1 </dev/null &' ;;
    rwfi2)  harness rwfi2 rwfi 2 ;;
    rwfie2) harness rwfie2 rwfie 2 ;;
    rwfi14) harness rwfi14 rwfi 14 ;;
    smp)
        fresh_proxy smp || continue
        RIG_AGENT=$AGENT CONLOG="$LOG/smp-console.log" scripts/t6040-boot-raw-object.sh "$SMP_OBJ" "$SMP_SHA" \
            >"$LOG/smp-boot.log" 2>&1
        for _ in $(seq 1 30); do $SSH true 2>/dev/null && break; sleep 10; done
        $SSH 'nproc; cat /proc/cmdline; cat /sys/module/idle/parameters/rwfi_lost; dmesg | grep -c -E "Internal error|BUG:|soft lockup|rcu_.*stall"; true' \
            >"$LOG/smp-state.txt" 2>&1 || { fail "smp: no ssh"; continue; }
        say "smp state: $(tr '\n' ' ' <"$LOG/smp-state.txt")"
        $SSH 'echo 1 > /sys/module/macsmc_power/parameters/log_power; sleep 300; echo 0 > /sys/module/macsmc_power/parameters/log_power; dmesg | grep macsmc-power' \
            >"$LOG/smp-power.dmesg" 2>&1
        python3 - "$LOG/smp-power.dmesg" <<'EOF' | tee -a "$LOG/window.log"
import re, statistics as st, sys
v = {k: [] for k in ("Sys", "CPU")}
for l in open(sys.argv[1]):
    for k in v:
        m = re.search(r"\b" + k + r"\s+([\d.]+)W", l)
        if m: v[k].append(float(m.group(1)))
print("smp idle power: " + " ".join(f"{k} median {st.median(a):.2f} W (n={len(a)})" for k, a in v.items() if a))
EOF
        $SSH 'T=/mnt/linux/wallace-write-test-r3; end=$(( $(cut -d. -f1 /proc/uptime) + 120 )); for i in $(seq 1 14); do (while [ $(cut -d. -f1 /proc/uptime) -lt $end ]; do :; done) & done; n=0; bad=0; while [ $(cut -d. -f1 /proc/uptime) -lt $end ]; do n=$((n+1)); dd if=/dev/urandom of=$T/tw-load.bin bs=1M count=32 conv=fsync 2>/dev/null; a=$(sha256sum $T/tw-load.bin|cut -c1-64); echo 3 > /proc/sys/vm/drop_caches; b=$(sha256sum $T/tw-load.bin|cut -c1-64); [ "$a" = "$b" ] || bad=$((bad+1)); done; wait; rm -f $T/tw-load.bin; echo "io_loops=$n mismatches=$bad online=$(cat /sys/devices/system/cpu/online) faults=$(dmesg | grep -c -E "Internal error|BUG:|soft lockup|rcu_.*stall")"; cat /sys/module/idle/parameters/rwfi_lost' \
            >"$LOG/smp-load.txt" 2>&1
        say "smp load: $(tr '\n' ' ' <"$LOG/smp-load.txt")"
        $SSH 'sync; nohup sh -c "sleep 1; reboot" >/dev/null 2>&1 </dev/null &' ;;
    aurora1)
        # Aurora 7.3 profile-1 base check (GPU off): env AURORA1_OBJ / AURORA1_SHA. PASS = Linux reaches ssh, root mounted,
        # no Oops/SError/DART fault; keyboard/trackpad and the Norwegian layout are CJ's eyes-on check.
        [ -n "${AURORA1_OBJ:-}" ] && [ -n "${AURORA1_SHA:-}" ] || { fail "aurora1: set AURORA1_OBJ and AURORA1_SHA"; continue; }
        fresh_proxy aurora1 || continue
        boot_obj aurora1 "$AURORA1_OBJ" "$AURORA1_SHA" || { fail "aurora1: no ssh (see aurora1-console.log / -chainload.log)"; continue; }
        $SSH 'uname -a; nproc; cat /proc/cmdline; head -c 200 /proc/device-tree/model; echo; mount | grep -E " / | /mnt/linux "; cat /sys/block/nvme0n1/queue/write_cache; ls /sys/class/input | tr "\n" " "; echo; ip -4 addr show wlan0 | grep inet; echo "errors=$(dmesg | grep -c -E "Internal error|Oops|BUG:|SError|DART.*fault|crashed|I/O error"; true)"; dmesg | grep -i -E "nvme|aic|spmi|dcuart|ttyDC" | head -20' \
            >"$LOG/aurora1-state.txt" 2>&1 || true
        say "aurora1 state: $(head -c 600 "$LOG/aurora1-state.txt" | tr '\n' ' ')"
        grep -q "errors=0" "$LOG/aurora1-state.txt" || fail "aurora1: kernel errors in dmesg"
        $SSH 'sync; nohup sh -c "sleep 1; reboot" >/dev/null 2>&1 </dev/null &' ;;
    gputrial)
        # 26.5.2-row GPU driver trial (CJ go 2026-11-03): env GPU_OBJ / GPU_SHA (Aurora 7.3 + drm/asahi + fw265 row, GPU/PMP DT,
        # m1n1 9febe9be). PASS = "M4: firmware identity accepted" + "...; READY" + "G16: M4 queue/resource graphs initialized",
        # no "Interface is mismatched" / "Firmware did not accept" / crash / fault / timeout. Any hang: DebugUSB reboot (next stage).
        [ -n "${GPU_OBJ:-}" ] && [ -n "${GPU_SHA:-}" ] || { fail "gputrial: set GPU_OBJ and GPU_SHA"; continue; }
        fresh_proxy gputrial || continue
        ssh_ok=0; boot_obj gputrial "$GPU_OBJ" "$GPU_SHA" || ssh_ok=1
        grep -a -h -E "FDT: GPU|pmgr: [0-9]+\.(AFR|GFX)|asahi|agx|G16|G17|M4: firmware|firmware build|Interface is mismatched|did not accept|GPU fault|GPU timeout|crashed|Exception|Unhandled" \
            "$LOG/gputrial-chainload.log" "$LOG/gputrial-console.log" 2>/dev/null | grep -a -v "dapf: Skipping" >"$LOG/gputrial-gpu.txt"
        [ $ssh_ok = 0 ] || { fail "gputrial: no ssh (hang?); console lines in gputrial-gpu.txt; DebugUSB reboot follows"; continue; }
        sleep 20  # let the GPU firmware finish its init before reading dmesg
        $SSH 'dmesg' >"$LOG/gputrial-dmesg-full.txt" 2>&1 || true
        $SSH 'dmesg | grep -i -E "aurora|28a600000|asahi|agx|G16|G17|M4: firmware|firmware build|Interface is mismatched|did not accept|GPU fault|GPU timeout|crashed|pmp|pmc|clpc|mcc"; ls -l /dev/dri 2>&1; cat /sys/class/drm/card1/device/driver/module/srcversion 2>/dev/null; echo "errors=$(dmesg | grep -c -E "Internal error|Oops|SError|DART.*fault"; true)"' \
            >"$LOG/gputrial-dmesg.txt" 2>&1 || true
        cat "$LOG/gputrial-dmesg.txt" >>"$LOG/gputrial-gpu.txt"
        if grep -a -q -E "Interface is mismatched|did not accept its initialization|unsupported GPU firmware build|crashed, device lost|GPU fault|GPU timeout" "$LOG/gputrial-gpu.txt"; then
            fail "gputrial: GPU firmware refused or faulted (see gputrial-gpu.txt)"
        elif grep -a -q "GPU firmware build:" "$LOG/gputrial-gpu.txt" && grep -a -q -E "\[drm\] Initialized aurora .* for 28a600000.gpu" "$LOG/gputrial-dmesg-full.txt"; then
            # T6040 runs drm/asahi's g17 path ("aurora"): V25G83 is InitAck::Status, polled inside probe, so a
            # registered DRM device means the firmware accepted its initialization.
            say "gputrial PASS: $(grep -a -o -E "GPU firmware build: [^[:cntrl:]]*" "$LOG/gputrial-gpu.txt" | head -1); $(grep -a -o -E "\[drm\] Initialized aurora [^[:cntrl:]]*" "$LOG/gputrial-dmesg-full.txt" | head -1)"
        else
            fail "gputrial: no identity/READY lines (driver not bound? see gputrial-gpu.txt)"
        fi
        # Leave the machine up (KEEP_UP=1, default) so the GPU state can be inspected; the next stage's fresh_proxy reboots.
        [ "${KEEP_UP:-1}" = 1 ] || $SSH 'sync; nohup sh -c "sleep 1; reboot" >/dev/null 2>&1 </dev/null &' ;;
    aura)      aur_smp aura wallace-aurora73-gpu-smp-nop "$AUR_A_SHA" 1 nop ;;
    aurb)      aur_smp aurb wallace-aurora73-gpu-smp-wfi "$AUR_B_SHA" 1 wfi ;;
    aurc)      aur_smp aurc wallace-aurora73-smp-wfi "$AUR_C_SHA" 0 wfi ;;
    aurnosme)  aur_smp aurnosme wallace-aurora73-smp-wfi-nosme "$AUR_N_SHA" 0 wfi ;;
    aurfd)     aur_smp aurfd wallace-aurora73-gpu-smp-wfi-fd110 "$AUR_FD_SHA" 1 wfi ;;
    aurp3)     aur_smp aurp3 wallace-aurora73-p3-smp-wfi "$AUR_P3_SHA" 0 wfi "$AUR_P3_POST" ;;
    w73w1)     # 2015: Wallace 7.3.0-w1 daily object (w73/stage), GPU on, WFI; REX STOPs via AUR_POST_STOP + W73_POST_STOP.
               AUR=$OUT/w73/stage AUR_POST_STOP="$AUR_POST_STOP|$W73_POST_STOP" \
                   aur_smp w73w1 wallace-7.3.0-w1-e9accf0e "$W73_W1_SHA" 1 wfi "$W73_POST"
               grep -a -c -E "dapf: Initialized /arm-io/dart-(mtp|aop)" "$LOG/w73w1-chainload.log" | grep -q '^2$' ||
                   say "w73w1 STOP-CHECK: the m1n1 log lacks one of the two DAPF Initialized lines (see w73w1-chainload.log)" ;;
    aurdcp)    aur_smp aurdcp wallace-aurora73-gpu-smp-wfi-dcp "$AUR_DCP_SHA" 1 wfi "$AUR_DCP_POST" ;;
    aurdcpmd)  [ -n "$AUR_DCPMD_SHA" ] || { fail "aurdcpmd: no pinned object (1427c3f7 superseded; set AUR_DCPMD_SHA from REX's cbe5283dd057 rebuild)"; continue; }
               aur_smp aurdcpmd wallace-aurora73-gpu-smp-wfi-dcpmd "$AUR_DCPMD_SHA" 1 wfi "$AUR_DCP_POST" ;;
    rxcount)
        # 2004 / 5013: count HID boot stalls. RX_N boots of the RX-rearm twin, RX_CTRL boots of 2g-rwfi interleaved as a
        # same-window control. Each boot is a DebugUSB reboot + proxy chainload, the path of the 2/11 baseline (the 2025-10-25
        # C runs were dcuart chainloads from the proxy). A stall = no "input: Apple DockChannel Keyboard" 30 s after ssh.
        # Unattended; nothing is written but the usual root.
        rn=${RX_N:-25}; rc=${RX_CTRL:-8}; tot=$((rn + rc)); rxs=0; rxb=0; cts=0; ctb=0
        for k in $(seq 1 "$tot"); do
            if [ "$rc" -gt 0 ] && [ $((k * rc / tot)) -gt $(((k - 1) * rc / tot)) ]; then w=ctrl o=$D71_OBJ s=$D71_SHA
            else w=rx o=$RX_OBJ s=$RX_SHA; fi
            fresh_proxy "rxcount-$k" || break
            if ! boot_obj "rxcount-$k" "$o" "$s"; then fail "rxcount $k ($w): no ssh"; break; fi
            sleep 30
            r=$($SSH "echo kb=\$(dmesg | grep -c 'input: Apple DockChannel Keyboard') tp=\$(dmesg | grep -c 'input: Apple DockChannel Multi-touch') hidspi=\$(dmesg | grep -c 'IPD HIDSPI attached') errors=\$(dmesg | grep -c -E '$ERRS')" 2>&1)
            $SSH 'dmesg' >"$LOG/rxcount-$k-$w-dmesg.txt" 2>&1 || true
            case "$r" in *"kb=0 "*) st=STALL ;; *"kb="[1-9]*) st=ok ;; *) st="?($r)" ;; esac
            if [ "$w" = rx ]; then rxb=$((rxb + 1)); [ "$st" = STALL ] && rxs=$((rxs + 1)); else ctb=$((ctb + 1)); [ "$st" = STALL ] && cts=$((cts + 1)); fi
            say "rxcount $k/$tot $w: $st ($r)"
        done
        say "rxcount result: rx-rearm stalls $rxs/$rxb, 2g-rwfi control stalls $cts/$ctb (control is a sanity check only, ~1.5 expected; inference rests on the 2/11 baseline; 0/25 has p~0.007 if the patch did nothing)" ;;
    pd71)
        # 305 on the 2g-rwfi kernel (the enrolled daily; carries the fixed tipd SPMI driver and the bind-by-hand hpm2 DT).
        # Same steps as 'pd'. Attended: SPMI writes to hpm2 inside SPMI_SAFETY Entry 1; CJ plugs the stick.
        fresh_proxy pd71 || continue
        boot_obj pd71 "$D71_OBJ" "$D71_SHA" || { fail "pd71: no ssh on 2g-rwfi"; continue; }
        $SSH 'P=/sys/module/tps6598x/parameters; echo 0xa0 > $P/write_window; echo 100 > $P/wake_ms; echo 1 > $P/bind; D=; for d in /sys/bus/spmi/devices/*-0c; do case $(readlink -f $d/of_node) in */spmi@509198000/usb-pd@c) D=${d##*/};; esac; done; echo hpm2_dev=$D; [ -n "$D" ] && echo $D > /sys/bus/spmi/drivers/tps6598x-spmi/bind; sleep 3; dmesg | grep -E -i "tps6598x|tipd|typec|Internal error|Unable to handle" | tail -40; ls /sys/class/typec 2>&1' \
            >"$LOG/pd71-bind.txt" 2>&1
        say "pd71 bind: $(grep -c -E "Internal error: Oops|Unable to handle" "$LOG/pd71-bind.txt") oops lines; $(grep -a -c -i "tps6598x" "$LOG/pd71-bind.txt") tps lines"
        grep -q -E "Internal error: Oops|Unable to handle" "$LOG/pd71-bind.txt" && { fail "pd71: Oops on bind (see pd71-bind.txt)"; continue; }
        grep -q "hpm2_dev=1-0c\|hpm2_dev=0-0c" "$LOG/pd71-bind.txt" || { fail "pd71: no hpm2 SPMI device (spmi@509198000/usb-pd@c)"; continue; }
        say "pd71: CJ, plug the bus-powered stick into the RIGHT port now (60 s)"; sleep 60
        $SSH 'dmesg | tail -60; for c in /sys/class/typec/*; do echo "$c: $(cat $c/power_role $c/data_role 2>/dev/null | tr "\n" " ")"; done; cat /sys/class/power_supply/*/online 2>/dev/null; ls /sys/bus/usb/devices' \
            >"$LOG/pd71-stick.txt" 2>&1
        say "pd71 stick: captured $(wc -l <"$LOG/pd71-stick.txt") lines (check VBUS / enumeration by eye)"
        $SSH 'sync; nohup sh -c "sleep 1; reboot" >/dev/null 2>&1 </dev/null &' ;;
    freeze)
        # 5045: one s2idle cycle on 2g-rwfi (never on 2e/2f or Aurora). Attended: CJ wakes the M4 with a short power-button
        # press (or lid close/open) after ~60 s. Pass = suspend entry + exit in dmesg, ssh back, no nvme reset, NVMe write/reread
        # OK on /mnt/linux, WiFi routed, keyboard + trackpad present, errors 0. Power while frozen = log_power lines in between.
        fresh_proxy freeze || continue
        boot_obj freeze "$D71_OBJ" "$D71_SHA" || { fail "freeze: no ssh on 2g-rwfi"; continue; }
        sleep 60
        $SSH "cat /sys/power/state; cat /proc/cmdline; cat /proc/sys/kernel/random/boot_id; echo errors=\$(dmesg | grep -c -E '$ERRS'); echo wakeup_count=\$(cat /sys/power/wakeup_count); for w in /sys/devices/platform/soc/*.smc/macsmc-input/power/wakeup; do echo \$w=\$(cat \$w); done" >"$LOG/freeze-pre.txt" 2>&1
        grep -q -w freeze "$LOG/freeze-pre.txt" || { fail "freeze: /sys/power/state lacks freeze"; continue; }
        grep -q "errors=0" "$LOG/freeze-pre.txt" || { fail "freeze: errors before the freeze"; continue; }
        $SSH 'echo 1 > /sys/module/macsmc_power/parameters/log_power; sync; nohup sh -c "sleep 3; echo freeze > /sys/power/state" >/dev/null 2>&1 </dev/null &'
        say "freeze: M4 entering s2idle now. CJ: wait about 60 s, then wake it with a SHORT TAP of the power button (or lid close/open). Do NOT hold it: a held button forces a shutdown and ends the test"
        for _ in $(seq 1 20); do $SSH true 2>/dev/null || break; sleep 3; done
        up=0; for _ in $(seq 1 90); do sleep 10; $SSH true 2>/dev/null && { up=1; break; }; done
        [ $up = 1 ] || { fail "freeze: no ssh 15 min after the freeze (DebugUSB reboot follows; exFAT repair runs at the next boot)"; continue; }
        sleep 10
        $SSH 'echo 0 > /sys/module/macsmc_power/parameters/log_power; dmesg' >"$LOG/freeze-dmesg.txt" 2>&1
        $SSH "cat /proc/sys/kernel/random/boot_id; T=/mnt/linux; dd if=/dev/urandom of=\$T/tw-freeze.bin bs=1M count=64 conv=fsync 2>/dev/null; a=\$(sha256sum \$T/tw-freeze.bin|cut -c1-64); echo 3 > /proc/sys/vm/drop_caches; b=\$(sha256sum \$T/tw-freeze.bin|cut -c1-64); rm -f \$T/tw-freeze.bin; [ \"\$a\" = \"\$b\" ] && echo nvme_rw=ok || echo nvme_rw=MISMATCH; gw=\$(ip -4 route | sed -n 's/^default via \\([0-9.]*\\).*/\\1/p' | head -1); ping -c 3 -W 2 \$gw >/dev/null 2>&1 && echo wifi=ok || echo wifi=FAIL; ls /sys/class/input | tr '\n' ' '; echo; echo online=\$(cat /sys/devices/system/cpu/online) rwfi_lost=\$(cat /sys/module/idle/parameters/rwfi_lost 2>/dev/null) errors=\$(dmesg | grep -c -E '$ERRS')" \
            >"$LOG/freeze-post.txt" 2>&1
        D="$LOG/freeze-dmesg.txt"
        say "freeze: entry=$(grep -a -c 'PM: suspend entry (s2idle)' "$D") exit=$(grep -a -c 'PM: suspend exit' "$D") nvme_reset=$(grep -a -c -i -E 'nvme_reset_ctrl|resetting controller|nvme.*reset' "$D"); $(tr '\n' ' ' <"$LOG/freeze-post.txt" | head -c 500)"
        grep -q "$(sed -n 3p "$LOG/freeze-pre.txt")" "$LOG/freeze-post.txt" || say "freeze WARN: boot_id changed (the M4 rebooted instead of resuming)"
        awk '/PM: suspend entry/{f=1} f&&/macsmc-power/{print} /PM: suspend exit/{f=0}' "$D" >"$LOG/freeze-power.txt"
        say "freeze: $(wc -l <"$LOG/freeze-power.txt") log_power lines between entry and exit (see freeze-power.txt)"
        if grep -a -q 'PM: suspend exit' "$D" && grep -q nvme_rw=ok "$LOG/freeze-post.txt" && grep -q wifi=ok "$LOG/freeze-post.txt" &&
            grep -q "errors=0" "$LOG/freeze-post.txt" && ! grep -a -q -i -E 'nvme_reset_ctrl|resetting controller' "$D"; then
            say "freeze PASS (check keyboard/trackpad by hand)"
        else fail "freeze: see freeze-post.txt / freeze-dmesg.txt"; fi
        $SSH 'sync; nohup sh -c "sleep 1; reboot" >/dev/null 2>&1 </dev/null &' ;;
    repark)
        # 2005 / 5040 on object C (re-park + the 5035/5036 kexec hooks). Attended: kexec is the last step. Hotplug cpu1 off/on
        # x10 under load, all 13 secondaries off/on, then kexec into the same kernel + initramfs (copied to /mnt/linux), reusing
        # the cmdline and the live FDT. Pass = no "did not reach the m1n1 re-park entry", online 0-13 after each step, errors 0;
        # kernel 1 logs "kexec: SMC/MTP RTKit quiesced (0)" (captured by a dmesg -w tail), kernel 2 has a new boot_id, 14 CPUs,
        # SMC, keyboard and WiFi. kexec skips the clean-shutdown path: sync first; the init's fsck.exfat repairs a dirty flag.
        fresh_proxy repark || continue
        boot_obj repark "$RPK_OBJ" "$RPK_SHA" || { fail "repark: no ssh on object C"; continue; }
        sleep 30
        $SSH "echo repark_props=\$(ls /proc/device-tree/cpus/*/apple,m1n1-repark-addr 2>/dev/null | wc -l); echo online=\$(cat /sys/devices/system/cpu/online); cat /proc/sys/kernel/random/boot_id; command -v kexec || echo no-kexec; echo errors=\$(dmesg | grep -c -E '$ERRS')" \
            >"$LOG/repark-pre.txt" 2>&1
        say "repark pre: $(tr '\n' ' ' <"$LOG/repark-pre.txt")"
        grep -q "online=0-13" "$LOG/repark-pre.txt" || { fail "repark: not 14 CPUs at boot"; continue; }
        grep -q "repark_props=0" "$LOG/repark-pre.txt" && { fail "repark: no apple,m1n1-repark-addr in the DT (m1n1 0008 not running?)"; continue; }
        $SSH "C=/sys/devices/system/cpu; T=/mnt/linux; end=\$(( \$(cut -d. -f1 /proc/uptime) + 600 )); for i in 1 2 3 4; do (while [ \$(cut -d. -f1 /proc/uptime) -lt \$end ] && [ ! -e /tmp/rp-stop ]; do :; done) & done; (while [ ! -e /tmp/rp-stop ]; do dd if=/dev/urandom of=\$T/tw-rp.bin bs=1M count=16 conv=fsync 2>/dev/null; done) & rm -f /tmp/rp-stop; for i in \$(seq 1 10); do echo 0 > \$C/cpu1/online; r1=\$?; sleep 1; o1=\$(cat \$C/online); echo 1 > \$C/cpu1/online; r2=\$?; sleep 1; echo \"cycle \$i off_rc=\$r1 on_rc=\$r2 offline_view=\$o1 online=\$(cat \$C/online)\"; done; for c in \$(seq 1 13); do echo 0 > \$C/cpu\$c/online; done; sleep 2; echo all_off online=\$(cat \$C/online); for c in \$(seq 1 13); do echo 1 > \$C/cpu\$c/online; done; sleep 2; echo all_on online=\$(cat \$C/online); touch /tmp/rp-stop; wait; rm -f \$T/tw-rp.bin /tmp/rp-stop; echo warn=\$(dmesg | grep -c 'did not reach the m1n1 re-park entry') rwfi_lost=\$(cat /sys/module/idle/parameters/rwfi_lost 2>/dev/null) errors=\$(dmesg | grep -c -E '$ERRS')" \
            >"$LOG/repark-hotplug.txt" 2>&1
        say "repark hotplug: $(tail -3 "$LOG/repark-hotplug.txt" | tr '\n' ' ')"
        $SSH 'dmesg' >"$LOG/repark-dmesg-k1.txt" 2>&1 || true
        if [ "$(grep -c 'off_rc=0 on_rc=0 offline_view=0,2-13 online=0-13' "$LOG/repark-hotplug.txt")" != 10 ] ||
            ! grep -q "all_off online=0$" "$LOG/repark-hotplug.txt" || ! grep -q "all_on online=0-13" "$LOG/repark-hotplug.txt" ||
            ! grep -q "warn=0 .*errors=0" "$LOG/repark-hotplug.txt"; then
            fail "repark: hotplug did not pass (see repark-hotplug.txt); no kexec"; continue
        fi
        say "repark hotplug PASS"
        grep -q no-kexec "$LOG/repark-pre.txt" && { fail "repark: no kexec binary on the root; kexec step skipped"; continue; }
        K2=$(mktemp -d); gunzip -c "$(dirname "$RPK_OBJ")/Image.gz" >"$K2/Image"; cp "$(dirname "$RPK_OBJ")/initramfs.cpio.gz" "$K2/"
        $SSH 'mkdir -p /mnt/linux/wallace-2005-k2' && $SCP "$K2/Image" "$K2/initramfs.cpio.gz" root@192.0.2.12:/mnt/linux/wallace-2005-k2/ >/dev/null 2>&1
        rm -rf "$K2"
        $SSH 'cd /mnt/linux/wallace-2005-k2 && kexec -l Image --initrd=initramfs.cpio.gz --reuse-cmdline; echo kexec_load_rc=$?; cat /sys/kernel/kexec_loaded' >"$LOG/repark-kexec-load.txt" 2>&1
        say "repark kexec load: $(tr '\n' ' ' <"$LOG/repark-kexec-load.txt")"
        grep -q "kexec_load_rc=0" "$LOG/repark-kexec-load.txt" || { fail "repark: kexec -l failed"; continue; }
        # kexec -l rc 0 is itself a 2005 result: cpu_die made cpus_are_stuck_in_kernel() false at 14 CPUs.
        say "repark: kexec -l accepted at 14 CPUs (cpus_are_stuck_in_kernel() is false: re-park cpu_die is live)"
        # Three sources for kernel 1's last lines (REX review): ssh drops when brcmfmac's PCI shutdown runs, which is BEFORE
        # macsmc's .shutdown (reverse add order), so the ssh tail likely misses the quiesce line. The DebugUSB console
        # (console=ttydc0, ignore_loglevel) gets printk, and kernel 2 saves pstore's console-ramoops-0 (kexec keeps DRAM).
        $SSH 'cat /dev/kmsg' >"$LOG/repark-k1-tail.txt" 2>&1 & tailpid=$!
        pkill -f "^cat /tmp/m1n1$" 2>/dev/null; (timeout 420 cat /tmp/m1n1 >"$LOG/repark-k1-console.log" 2>&1 &)
        sleep 2
        say "repark: kexec -e now (kernel 1 offlines its secondaries through the m1n1 re-park entry)"
        $SSH 'sync; nohup sh -c "sleep 2; sync; kexec -e" >/dev/null 2>&1 </dev/null &'
        for _ in $(seq 1 20); do $SSH true 2>/dev/null || break; sleep 3; done
        up=0; for _ in $(seq 1 36); do sleep 10; $SSH true 2>/dev/null && { up=1; break; }; done
        kill $tailpid 2>/dev/null
        say "repark k1 lines: $(grep -a -h -E 'kexec|quiesced|re-park|Bye|Starting new kernel' "$LOG/repark-k1-tail.txt" "$LOG/repark-k1-console.log" 2>/dev/null | tr '\n' ';' | head -c 500)"
        [ $up = 1 ] || { fail "repark: kernel 2 has no ssh after 6 min (DebugUSB reboot follows; a power cycle if that fails)"; continue; }
        sleep 30
        $SSH 'dmesg' >"$LOG/repark-dmesg-k2.txt" 2>&1 || true
        $SSH 'cat /sys/fs/pstore/console-ramoops-0 2>/dev/null; ls /sys/fs/pstore' >"$LOG/repark-k1-pstore.txt" 2>&1 || true
        $SSH "cat /proc/sys/kernel/random/boot_id; echo online=\$(cat /sys/devices/system/cpu/online); echo smc=\$(ls /sys/class/power_supply | tr '\n' ,); echo kb=\$(dmesg | grep -c 'input: Apple DockChannel Keyboard'); echo wifi=\$(ip -4 addr show wlan0 2>/dev/null | grep -c inet); echo exfat_dirty=\$(dmesg | grep -c 'linux exFAT is dirty'); echo errors=\$(dmesg | grep -c -E '$ERRS')" \
            >"$LOG/repark-k2.txt" 2>&1
        say "repark kernel 2: $(tr '\n' ' ' <"$LOG/repark-k2.txt")"
        grep -q "$(sed -n 3p "$LOG/repark-pre.txt")" "$LOG/repark-k2.txt" && { fail "repark: same boot_id, kexec did not happen"; continue; }
        if grep -q "online=0-13" "$LOG/repark-k2.txt" && grep -q "kb=1" "$LOG/repark-k2.txt" && grep -q "wifi=1" "$LOG/repark-k2.txt" &&
            grep -q "errors=0" "$LOG/repark-k2.txt" &&
            cat "$LOG/repark-k1-tail.txt" "$LOG/repark-k1-console.log" "$LOG/repark-k1-pstore.txt" 2>/dev/null | grep -a -q "SMC RTKit quiesced (0)"; then
            say "repark PASS (hotplug + kexec with SMC/MTP/WiFi in kernel 2)"
        else fail "repark: kexec ran but kernel 2 is incomplete or kernel 1's quiesce line is missing (see repark-k2.txt, repark-k1-tail.txt, -console.log, -pstore.txt)"; fi
        $SSH 'rm -rf /mnt/linux/wallace-2005-k2; sync; nohup sh -c "sleep 1; reboot" >/dev/null 2>&1 </dev/null &' ;;
    arch)
        # 5048: first bare-metal boot of the Arch (systemd) root: env ARCH_OBJ / ARCH_SHA (2g-rwfi kernel/DTB/m1n1 + the 5048
        # initramfs + wallace.root=<arch image>). Needs the Arch root and wallace-home.img on the exFAT and the Alpine root's
        # ssh host keys + authorized_keys (else BatchMode ssh fails). Attended: CJ checks the Norwegian layout at the console
        # and in X. Then a systemd reboot with the console captured, a second boot, and the init's exFAT VolumeFlags check.
        [ -n "${ARCH_OBJ:-}" ] && [ -n "${ARCH_SHA:-}" ] || { fail "arch: set ARCH_OBJ and ARCH_SHA"; continue; }
        fresh_proxy arch || continue
        boot_obj arch "$ARCH_OBJ" "$ARCH_SHA" || { fail "arch: no ssh (see arch-console.log)"; continue; }
        sleep 20
        $SSH "head -2 /etc/os-release; readlink /proc/1/exe; cat /proc/cmdline; systemctl is-system-running; systemctl --failed --no-legend; findmnt -n -o SOURCE,TARGET,FSTYPE / ; findmnt -n -o SOURCE,TARGET,FSTYPE /root; findmnt -n -o SOURCE,TARGET,FSTYPE /mnt/linux; cat /etc/vconsole.conf; echo LANG=\$LANG; nproc; ip -4 addr show wlan0 | grep inet; ls /sys/class/input | tr '\n' ' '; echo; echo exfat_dirty=\$(dmesg | grep -c 'linux exFAT is dirty') errors=\$(dmesg | grep -c -E '$ERRS')" \
            >"$LOG/arch-state.txt" 2>&1
        $SSH 'dmesg' >"$LOG/arch-dmesg-1.txt" 2>&1 || true
        say "arch state: $(tr '\n' ' ' <"$LOG/arch-state.txt" | head -c 800)"
        grep -q -x "/usr/lib/systemd/systemd" "$LOG/arch-state.txt" || { fail "arch: PID 1 is not systemd"; continue; }
        grep -q "errors=0" "$LOG/arch-state.txt" || fail "arch: kernel errors (see arch-dmesg-1.txt)"
        say "arch: CJ, check the console keymap (ø æ å) and startx + i3 if wanted (do not touch the power button: logind powers off on it); reboot follows in ${ARCH_HOLD:-180} s"
        sleep "${ARCH_HOLD:-180}"
        # 240 s: systemd's default stop timeout is 90 s per hung unit (REX, WALLACE-M4). The shutdown program's say() goes to
        # /dev/console = the LAST console= (tty0, the panel), so "cleanly unmounted" is panel-only: CJ reads it there. The gate
        # is the second boot's exFAT/ext4 check; the DebugUSB capture keeps systemd-shutdown's printk lines.
        pkill -f "^cat /tmp/m1n1$" 2>/dev/null; (timeout 240 cat /tmp/m1n1 >"$LOG/arch-shutdown-console.log" 2>&1 &)
        $SSH 'systemctl reboot --no-block' >/dev/null 2>&1
        sleep 240
        say "arch shutdown: $(grep -a -E 'sdroot-shutdown|systemd-shutdown|Failed|cleanly unmounted' "$LOG/arch-shutdown-console.log" | tr '\n' ';' | head -c 600)"
        say "arch: CJ, the panel should have shown 'SD64 and its ext4 root are cleanly unmounted' before the reset"
        fresh_proxy arch2 || continue
        boot_obj arch2 "$ARCH_OBJ" "$ARCH_SHA" || { fail "arch2: no ssh on the second boot"; continue; }
        $SSH "dmesg | grep -E 'sdroot|VolumeFlags|exFAT|home image'; findmnt -n -o SOURCE,TARGET /root; ip -4 addr show wlan0 | grep inet; echo exfat_dirty=\$(dmesg | grep -c 'linux exFAT is dirty'); systemctl is-system-running" >"$LOG/arch2-state.txt" 2>&1
        say "arch2: $(tr '\n' ' ' <"$LOG/arch2-state.txt" | head -c 500)"
        grep -q "exfat_dirty=0" "$LOG/arch2-state.txt" && say "arch PASS (systemd root, clean reboot, exFAT clean on the next boot)" ||
            fail "arch: exFAT was dirty after the systemd reboot (fsck ran; see arch2-state.txt)"
        # Default: clean systemd reboot, so the next fresh_proxy (block B) does not hard-reset a mounted exFAT. ARCH_KEEP_UP=1 keeps it.
        [ "${ARCH_KEEP_UP:-0}" = 1 ] || { $SSH 'systemctl reboot --no-block' >/dev/null 2>&1; sleep 120; } ;;
    post71)
        fresh_proxy post71 || continue
        boot_obj post71 "$D71_OBJ" "$D71_SHA" || { fail "post71: no ssh on the 7.1 daily"; continue; }
        sleep 60  # settle before reading idle frequencies
        $SSH 'dmesg' >"$LOG/post71-dmesg-full.txt" 2>&1 || true
        $SSH "nproc; echo online=\$(cat /sys/devices/system/cpu/online); cat /proc/cmdline; echo rwfi_lost=\$(cat /sys/module/idle/parameters/rwfi_lost 2>/dev/null); for p in /sys/devices/system/cpu/cpufreq/policy*; do echo \"\${p##*/} cur=\$(cat \$p/scaling_cur_freq) min=\$(cat \$p/scaling_min_freq) max=\$(cat \$p/scaling_max_freq)\"; done; echo errors=\$(dmesg | grep -c -E '$ERRS'; true)" \
            >"$LOG/post71-state.txt" 2>&1 || true
        say "post71 state: $(tr '\n' ' ' <"$LOG/post71-state.txt" | head -c 700)"
        grep -q "errors=0" "$LOG/post71-state.txt" || fail "post71: kernel errors on the first 7.1 boot after Aurora"
        # REX's watch copied 2g-rwfi under Aurora 7.3 and verified it from page cache; re-verify cold under 7.1 before enrollment.
        $SSH 'sync; echo 3 > /proc/sys/vm/drop_caches; cd /mnt/linux/wallace-bundle-2g-rwfi && sha256sum -c SHA256SUMS' \
            >"$LOG/post71-relay-verify.txt" 2>&1
        if grep -q -v ': OK$' "$LOG/post71-relay-verify.txt" || ! grep -q ': OK$' "$LOG/post71-relay-verify.txt"; then
            say "post71 WARN: relayed 2g-rwfi did not verify cold: $(tr '\n' ' ' <"$LOG/post71-relay-verify.txt" | head -c 300)"
        else
            say "post71: relayed /mnt/linux/wallace-bundle-2g-rwfi verifies cold ($(grep -c ': OK$' "$LOG/post71-relay-verify.txt") files OK)"
        fi
        idle_power "$LOG/post71-power.dmesg"
        python3 - "$LOG/post71-power.dmesg" <<'EOF2' | tee -a "$LOG/window.log"
import re, statistics as st, sys
a = [float(m.group(1)) for l in open(sys.argv[1]) for m in [re.search(r"\bSys\s+([\d.]+)W", l)] if m]
if not a: print("post71: no power samples")
else:
    md = st.median(a)
    print(f"post71: Sys median {md:.2f} W vs 2g-rwfi baseline 4.53 W: " + ("WARN, possible leftover PMC/CLPC state" if md > 5.0 else "baseline level"))
EOF2
        [ "${KEEP_UP:-1}" = 1 ] || $SSH 'sync; nohup sh -c "sleep 1; reboot" >/dev/null 2>&1 </dev/null &' ;;
    *) say "unknown stage $st" ;;
    esac
done
say "window done; results in $LOG (commit them)"
RIG_AGENT=$AGENT scripts/rig-lease.sh release "$AGENT" --state healthy | tail -1
