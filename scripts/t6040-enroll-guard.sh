#!/usr/bin/env bash
# t6040-enroll-guard.sh — fail-closed guard for enrolling a B0 raw m1n1 object
# onto the DEDICATED m1n1 macOS System volume (tickets 082/101).
#
# RUN THIS ON THE M4, from the MAIN macOS (Full Security) — NOT from the
# m1n1-enrolled boot. It validates (1) the object is an approved B0 object by
# SHA-256, and (2) the target is EXACTLY the dedicated m1n1 System volume by its
# pinned APFS Volume UUID (not by name alone). Only then does it print — or, with
# --confirm-enroll, run — the exact `kmutil configure-boot` command. It can never
# target any other volume (e.g. Macintosh HD), and refuses any unlisted object.
#
# This guard performs no security-policy (bputil) change and no cold boot; those
# stay separate, maintainer-driven steps.
set -euo pipefail

# --- pinned identity of the dedicated System volume (maintainer-confirmed) ---
# /Volumes/m1n1 is the only boot volume (CJ, 2026-10-30). It carries either the
# DebugUSB rollback loader or a standalone object (5014, 5019); enrolling one
# replaces the other. /Volumes/wallace is not a boot volume: it was the old name
# of the exFAT `linux` partition, now /Volumes/linux, which holds the objects.
# The separate APFS `wallace` volume planned in 5014 is not the current setup.
# TARGET must still be named explicitly.
TARGET="${TARGET:-}"
case "$TARGET" in
    /Volumes/m1n1) EXPECT_UUID="00000000-0000-4000-8000-000000000008"; EXPECT_NAME="m1n1" ;;
    *) echo "GUARD FAIL: set TARGET=/Volumes/m1n1, the only boot volume (got: '$TARGET')" >&2; exit 1 ;;
esac

