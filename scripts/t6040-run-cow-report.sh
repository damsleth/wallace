#!/usr/bin/env bash
# Ticket 5011: one fresh boot of the ticket-217 storage-free fault-205
# reproducer (daily301 Image, thin dcuart DTB, initramfs-cow-report) with a
# chosen m1n1 (siq | control | b | c) and maxcpus. Waits for T6040_COW_REPORT_END
# or a deadline, then counts kernel faults per reproducer run.
#   usage: [NOWFXT=0|1] [IDLE=nop|none|...] [XARGS_EXTRA='nohz=off ...'] t6040-run-cow-report.sh siq|control|b|c|bsiq0|bsiq2|bp0c1|bp1c0|be0 <maxcpus> <run-dir>
# IDLE (default nop) is passed as BOOT_IDLE; IDLE=none boots with no idle= (default WFI idle).
# IDLE=rwfi|wfe (5039) needs IMAGE=<a T6040_IDLE_WFE=1 -idlewfe Image>; the run is INVALID if the kernel ignored it.
# XARGS_EXTRA is appended to the bootargs and must appear in the FDT bootargs. INITRAMFS_VARIANT=hotplug
# uses initramfs-cow-hotplug (43180b37; ineffective: spin-table CPUs have no online file).
# bp0c1 / bp1c0 / be0: start-mask B (only the boot core + P0c1 / P1c0 / E0 started), 5015 idle cluster test.
# b / c (ticket 5015 step 3): the Mac-built CTRR reservation m1n1 variants
# (0001-0005+0007, and + 0006), evidence/2026-11-01-t6040-5015-mac-m1n1-recipe-and-step2-gaps.md.
# NOWFXT=1 appends arm64.nowfxt and then REQUIRES the boot log to lack
# "CPU features: detected: WFx with timeout", i.e. the override took effect.
# The daily301 default Image has no such override (the parameter is silently
# ignored there); NOWFXT=1 therefore defaults to the T6040_NOWFXT=1 twin of daily301.
# Requires the rig lease, a running kisd and the M4 at "Running proxy".
set -u
VAR=${1:?siq|control|b|c|bsiq0|bsiq2|bp0c1|bp1c0|be0}; IDLE=${IDLE:-nop}; N=${2:?maxcpus}; RUN=${3:?run directory}
WALLACE=$(cd "$(dirname "$0")/.." && pwd)
O=$HOME/code/linux-build-out
case "$VAR" in
    siq) M1N1=$O/m1n1-siq-20261025/m1n1-siq.bin; H=7cbf67fe88f73647 ;;
    control) M1N1=$O/m1n1-siq-20261025/m1n1-control.bin; H=bf4b24627560759f ;;
    b) M1N1=$O/m1n1-5015-mac-20261101/m1n1-5015b-build1.bin; H=f3437ab7064d856e ;;
    c) M1N1=$O/m1n1-5015-mac-20261101/m1n1-5015c-build1.bin; H=d0f10bb884cee793 ;;
    # B + SIQ_CFG_EL1 written on every CPU (0 = XNU's secondary disarm, 2 = fallback)
    bsiq0) M1N1=$O/m1n1-5015-siq-20261101/Bsiq0-a.bin; H=e690b45424ab8eca ;;
    bsiq2) M1N1=$O/m1n1-5015-siq-20261101/Bsiq2.bin; H=32d7c0a3ccc577e0 ;;
    # 5015 idle start mask: B, but only the boot core + one secondary started
    bp0c1) M1N1=$O/m1n1-5015-startmask-20261102/B-p0c1.bin; H=07ef0545e49c8497 ;;
    bp1c0) M1N1=$O/m1n1-5015-startmask-20261102/B-p1c0.bin; H=44425de5a0cc7090 ;;
    be0)   M1N1=$O/m1n1-5015-startmask-20261102/B-e0.bin;   H=e748346cc6dd576f ;;
    *) echo "variant must be siq, control, b, c, bsiq0, bsiq2, bp0c1, bp1c0 or be0" >&2; exit 2 ;;
