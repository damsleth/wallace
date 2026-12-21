#!/usr/bin/env bash
# Wallace kernel build on the Aurora 7.3 base, run INSIDE
# localhost/wallace-kbuild:trixie (LLVM=1, Rust). Our carries live as commits on that branch, so no patch
# flags here; this script owns the CONFIG profile and the Wallace DT overlay.
#
#   env: REF (required branch or sha), SRCREPO (default /home/user/code/linux),
#        BUILD_DIR (default /build/aurora-wallace), BINDGEN (Aurora's patched bindgen 0.73.2; REQUIRED:
#        stock bindgen fails the layout asserts, evidence/2026-11-02-t6040-aurora73-toolchain.md),
#        NPROC, KBUILD_BUILD_TIMESTAMP, ARTIFACT_SUFFIX, CONFIG_ONLY=1 (stop after the config asserts),
#        ONLY_DTB=<name> (build that board DT instead of the profile's set, plus MORE_DTBS).
#   mounts: $SRCREPO read-only at the same path, /out (artifacts; dts/aurora/*.dts copied from /out/dts-aurora),
#           /build.
set -euo pipefail
REF=${REF:?set REF to the source branch or commit}
SRCREPO=${SRCREPO:-/home/user/code/linux}
BUILD_DIR=${BUILD_DIR:-/build/aurora-wallace}
NPROC=${NPROC:-$(nproc)}
SUFFIX=${ARTIFACT_SUFFIX:-aurora}
export KBUILD_BUILD_USER=wallace KBUILD_BUILD_HOST=t6040-kbuild KBUILD_BUILD_VERSION=${KBUILD_BUILD_VERSION:-1}  # pin "#N" (default 1): reused dirs counted up (#12 in w1 790aa23f) and changed the Image
export KBUILD_BUILD_TIMESTAMP=${KBUILD_BUILD_TIMESTAMP:-2026-11-02T18:00:00+01:00}

sha=$(git -C "$SRCREPO" rev-parse "$REF")
# --no-tags: a v7.3 tag in the source repo changes setlocalversion and so the Image (the M1 tree has them, BUILDHOST not).
[ -d "$BUILD_DIR/.git" ] || git clone -q --shared --no-checkout --no-tags "$SRCREPO" "$BUILD_DIR"
# A build dir without alternates (e.g. the Mac's podman volume) lacks new commits: fetch the branches then.
git -C "$BUILD_DIR" cat-file -e "$sha^{commit}" 2>/dev/null ||
    git -C "$BUILD_DIR" fetch -q --no-tags "$SRCREPO" '+refs/heads/*:refs/remotes/src/*'
cd "$BUILD_DIR"
git -c advice.detachedHead=false checkout -q -f "$sha"
# -x: a reused build dir kept stale outputs and gave different Images on two hosts (2026-11-08); always build from scratch.
git clean -qfdx
echo "== Wallace Aurora build: $REF = $(git log --oneline -1)"