# --- approved objects (SHA-256 -> label). Anything else is refused. ---
#  3aabde2d… dual-mode GRAPHICAL (dwm, 10 s window) — ticket 163, the intended daily driver
#  59622e78… graphical, window-free               — ticket 161 fallback if the window misbehaves
#  f290833c… B0 milestone (Alpine, untethered)    — ticket 101 live-proven
#  46237ade… dual-mode (EARLY_PROXY_TIMEOUT=5) — conditionally reviewed preferred object
#  2371ee5d… pure auto-boot                    — ticket-100 live-proven fallback
#  1394c345… bare proxy-m1n1                    — ROLLBACK object (restores dev loop)
#
# 3aabde2d added 2026-07-26. It was NOT tethered-smoke-tested, because a window-carrying
# object's own 10 s window catches chainload.py's handshake. It is approved on different
# evidence: its payload region [0x10c000,end) is BYTE-IDENTICAL to 59622e78, which WAS
# live-proven as dwm with a working keyboard (both sha256
# 3b1ac51f69d1b5d9a102fe71b3bf953c3c3d9433dfe193e723ec679641e1a6c7), and the only differing
# bytes lie inside the m1n1 loader, which was itself live-proven both ways in ticket 140.
#  74e78ad8… same as 679fe133 but maxcpus=5 and a ttydc0 getty — 5 cores instead of 1.
#  Proven on the window-free twin c48080b9: shell reached, nproc 5, and all five CPUs
#  accumulating user AND system time in /proc/stat (so the scheduler really uses them),
#  with wlan0 + hci0 up and zero oops. maxcpus>=6 is blocked by a kernel fault in
#  unpack_to_rootfs, bisected 2026-07-29 — do not raise it past 5 yet. The getty means
#  this payload can finally be driven from the host over KIS instead of read at the panel.
#  679fe133… dual-mode WiFi/BT/PPP, no HIDF, v116 scan fix — ticket 187 (reviewed 2026-07-29).
#  Sol's 969ba852 with one member replaced: the kernel is rebuilt with
#  patches/t6040-brcmfmac-bss-info-v116.patch, without which brcmfmac discards every scan
#  result ("BSS info version 116 unsupported") and WiFi can associate with nothing. m1n1
#  prefix ee58fa40 (from PCIe source 04e8829c, BIT(4) reset fix + 10 s DTR window), DTB
#  0afb98ae (pwren-gpios + antenna-sku), initramfs 0ff9415f — the last two byte-identical to
#  sol's reviewed object. Contains NO apple/tpmtfw-j614s.bin, so it needs no ticket-126
#  firmware-upload exception. Strict verify PASS, 2158×16 KiB, both xz members PASS the
#  minilzlib harness.
#  6f7a54a5… daily driver v7.1 (2026-07-30): v7 + working reboot/poweroff. POWER_RESET_MACSMC
#  was =m (no module loader, no PSCI) so `reboot` hung after "Restarting system" — now builtin,
#  binary-asserted (macsmc-reboot in the packed member). Otherwise byte-identical intent to v7
#  (depth-16 CQ discriminator, same prefix/dtb/image). PREFER THIS over 76083c54.
#  76083c54… daily driver v7 (2026-07-30): v6 + the depth-16 CQ discriminator. v6 proved the
#  whole chain except sustained I/O (fw assert "CQ (Host I/O) DB error, head: 61" mid partition
#  scan at depth 64). t8132 max_queue_depth 64->16 (kernel 76da12a3): if the fw's IOCQ is just
#  smaller than 64 this WORKS outright (reduced parallelism); if wrap semantics are broken it
#  crashes faster (~head 13-15) and tells us so. m1n1 prefix/dtb/image identical to v6.
#  2abc4901… daily driver v6 (2026-07-30): the REAL ANS fix — quiesce in the m1n1 PREFIX. v5's
#  kernel-side cold-yank also failed (ANS never reached BOOT_STATUS_OK; dead-ctrl removal);
#  the only proven live-ANS adopter is m1n1's own RTKit (174, twice). New prefix 165cf405
#  (pcie-upstream 04e8829c + nvme-two-base 1f747e34 +
#  nvme_ensure_shutdown: on handoff without prior init, full init THEN shutdown, leaving ANS
#  stopped exactly as every Asahi m1n1 does; dualmode window10/payload-unmask/vli patches
#  applied, fb/early-proxy already committed on branch). Kernel+dtb+image identical to v5;
#  kernel keeps the clean-boot patch as belt. Binary asserts: t8132 driver + kernel fix in the
#  packed member, ensure-shutdown string in the prefix. Adds ~1-2 s to every boot (ANS
#  init+shutdown). Expect: m1n1 prints "ensure-shutdown: adopting live ANS", Linux then boots
#  ANS cold and cleanly -> /dev/nvme0n1 + /mnt/nvme (CJ's 128 GiB exFAT).
#  16a4c594… daily driver v5 (2026-07-30): the ANS-crash fix + local time + battery bar. v4's
#  first boot proved the driver+DT correct THROUGH identify/namespace-enumeration, then the ANS
#  FIRMWARE crashed: our loader never touches NVMe, so Linux inherited iBoot's LIVE ANS and the
#  driver's apple_rtkit_wake path adopted foreign RTKit state (every Asahi machine gets a
#  quiesced ANS from m1n1's nvme_shutdown; ours early-returns on !nvme_initialized). Kernel
#  patch t6040-nvme-apple-force-clean-ans-boot forces the stop + clean assert/reinit/boot path.
#  Both fixes binary-asserted in the packed kernel member. Image: localtime,
#  battery bar via macsmc-battery capacity/status read_file (charge_now absent), same
#  everything otherwise. Expect on boot: "ANS left running by boot stage; forcing clean reset"
#  then a clean rtkit boot, /dev/nvme0n1 + friends, and CJ's 128 GiB exFAT at /mnt/nvme.
#  53264755… daily driver v4 (2026-07-30): v3 done RIGHT + kbd backlight + L2C SError decode.
#  v3's kernel silently LACKED the nvme cherry-picks (stale container clone — kbuild now
#  fetch+reset+cleans, and packing verifies drivers by string-grep of the packed member:
#  't8132-nvme-ans2' asserted in THIS object's kernel gzip). Adds /sys/class/leds/kbd_backlight
#  (fpwm0 + pwm-leds, ADT-measured) and the L2C_ERR fault-address print on SError (needed by
#  the 126 HIDF live capture). Same image as v3 (099e1c72). First live nvme-apple probe on
#  T6040 happens on THIS object's first boot; dual-mode window + rollback is the net.
#  65f6fbe3… daily driver v3 (2026-07-30) — SUPERSEDED by 53264755: its kernel is missing the
#  nvme-apple t8132 driver entirely (build staleness); everything else works. Do not re-enroll.
#  layout (ad890806 + the two 26.x gates: no LINEAR_SQ/UNKNOWN_CTRL, no Set Features/NoQ
#  which crashes ANS), t6040 node re-verified against OUR ADT (irqs 1530-33+2583 = t6041's,
#  sart 0xc000). Every boot cycles CC.EN on the controller holding macOS — CJ requested this as
#  the daily storage path 2026-07-30. /mnt/nvme automounts only a CJ-created exFAT/FAT32
#  partition (Linux cannot mount APFS, so macOS volumes are untouchable by construction);
#  t6040-data-sync prefers it. ⚠ NOT chainload-verified (CJ on the machine): the nvme-apple
#  probe on T6040 is first-run — dual-mode window + rollback is the net. If it wedges at boot,
#  the window still opens BEFORE the kernel runs.
#  beb29334… daily driver v2 (2026-07-30): v1 + wall-clock RTC (SPMI abbey PMU rtc_offset@0x2100
#  + smc-rtc + HCTOSYS), i3status config (battery all / macsmc-ac / wlan0 / /data / local time),
#  PATH fix (t6040-* helpers visible in st + dmenu), WiFi auto-associate from CJ's wpa.conf
#  (derived hex PSK baked, ::once: so it cannot stall boot) + one-shot ntpd. ⚠ NOT yet
#  chainload-verified (CJ was using the machine): the SPMI controller at 0x509014000 is a new
#  Linux probe surface — verify one tethered boot before or accept the dual-mode/rollback net.
#  c1529d4c… THE DAILY DRIVER (2026-07-30): i3 + dwm fallback, cpufreq (P cores to 4.512 GHz
#  via the freq-mult-overflow patch), WiFi (19-BSS scan verified), BT, 7 GiB /data +
#  SD/USB automount, ttydc0 getty, maxcpus=5. NO HIDF (the live tpmtfw upload kills the
#  machine — A/B/A-bisected 2026-07-30, needs an attended panel-watch to diagnose; magicmouse
#  binds and fails -ENOENT harmlessly). Boot hang fixed: acm-console UDC bind moved out of
#  sequential sysinit. Exact payload combo live-verified by chainload same night: both
#  cpufreq policies + verified 4512000 transition, wlan0 scan 19 BSS, hci0, /data mounted,
#  Xorg+i3+i3bar running. Strict verify PASS, 2609×16 KiB, initramfs decodes to 99.5 MiB
#  in the minilzlib harness (kernel member is gzip — m1n1 payload.c native).
#  5931f9c3… macsmc dual-mode v3 (dwm + keyboard + battery/thermals SRAM-fixed) — 165
#  6a522d64… standalone NVMe i3 desktop (ticket 5014): window-free m1n1 bf4b2462, kernel
#  2234baad, DTB 6d2d3da6, initramfs 82a86064, maxcpus=1. Enrolled on m1n1 and running as
#  the daily root as of 2026-10-30; the known-good rollback for 5019.
#  28127903… onboard debug kernel (ticket 5019, boot approved as 5020 by CJ 2026-10-30):
#  5014 with only the kernel (41f9fdc3, kexec/ftrace/pstore) and DTB (1a49d19d, ramoops
#  node) changed. Built twice byte-identical, preflight OK, strict verify PASS; not yet booted.
#  Both have no proxy window: enrolling either removes the DebugUSB dev loop until
#  1394c345 is enrolled again.
#  Added 2026-10-31 after CJ approved tickets 5030, 5029 and 5021 ("I approve all tickets"):
#  b1b550f3… 5015b (ticket 5030): the 5019 object with only m1n1 changed (patches 0001-0005
#  and 0007: CTRR_C range, TrustCache and the SEP/coprocessor chain reserved, length-checked
#  ADT reads). gcc-built on the M4, so not byte-comparable to the Mac-built m1n1 bf4b2462.
#  Window-free, maxcpus=1. NOT 5015c (optional 0006), which has no approved boot ticket.
#  c0e5d515… 5028 (ticket 5029): the 5019 object with only the DTB changed (pms_fpwm0..4
#  disabled, DTB 5e7984f8).
#  02da5165… 5024 (ticket 5021): the 5019 object with nr_cpus=1 added to the bootargs.
#  Added 2026-11-01 (CJ: "allowlist the 5034 object"):
#  a58620df… 5034 bundle: m1n1 af537009 (5015b patch set, not 0006), kernel fcac49b5
#  (5019 flags + MTD_PHRAM/PROC_KCORE), DTB 5e7984f8 (pms_fpwm off), initramfs 895226c1
#  (/mnt/linux init), nr_cpus=1 maxcpus=1. Built twice identical on macOS, strict verify
#  PASS, preflight OK; not yet booted. Window-free.
#  Added 2026-11-02 (CJ approved all rig tickets, incl. 5047):
#  8166205b… bundle-1 (5047): 5034 + kernel 5dc28cd3 (idle=rwfi/wfe patch, nvme-fwabi +
#  drivers-7.4, PD stack with run-time write window, bind off at boot), DTB c98e66fe (5034 DT +
#  reviewed hpm2 block), initramfs 99ec0e00 (smptest hook, helpers at HEAD), nr_cpus=1 idle=rwfi.
#  16a6fade… bundle-1-smp: the same pieces with maxcpus=14 idle=rwfi; enroll only after the
#  bundle-1 kexec SMP trial passes. Both built twice identical on BUILDHOST (toolchain parity with the
#  Mac proven by rebuilding a58620df exactly), strict verify PASS, preflight OK. Window-free.
#  bundle-1 stays allowlisted: its chainload trial (opus, 2026-11-02) booted at maxcpus=1 idle=rwfi with
#  rwfi_lost 0, NVMe rw and Flush accepted. bundle-1-smp is NOT allowlisted: NO-GO (rwfi dies at
#  maxcpus>=2; WALLACE-M1 traced it to the FP save before FP is enabled, fixed by the CPACR guard).
#  Added 2026-11-02 (CJ: "allowlist both hashes"): bundle-1b-smp-wfe-hwmon (4c5cc814) and its
#  -wb twin (458e741e, adds wallace.writeback=1). Both: fpfix kernel a824742c, DTB 6c0b9b69 (read-only
#  SMC hwmon), initramfs 0f78abc9, m1n1 af537009, maxcpus=14 idle=wfe; built twice identical on BUILDHOST,
#  strict verify + preflight OK. No chainload trial. CJ's plan: build additive objects and enroll one
#  combined "all quick wins" object, not one feature at a time.
#  Added 2026-11-02 (CJ: bigger additive objects, enroll, roll back if something breaks): bundle-2b
#  (94a6b66b: hwmon + write-back flag + PMU SPMI/SMC RTC read-only DT, pmic@e read-only, ps_nub_spmi0 power
#  domain per the 305 v2 hang fix) and bundle-2c (4250ce16: 2b + PD fwnode kernel ceeaf406). First boot
#  attended (RTC time check vs date -u); rollback 71421ae0 (or hwmon-only 4c5cc814). Drop order: pmurtc, hwmon.
#  Added 2026-11-02 (CJ: "allowlist 2d"): bundle-2d (b0ddec30: 2c + T6040_SMC_INPUT=1, kernel 720d29dc,
#  DTB f0486539). CJ prefers to build a more complete object before the next enrollment.
#  Added 2026-11-02 (CJ: "allowlist 2g"): bundle-2g (0bc4de56) = 2f + keep-ANS v3 (holds the ANS/APCIE domains, never resets
#  after sleep) + DT apple,always-on on ps_ans/apcie_sys_st0/st1, kbd wake off by default. Built twice on the Mac
#  (REX-M1) and independently on BUILDHOST: byte-identical (Image 236a9ed1, DTB 6f88b2aa). Inert until an attended freeze.
#  Added 2026-11-03 22:51 CET (CJ: "allowlist 2g-rwfi, and future experiments for the next 10 hours"): bundle-2g-rwfi
#  (7a325c66) = 2g 0bc4de56 with only chosen.bootargs idle=wfe -> idle=rwfi (identity rebuild reproduced 0bc4de56). fpfix rwfi
#  passed the harness at n2/n14 and on the NVMe root at 14 CPUs (idle 4.53-4.76 W vs wfe 5.68 W). The standing grant for
#  experiment objects runs until 2026-11-04 08:51 CET; each such entry still needs its own trial and its own line here.
APPROVED_HASHES="\
5931f9c3d1f785f2a25cd40754fec1f38078efbc3ceaa952288c529bbc7527f8 macsmc-dualmode-dwm-v3-sramfix
3aabde2d4639639f5f0603d9eac9e3c05ee1f8b3c27c2aa53901e9a471b2efa8 dualmode-graphical-dwm
59622e78685961a322308643b03eae6db0dd3ee985b5674e0b3e6831d605a270 graphical-dwm-window-free
f290833c8a9dd7ea4086571b925e6b775c113dd3b4626a7ef2644ebc76fd03fd b0-milestone-alpine
46237ade7e314cd752e1482930e21b62319e1b0b707a0f23e86392701555f0c9 dual-mode-EARLY_PROXY_TIMEOUT
2371ee5dfbfab591397fc333e7da212fb7582bfb2eaddaa6438005f5bb41759b pure-autoboot-fallback
1394c34504345fff1403340070029a5feedf744b032af02cd22c936026a7e61b rollback-bare-proxy-m1n1
679fe1335876c14b51e30de8c615addf5e171b7f53f92eec8e489173a79f5d76 dualmode-wifi-bt-ppp-no-hidf-v116
74e78ad848af95c1fa26e8cf610ceedc801176adbc43413e674cb0075ecbb9e0 dualmode-everything-5core
c1529d4c8007e251606f14a86e6d307aad04b3472f2527c41f01b85c58072773 dwm-i3-everything-cpufreq-5core
beb293340965d53f1ed3a1f14cde748bd1326d8fa6f1f6f158dc3e39bd2cb6cc dwm-i3-v2-rtc-wifi-5core
65f6fbe339d6749f724fc763adafaefd0951374b7decbe755640b84c42d6bc1e dwm-i3-v3-nvme-rtc-5core
53264755c8b086292815a28143c801edc7e38e74dde9552fa88cdab4634ca930 dwm-i3-v4-nvme-kbl-5core
16a4c5946fa1e0ed9a3810ed6bc4aab5cc19a2daf21006523271f9290360fa83 dwm-i3-v5-ansfix-tz-5core
2abc49018f6a8186debef0f3852df694c16ea6fa9127683bc3950b8e4260237b dwm-i3-v6-ansquiesce-5core
76083c544712c0d406f923d2092a64eb1ea0c319e6a5abc568876d8cbaa466f6 dwm-i3-v7-nvme-depth16-5core
6f7a54a5ea44e18ddb803628cb7e450b89a0b2889f14dded6aa331b628eee556 dwm-i3-v71-depth16-reboot-5core
6a522d648cf8e48d03dbcc0fa5f29256b434f3a127eed9b9076e66c536abbd7c nvmedesk-standalone-5014
28127903fb83ad4a235eb887964b21122e2b20d2492b819dd9883264e652631c onboard-debug-5019
b1b550f30a89ef4e0c3511d43ce2cd36d7fba6b96ab52d81b38a2c9d7a866bc1 m1n1-reservation-5015b
c0e5d515395ad5c099d573b99b1e0ab91e16f9cca081893a4d3a67fc8eadcc71 pmsfpwm-disabled-5028
02da5165117d0c3a5b18e62a890ffc8ee7120ecb181ea3e2df5a32cfa0eb16a3 kexec-nrcpus-5024
a58620dfc32d7662fea6286784a55fe02ca5899eb95f45f15cc1d16cbf19b6b8 bundle-5034
8166205b1e506713dc84b5250d189e27fc8027a175309672e4338c56a58ebcca bundle-1-5047
4c5cc814d70cfd9589cfbcf7370ccb2088bc7d8afdeee33b601b4d6668152b2a bundle-1b-smp-wfe-hwmon-5032
458e741ea2caf1d888e1c2641dd3af400caf55482ff4b5250d771e7e7e643853 bundle-1b-smp-wfe-hwmon-wb-5032
94a6b66b62080ce564c826d749267055024910df0a38c91b055e715e8dd1ee06 bundle-2b-hwmon-wb-pmurtc-ro
4250ce16beb6091f495c6e9f1c2bd7bf0bb8f3d8e1d815ac1689b915f89f4099 bundle-2c-2b-plus-pd-fwnode
b0ddec30b69eb96a78f4f397e21184db6a82fff3dd56c9ed0285efd863ea8ee9 bundle-2d-2c-plus-smc-input
0bc4de56656d4e7b2ab21e52b7421559a35ca6b22a3580c3d1d8f61be8457838 bundle-2g-s2idle-v3-ans-always-on
7a325c663cd54e5213bcfb0698d12a74f4ef9292ed2dbd1dd3bd393287e65054 bundle-2g-rwfi-14cpu
790aa23f8613c4f3fdf059f9d94cabffe9a0a51682fcf1807d5602372da7bc71 wallace-7.3.0-w1-e9accf0e
99af69b52945f4b95b8d834c64130fc1745aabe634c61a635350f17835ba127b wallace-7.3.0-w2-67a6fea7"