esac
# NOWFXT=1 defaults to the 5015 pair's nowfxt kernel: daily301's base 4f2429104009 and flags
# plus Asahi d7da39a77b67, built twice identical; its plain twin reproduces daily301 a9a2096f
# byte for byte (evidence/2026-11-01-t6040-5015-nowfxt-kernel-pair.md).
if [ "${NOWFXT:-0}" = 1 ]; then
    IMAGE=${IMAGE:-Image-macsmc-hid-type-fix-trackpad-nbcon-ppp-cpufreq-nowfxt-5015pair.build1}
    IMAGE_SHA256=${IMAGE_SHA256:-9d5b12b684f79e2a8599d2b8789fdc84a34a8c1e78f094485ec68c242aeea4bd}
fi
IMAGE=${IMAGE:-Image-macsmc-hid-type-fix-trackpad-nbcon-ppp-cpufreq-daily301.build1}
IMAGE_SHA256=${IMAGE_SHA256:-a9a2096ff47cc8538090ad28cd0bc41b75b09354e90abff8135b3d242d987bc8}
# DTB/DTB_SHA256 override (5047/5039, opus 2026-11-02): run the harness with a kernel's own DTB (e.g. the bundle-1
# board.dtb for the 6d2e54a0d-based bundle Image) instead of the daily301-era thin dcuart DTB. Both must be given.
DTB=${DTB:-t6040-j614s-dcuart.dtb}
DTB_SHA256=${DTB_SHA256:-30b01736b5291aaa864f37f73192ec9877da97ab8ecf5d72c1ca92cf9c8af05d}
INITRAMFS=initramfs-cow-report.build1.cpio.gz
INITRAMFS_SHA=de1a5cd79e030468bff7f7f1fccaf03f2e34d705a4dc77a5aedd927d94fc9b29
# INITRAMFS_VARIANT=hotplug: same report, then onlines CPU N from wallace.online=N (XARGS_EXTRA) and
# watches it from cpu0 (scripts/t6040-init-cow-hotplug; 5015 idle, 2026-11-02).
case "${INITRAMFS_VARIANT:-}" in
    "") ;;
    hotplug) INITRAMFS=initramfs-cow-hotplug.build1.cpio.gz
             INITRAMFS_SHA=43180b3794e05f70fa4376d71dc9434cc43357e27d77ef2ce2f79fe42fea8484 ;;
    *) echo "unknown INITRAMFS_VARIANT" >&2; exit 2 ;;
esac
DEADLINE=${DEADLINE:-480}
NOWFXT=${NOWFXT:-0}
case "$NOWFXT" in
    0) XARGS= ;;
    1) XARGS=arm64.nowfxt ;;
    *) echo "NOWFXT must be 0 or 1" >&2; exit 2 ;;
esac
# XARGS_EXTRA: more kernel args for an ablation (e.g. nohz=off); checked in the cmdline below.
XARGS_EXTRA=${XARGS_EXTRA:-}
XARGS="${XARGS:+$XARGS }$XARGS_EXTRA"; XARGS=${XARGS% }
[ ! -e "$RUN" ] || { echo "refusing to reuse $RUN" >&2; exit 2; }
mkdir -p "$RUN"
[ "$(shasum -a 256 "$M1N1" | cut -c1-16)" = "$H" ] || { echo "m1n1 hash mismatch" >&2; exit 1; }
(cd "$O" && printf '%s  %s\n' \
    "$IMAGE_SHA256" "$IMAGE" \
    "$DTB_SHA256" "$DTB" \
    "$INITRAMFS_SHA" "$INITRAMFS" |
    shasum -a 256 -c -) >"$RUN/payload-check.txt" 2>&1 || { echo "payload hash mismatch" >&2; exit 1; }
cd "$WALLACE"
# RIG_AGENT defaults to claude (the launcher's author); another lease holder passes its own handle.
env "EXTRA_BOOTARGS=$XARGS" RIG_AGENT="${RIG_AGENT:-claude}" RIG_ENFORCE=1 M1N1DEVICE=/tmp/m1n1 \
    M1N1_BIN="$M1N1" IMAGE=$IMAGE BOOT_MAXCPUS="$N" BOOT_IDLE="$IDLE" \
    KERNEL_LOG_ARGS='ignore_loglevel printk.devkmsg=on console=ttydc0 console=tty0' \
    LOG_DIR="$RUN" CHAINLOAD_ATTEMPTS=1 BOOT_WAIT=5 T6040_KEEPALIVE=0 \
    bash scripts/t6040-boot-dcuart.sh $DTB $INITRAMFS >"$RUN/boot-script.out" 2>&1