# The Wallace overlay files: profile DTs (*.dts) and their includes (*.dtsi, e.g. the profile-2 USB3 trims).
for f in /out/dts-aurora/*.dts /out/dts-aurora/*.dtsi; do if [ -e "$f" ]; then cp "$f" arch/arm64/boot/dts/apple/; fi; done

MK=(make ARCH=arm64 LLVM=1)
[ -n "${BINDGEN:-}" ] && MK+=(BINDGEN="$BINDGEN")

"${MK[@]}" -s defconfig asahi.config
# Built in (our images load no modules): the daily set on this base.
want_y="NVME_CORE BLK_DEV_NVME NVME_APPLE APPLE_SART APPLE_RTKIT_HELPER APPLE_DOCKCHANNEL HID_DOCKCHANNEL \
SERIAL_APPLE_DOCKCHANNEL SPMI_APPLE NVMEM_APPLE_SPMI RTC_DRV_MACSMC GPIO_MACSMC MACSMC_POWER SENSORS_MACSMC_HWMON \
INPUT_MACSMC_INPUT PINCTRL_APPLE_GPIO PWM_APPLE ARM_APPLE_SOC_CPUFREQ CPU_FREQ_GOV_POWERSAVE \
CFG80211 MAC80211 RFKILL BRCMUTIL BRCMFMAC BT BT_LE BT_HCIBCM4377 \
HID_APPLE HID_APPLE_MTP_HAPTIC HID_MAGICMOUSE HID_MULTITOUCH UHID INPUT_UINPUT MMC_SDHCI_PCI \
EXFAT_FS MSDOS_FS NLS_UTF8 FONTS FONT_TER16x32 PPP PPP_ASYNC \
PSTORE PSTORE_RAM PSTORE_CONSOLE MTD_PHRAM PROC_KCORE IKHEADERS KEXEC_FILE \
FTRACE FUNCTION_TRACER DYNAMIC_FTRACE KPROBES KPROBE_EVENTS DYNAMIC_DEBUG"
# Off in the first profile (safety: SMC/PMU writes, coprocessor bring-up, PD beyond Entry 1, GPU).
# APPLE_PMP must stay off here: m1n1 (af537009, 9febe9be) forces the pmp node to "okay" whatever the DT says.
# (Profiles gpu, dcp and daily turn it on deliberately.)
# APPLE_ADT_SYSFS off: its in-place seed write faults on secondaries (firmware read-only window over the ADT); see patches/wallace73-edge-adt-sysfs-seed-copy.patch
want_n="APPLE_ADT_SYSFS POWER_RESET_MACSMC RTC_DRV_APPLE_PMU TYPEC_SN201202X TYPEC_TPS6598X TYPEC_TPS6598X_DEBUG_COMMANDS \
DRM_ASAHI DRM_APPLE DRM_ADP DRM_ACCEL_ANE APPLE_AOP APPLE_SEP APPLE_PMP APPLE_PMP_THERMAL SENSORS_APPLE_PMP_J613 \
APPLE_PMC APPLE_CLPC APPLE_MCC SND_SOC_APPLE_AOP_AUDIO SND_SOC_APPLE_MCA SND_SOC_APPLE_MACAUDIO \
IIO_AOP_SENSOR_LAS IIO_AOP_SENSOR_ALS IIO_AOP_SENSOR_MOTION USB4 USB4_APPLE_SOC PHY_APPLE_ATC PHY_APPLE_DPTX \
VIDEO_APPLE_AVD VIDEO_APPLE_AVE VIDEO_APPLE_ISP VIDEO_APPLE_PRORES VIDEO_APPLE_JPEG"
# AURORA_PROFILE=3 (staging, compile-only until the attended AOP start): headphone jack via the AOP.
if [ "${AURORA_PROFILE:-1}" = 3 ]; then
    p3="SOUND SND SND_SOC APPLE_AOP SND_SOC_APPLE_AOP_AUDIO APPLE_ADMAC SND_SOC_CS42L84 SND_SOC_APPLE_MACAUDIO I2C_APPLE"
    want_y="$want_y $p3"
    # MACAUDIO selects SND_SOC_APPLE_MCA and the TAS2764/2770 amp codecs; harmless here: T6040 has no MCA node
    # (the AOP runs MCA) and the six amp nodes stay disabled.
    for s in $p3 SND_SOC_APPLE_MCA; do want_n=$(echo " $want_n " | sed "s/ $s / /g"); done
    DTB_NAME=t6040-j614s-wallace-p3
fi
# AURORA_PROFILE=daily (Wallace 7.3 daily, tickets 2009/2010): the gpu profile's GPU set
# (drm/asahi with the 26.5.2 row + fast-die caps, PMP, PMC/CLPC; CJ extended the PMP/PMC exception to this daily on
# 2026-11-08, evidence/2026-11-03-t6040-pmp-pmc-write-exception.md) + profile 3 (AOP jack) + the k2006 config set
# (Landlock for pacman 7, the iwd crypto, virtio-gpu for the QEMU copy; all built in since roots carry no modules)
# + CRASH_DUMP so the 5041 crash kernel can be loaded with kexec -p (5070). PMP_THERMAL, MCC, DCP and the PD driver
# stay off (sn201202x would also need bind=1).
# AURORA_PROFILE=daily-dcp (w3, ticket 5052): daily plus the dcp profile's display set. The
# internal DCP is adopted only if m1n1 publishes the T6041 handoff (needs the daily-sleep-dcp DTB's dcp aliases).
# AURORA_PROFILE=daily-dcp-isp (edge kernels): daily-dcp plus the ISP camera driver, built in.
# Inert until m1n1 enables the ISP node (a /chosen opt-in in the DT); the ANE stays off (no MLVNR).
case "${AURORA_PROFILE:-1}" in
    daily-dcp) AURORA_PROFILE=daily; DAILY_DCP=1 ;;
    daily-dcp-isp) AURORA_PROFILE=daily; DAILY_DCP=1; DAILY_ISP=1 ;;
esac
# The Aurora edge tag (aurora-edge-20261217 and later), recognised by its boot-lockdown symbol; absent on ce759008.
EDGE=0
grep -q '^config APPLE_AURORA_BOOT_SECURITY_LOCKDOWN' drivers/soc/apple/Kconfig 2>/dev/null && EDGE=1
if [ "${AURORA_PROFILE:-1}" = daily ]; then
    pg="RUST DRM_ASAHI APPLE_PMP APPLE_PMC APPLE_CLPC"
    p3="SOUND SND SND_SOC APPLE_AOP SND_SOC_APPLE_AOP_AUDIO APPLE_ADMAC SND_SOC_CS42L84 SND_SOC_APPLE_MACAUDIO I2C_APPLE"
    pd="SECURITY_LANDLOCK CRYPTO_USER_API CRYPTO_USER_API_HASH CRYPTO_USER_API_SKCIPHER KEY_DH_OPERATIONS CRYPTO_DH \
CRYPTO_HMAC CRYPTO_SHA1 CRYPTO_SHA512 CRYPTO_CBC CRYPTO_DES CRYPTO_MD4 CRYPTO_MD5 VIRTIO_DMA_SHARED_BUFFER DRM_VIRTIO_GPU \
CRASH_DUMP"
    want_y="$want_y $pg $p3 $pd"
    for s in $pg $p3 SND_SOC_APPLE_MCA; do want_n=$(echo " $want_n " | sed "s/ $s / /g"); done
    want_n="$want_n DRM_ASAHI_G15 DRM_ASAHI_G16"
    DTB_NAME=t6040-j614s-wallace-daily
    EXTRA_DTBS="t6040-j614s-wallace-daily-sleep t6040-j614s-wallace-daily-sleep-cpuidle t6040-j614s-wallace-daily-sleep-dcp t6040-j614s-wallace-daily-sleep-dcp-d408 t6040-j614s-wallace-daily-thermal"  # + the pmp-gfx sleep claim (2019); + &cpuidle (2022); + DCP aliases (w3); + D408 disp0 clock (5052); + thermal zones stage 1 (5064)
    EXTRA_DTBS="$EXTRA_DTBS ${MORE_DTBS:-}"  # base-specific profile DTs, e.g. t6040-j614s-wallace-daily-tip (7.3.3+ labels only)
    if [ "${DAILY_DCP:-0}" = 1 ]; then
        dd="DRM_APPLE TYPEC BACKLIGHT_CLASS_DEVICE APPLE_DISPLAY_GATE"
        want_y="$want_y $dd"
        for s in $dd; do want_n=$(echo " $want_n " | sed "s/ $s / /g"); done
        want_n="$want_n DRM_APPLE_AUDIO"  # DP/HDMI audio: off as in 6007 (no SND there); external processors stay off
        # edge: DRM_APPLE "depends on APPLE_SIO || !APPLE_SIO", so SIO=m caps it at m. The ce759008 build had
        # SIO=m (never loaded: roots carry no modules), so =n keeps its behaviour.
        [ "$EDGE" = 1 ] && want_n="$want_n APPLE_SIO"
    fi
    if [ "${DAILY_ISP:-0}" = 1 ]; then
        di="MEDIA_SUPPORT VIDEO_DEV VIDEO_APPLE_ISP"  # =y: roots load no modules
        want_y="$want_y $di"
        for s in $di; do want_n=$(echo " $want_n " | sed "s/ $s / /g"); done
        # With MEDIA_SUPPORT=y these menus would build DVB core and ten TV tuners in; only their modules go.
        want_n="$want_n MEDIA_ANALOG_TV_SUPPORT MEDIA_DIGITAL_TV_SUPPORT MEDIA_SDR_SUPPORT"
    fi
fi
# edge: the tag turns on SECURITY_LOCKDOWN_LSM (+ APPLE_AURORA_BOOT_SECURITY_LOCKDOWN), which selects MODULE_SIG: a fresh
# random signing key per clean build lands in the Image, so no two builds twin. The ce759008 build had neither, a lockdown would refuse
# kexec -p and debugfs, and our images load no modules.
[ "$EDGE" = 1 ] && want_n="$want_n SECURITY_LOCKDOWN_LSM MODULE_SIG"
# AURORA_PROFILE=gpu (attended GPU test only; 26.5.2 firmware row): profile 1
# plus drm/asahi and the PMP, PMC and CLPC it needs. MCC, PMP thermal and the J613 PMP sensors stay off. One Image,
# three DTBs, one step per boot: gpu-pmp (PMP only), gpu-pmc (+ PMC/CLPC), gpu (+ GPU and GFX mailbox).
# m1n1 forces pmp okay (above), so with APPLE_PMP=y the PMP starts in all three.
if [ "${AURORA_PROFILE:-1}" = gpu ]; then
    pg="RUST DRM_ASAHI APPLE_PMP APPLE_PMC APPLE_CLPC"
    want_y="$want_y $pg"
    for s in $pg; do want_n=$(echo " $want_n " | sed "s/ $s / /g"); done
    want_n="$want_n DRM_ASAHI_G15 DRM_ASAHI_G16"
    DTB_NAME=t6040-j614s-wallace-gpu
    EXTRA_DTBS="t6040-j614s-wallace-gpu-pmp t6040-j614s-wallace-gpu-pmc"
fi
# AURORA_PROFILE=dcp (attended display test only, 5043): the gpu profile
# plus the Apple display driver (DRM_APPLE, built in: TYPEC and BACKLIGHT_CLASS_DEVICE must be =y for that). The
# internal DCP is adopted from iBoot only if m1n1 publishes the T6041 handoff; Type-C port drivers stay off (want_n).
if [ "${AURORA_PROFILE:-1}" = dcp ]; then
    pg="RUST DRM_ASAHI APPLE_PMP APPLE_PMC APPLE_CLPC DRM_APPLE TYPEC BACKLIGHT_CLASS_DEVICE APPLE_DISPLAY_GATE"
    want_y="$want_y $pg"
    for s in $pg; do want_n=$(echo " $want_n " | sed "s/ $s / /g"); done
    want_n="$want_n DRM_ASAHI_G15 DRM_ASAHI_G16"
    DTB_NAME=t6040-j614s-wallace-dcp
fi
# edge: the daily DT chain fails on this base (fan-F0Ac renamed); build only the board DT named (+ MORE_DTBS).
[ -n "${ONLY_DTB:-}" ] && { DTB_NAME=$ONLY_DTB; EXTRA_DTBS="${MORE_DTBS:-}"; }
# Per-build additions from the environment (unset: nothing changes). WANT_Y_EXTRA adds =y symbols,
# WANT_M builds symbols as modules, WANT_N_EXTRA forces symbols off; a symbol named in the first two leaves want_n.
# KO lists the .ko files to build after the Image and copy to /out/modules-<suffix>/ (same vermagic as the Image).
# Never from the environment (hardware-safety deny list): these need a profile change and a review.
for s in ${WANT_Y_EXTRA:-} ${WANT_M:-}; do case "$s" in APPLE_PMP_THERMAL|APPLE_ADT_SYSFS|APPLE_SEP|TYPEC_TPS6598X_DEBUG_COMMANDS|SECURITY_LOCKDOWN_LSM|MODULE_SIG)
    echo "ERROR: $s may not be enabled through WANT_Y_EXTRA/WANT_M" >&2; exit 1 ;; esac; done
for s in ${WANT_Y_EXTRA:-} ${WANT_M:-}; do want_n=$(echo " $want_n " | sed "s/ $s / /g"); done
want_y="$want_y ${WANT_Y_EXTRA:-}"; want_n="$want_n ${WANT_N_EXTRA:-}"
for s in $want_y; do ./scripts/config --file .config -e "$s"; done
for s in ${WANT_M:-}; do ./scripts/config --file .config -m "$s"; done
# scripts/config uppercases names; FONT_TER16x32 has a lower-case x.
sed -i -e "/^# CONFIG_FONT_TER16x32 is not set/d" -e "/^CONFIG_FONT_TER16X32=/d" .config
echo CONFIG_FONT_TER16x32=y >> .config
for s in $want_n; do ./scripts/config --file .config -d "$s"; done
"${MK[@]}" -s olddefconfig
missing=""
for s in $want_y; do grep -q "^CONFIG_${s}=y$" .config || missing="$missing $s"; done
for s in ${WANT_M:-}; do grep -q "^CONFIG_${s}=m$" .config || missing="$missing $s(=m)"; done
leaked=""
for s in $want_n; do grep -qE "^CONFIG_${s}=(y|m)$" .config && leaked="$leaked $s"; done
echo "== profile: want_y missing:[${missing# }] want_n leaked:[${leaked# }]"
grep -E "^CONFIG_(RUST|ARM64_16K_PAGES|SERIAL_APPLE_DOCKCHANNEL|NVME_APPLE|DRM_ASAHI)=" .config || true
cp .config "/out/config-$SUFFIX"
[ -z "$leaked" ] || { echo "ERROR: forbidden symbols still enabled:$leaked" >&2; exit 1; }
[ "${CONFIG_ONLY:-0}" = 1 ] && { echo "== CONFIG_ONLY=1: stopping after the config asserts"; exit 0; }
[ -z "$missing" ] || { echo "ERROR: required symbols not =y:$missing" >&2; exit 1; }

extra=""
for d in ${EXTRA_DTBS:-}; do extra="$extra apple/$d.dtb"; done
"${MK[@]}" -j"$NPROC" Image "apple/${DTB_NAME:-t6040-j614s-wallace}.dtb" $extra
for d in ${EXTRA_DTBS:-}; do cp "arch/arm64/boot/dts/apple/$d.dtb" "/out/$d-$SUFFIX.dtb"; done
cp arch/arm64/boot/Image "/out/Image-$SUFFIX"
if [ -n "${KO:-}" ]; then
    "${MK[@]}" -j"$NPROC" $KO
    mkdir -p "/out/modules-$SUFFIX"; for k in $KO; do cp "$k" "/out/modules-$SUFFIX/"; done
    sha256sum "/out/modules-$SUFFIX"/*.ko
fi
cp System.map "/out/System.map-$SUFFIX"
cp "arch/arm64/boot/dts/apple/${DTB_NAME:-t6040-j614s-wallace}.dtb" "/out/${DTB_NAME:-t6040-j614s-wallace}-$SUFFIX.dtb"
strings arch/arm64/boot/Image | grep "Linux version" | sed -n 1p  # no grep -m1: SIGPIPE under pipefail
sha256sum "/out/Image-$SUFFIX" "/out/System.map-$SUFFIX" "/out/${DTB_NAME:-t6040-j614s-wallace}-$SUFFIX.dtb" "/out/config-$SUFFIX"
for d in ${EXTRA_DTBS:-}; do sha256sum "/out/$d-$SUFFIX.dtb"; done