# 790aa23f (2026-11-08): Wallace 7.3.0-w1 (e9accf0e), the first Wallace 7.3 (Aurora-derived) daily. Rig window 2015 PASS
# CJ approved enrollment conditional on the Image twin, which is met: the Mac clean .version=11 rebuild = 27888c9c byte for byte, and the
# BUILDHOST clean build = the Mac clean build ead2a0fd (evidence/logs/w73-image-twin-20261108/). Rollback: the proxy 1394c345.
# 99af69b5 (2026-11-08): Wallace 7.3.0-w2 (67a6fea7) = w1 + the pmp-gfx sleep claim (2019), Image c5af356a twinned
# Mac/BUILDHOST. 5076 PASS 2026-11-08 (8/8 s2idle cycles, evidence/logs/5076-w2-s2idle-20261108/). CJ (5076 approval):
# "After the run CJ re-enrolls w1 (or w2 if it passes)". Sleep targets stay masked on the root. Rollback: w1 790aa23f.
OBJ="${1:-}"
CONFIRM="${2:-}"
if [ -z "$OBJ" ]; then
    echo "usage: TARGET=/Volumes/m1n1 $0 <object.bin> [--confirm-enroll]" >&2
    echo "  validates identity + object hash, prints the exact kmutil command;" >&2
    echo "  add --confirm-enroll to actually run it." >&2
    exit 2
