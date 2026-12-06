#!/usr/bin/env bash
# Derive the PMU-SPMI + SMC-RTC read-only DTB from a daily DTB by exact property edits (WALLACE-ACTUAL request,
# CJ yes 2026-11-02). Enables nub_spmi0 (spmi@509014000) and smc rtc; marks the abbey nvmem provider pmic@e
# "read-only" so the nvmem core refuses EVERY cell write (rtc set_time, RTC_SYSTOHC, hwclock -w, smc-reboot
# cells): reads only. smc reboot stays disabled. SPMI_SAFETY.md Entry 2.
# usage: t6040-dtb-pmu-rtc-ro.sh <in.dtb (c98e66fe)> <out.dtb>
set -euo pipefail
IN=${1:?in.dtb}; OUT=${2:?out.dtb}
want=c98e66fed0f5a24d8291f0fca5e25412a7de25623861860f486d50bfe18e17a0
got=$(shasum -a 256 "$IN" | cut -d' ' -f1)
[ "$got" = "$want" ] || { echo "input is $got, expected bundle DTB $want" >&2; exit 1; }
cp "$IN" "$OUT"
fdtget "$OUT" /soc/spmi@509014000 compatible | grep -q "apple,t6040-spmi"
fdtget "$OUT" /soc/spmi@509014000/pmic@e compatible | grep -q "apple,spmi-nvmem"
fdtget "$OUT" /soc/smc@50c600000/rtc compatible | grep -q "apple,smc-rtc"
fdtget "$OUT" /soc/smc@50c600000/reboot compatible | grep -q "apple,smc-reboot"
fdtput -t s "$OUT" /soc/spmi@509014000 status okay
fdtput -t s "$OUT" /soc/spmi@509014000/pmic@e read-only ""
fdtput -t s "$OUT" /soc/smc@50c600000/rtc status okay
[ "$(fdtget "$OUT" /soc/smc@50c600000/reboot status)" = disabled ]
fdtput -t s "$OUT" / model "Apple MacBook Pro (M4 Pro) J614s [NVMe root, ramoops, PMS FPWM untouched, hpm2 PD endpoint, bind by hand, PMU SPMI + SMC RTC read-only]"
shasum -a 256 "$OUT"