echo "boot exit=$?" >>"$RUN/boot-script.out"
CON="$RUN/dcuart-console.log"
grep -q 'handoff done' "$RUN/boot-script.out" || { echo "no handoff; see $RUN/boot-script.out"; exit 1; }
grep -q "maxcpus=$N " "$RUN/dcuart-boot.log" || { echo "cmdline lacks maxcpus=$N" >&2; exit 1; }
if [ "$IDLE" = none ]; then
    grep -q "bootargs = .*idle=" "$RUN/dcuart-boot.log" && { echo "cmdline has idle= but IDLE=none" >&2; exit 1; }
else
    grep -q "idle=$IDLE " "$RUN/dcuart-boot.log" || { echo "cmdline lacks idle=$IDLE" >&2; exit 1; }
fi
for a in $XARGS_EXTRA; do
    grep -q "bootargs = .* $a " "$RUN/dcuart-boot.log" || { echo "cmdline lacks $a" >&2; exit 1; }
done
if [ "$NOWFXT" = 1 ]; then
    grep -q "arm64.nowfxt" "$RUN/dcuart-boot.log" || { echo "cmdline lacks arm64.nowfxt" >&2; exit 1; }
fi
t=0
while [ "$t" -lt "$DEADLINE" ]; do
    grep -q 'T6040_COW_REPORT_END' "$CON" 2>/dev/null && break
    # A boot that oopses before the reproducer starts is decided: stop
    # waiting 30 s after the Oops (5011: unpack fault at ~21 ms on CPU 5).
    if [ "$t" -ge 30 ] && grep -q 'Internal error: Oops' "$CON" 2>/dev/null &&
       ! grep -q 'T6040_COW_RUN_BEGIN' "$CON" 2>/dev/null; then
        break
    fi
    sleep 5; t=$((t + 5))
done
sleep 5
up=$(tr -d '\r' <"$CON" | grep -aoE 'Brought up [0-9]+ node, [0-9]+ CPUs' | tail -1)
# WFxT state as the kernel saw it. "on" with NOWFXT=1 means the override did not
# take (wrong Image): the run is not a nowfxt result and is marked INVALID.
# "unknown" = the boot never printed the CPU feature list (faulted earlier), so
# the override can be neither confirmed nor refuted; the fault counts still stand.
if tr -d '\r' <"$CON" | grep -aq 'CPU features: detected: WFx with timeout'; then wfxt=on
elif tr -d '\r' <"$CON" | grep -aq 'CPU features: detected:'; then wfxt=off
else wfxt=unknown; fi
valid=yes
[ "$NOWFXT" = 1 ] && [ "$wfxt" = on ] && valid=INVALID_nowfxt_not_applied
# 5039: an -idlewfe kernel prints "idle=<mode>: " from setup_idle. A console that came up (wfxt known)
# without it means the kernel ignored idle= (wrong Image, plain WFI); a silent boot stays a dead result.
case "$IDLE" in rwfi|rwfie|wfe) [ "$wfxt" != unknown ] && ! tr -d '\r' <"$CON" | grep -aq "idle=$IDLE: " &&
    valid=INVALID_idle_${IDLE}_not_applied ;; esac
# One line per fault: "Unable to handle kernel" always precedes the Oops.
oops=$(tr -d '\r' <"$CON" | grep -ac 'Internal error: Oops')
end=$(grep -c 'T6040_COW_REPORT_END' "$CON")
runs=$(tr -d '\r' <"$CON" | awk 'BEGIN{r="boot"} /T6040_COW_RUN_BEGIN/{r=$NF} /Internal error: Oops/{c[r]++} END{for (k in c) printf "%s:%d ", k, c[k]}')
diag=$(tr -d '\r' <"$CON" | grep -aoE 't6040-205: .*(stage [12]|AGAIN)' | sed -E 's/.*(stage [12]|AGAIN).*/\1/' | sort | uniq -c | tr -s ' ' | tr '\n' ',')
echo "RESULT valid=$valid diag='${diag:-none}' variant=$VAR maxcpus=$N idle=$IDLE nowfxt=$NOWFXT xargs='$XARGS_EXTRA' wfxt=$wfxt image=${IMAGE_SHA256:0:16} up='$up' report_end=$end faults_total=$oops per_run='${runs:-none}' waited=${t}s"