fi
[ -f "$OBJ" ] || { echo "GUARD FAIL: object not found: $OBJ" >&2; exit 1; }

# 1) object SHA-256 must be an approved object
sha=$(shasum -a 256 "$OBJ" | awk '{print $1}')
label=$(awk -v s="$sha" '$1==s{print $2}' <<<"$APPROVED_HASHES")
[ -n "$label" ] || echo "(allowlist checked: $TARGET)" >&2
[ -n "$label" ] || {
    echo "GUARD FAIL: object SHA-256 not approved:" >&2
    echo "  $sha" >&2
    echo "  ($OBJ) — refusing to enroll an unlisted object." >&2
    exit 1
}

# 2) target must be the exact pinned System volume, keyed on its APFS Volume UUID
info=$(diskutil info "$TARGET") || {
    echo "GUARD FAIL: 'diskutil info $TARGET' failed (is it mounted?)" >&2; exit 1; }
uuid=$(awk -F': *' '/Volume UUID/{print $2; exit}' <<<"$info" | tr -d '[:space:]')
name=$(awk -F': *' '/Volume Name/{print $2; exit}' <<<"$info" | sed 's/[[:space:]]*$//')
role=$(grep -iE 'Volume Role|APFS Role|Designated Role' <<<"$info" || true)
[ -n "$EXPECT_UUID" ] || {
    echo "GUARD FAIL: $TARGET has no pinned Volume UUID yet." >&2
    echo "  If this is the volume you just created for it, pin $uuid in this script." >&2
    exit 1; }
[ "$uuid" = "$EXPECT_UUID" ] || {
    echo "GUARD FAIL: Volume UUID mismatch — WRONG VOLUME." >&2
    echo "  got      $uuid" >&2
    echo "  expected $EXPECT_UUID" >&2
    exit 1; }
[ "$name" = "$EXPECT_NAME" ] || {
    echo "GUARD FAIL: Volume Name '$name' != '$EXPECT_NAME'" >&2; exit 1; }
grep -qi 'System' <<<"$role" || {
    echo "GUARD FAIL: target does not report an APFS System role: ${role:-<none>}" >&2; exit 1; }

echo "GUARD PASS"
echo "  object : $OBJ"
echo "  sha256 : $sha"
echo "  kind   : $label"
echo "  target : $TARGET  (UUID $uuid, name '$name', System)"
echo

# The exact enrollment command (raw m1n1 contract from ticket 080).
set -- kmutil configure-boot -c "$OBJ" --raw --entry-point 2048 --lowest-virtual-address 0 -v "$TARGET"
echo "Exact enroll command:"
# No sudo: enrollment happens in 1TR, where the shell is already root and sudo is not
# available at all (maintainer, 2026-07-26). Printing `sudo kmutil ...` sent someone to 1TR
# with a command that cannot run as written.
printf ' '; printf ' %q' "$@"; echo; echo

if [ "$CONFIRM" = "--confirm-enroll" ]; then
    echo ">>> --confirm-enroll set — running now <<<"
    exec "$@"
fi
echo "(validation only. Re-run with --confirm-enroll to execute, or run the command above.)"
