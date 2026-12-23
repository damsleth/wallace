#!/usr/bin/env bash
# Wallace kernel build on the Aurora 7.3 base, run INSIDE
# localhost/wallace-kbuild:trixie (LLVM=1, Rust). Our carries live as commits on that branch, so no patch
# flags here; this script owns the CONFIG profile and the Wallace DT overlay.
#
#   env: REF (required branch or sha), SRCREPO (default /home/user/code/linux),
#        BUILD_DIR (default /build/aurora-wallace), BINDGEN (Aurora's patched bindgen 0.73.2; REQUIRED:
#        stock bindgen fails the layout asserts),
#        NPROC, KBUILD_BUILD_TIMESTAMP, ARTIFACT_SUFFIX, CONFIG_ONLY=1 (stop after the config asserts),
#        ONLY_DTB=<name> (build that board DT instead of the profile's set, plus MORE_DTBS).
#        EXTRA_CONFIG, RELEASE_TAG, MODULES=1 (a distribution kernel with its module tree; see below).
#   mounts: $SRCREPO read-only at the same path, /out (artifacts; dts/aurora/*.dts copied from /out/dts-aurora),
#           /build.
set -euo pipefail
REF=${REF:?set REF to the source branch or commit}
SRCREPO=${SRCREPO:-/home/user/code/linux}
BUILD_DIR=${BUILD_DIR:-/build/aurora-wallace}
NPROC=${NPROC:-$(nproc)}
SUFFIX=${ARTIFACT_SUFFIX:-aurora}
export KBUILD_BUILD_USER=wallace KBUILD_BUILD_HOST=t6040-kbuild KBUILD_BUILD_VERSION=${KBUILD_BUILD_VERSION:-1}  # pin "#N" (default 1): reused dirs counted up and changed the Image
export KBUILD_BUILD_TIMESTAMP=${KBUILD_BUILD_TIMESTAMP:-2026-11-02T18:00:00+01:00}

sha=$(git -C "$SRCREPO" rev-parse "$REF")
# --no-tags: a v7.3 tag in the source repo changes setlocalversion and so the Image.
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

# EXTRA_CONFIG names config fragments of the tree (arch/arm64/configs/), merged before the profile, which keeps the last
# word.
"${MK[@]}" -s defconfig asahi.config ${EXTRA_CONFIG:-}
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
# APPLE_ADT_SYSFS off: its in-place seed write faults on secondaries (firmware read-only window over the ADT)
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
# AURORA_PROFILE=daily (Wallace 7.3 daily): the gpu profile's GPU set
# (drm/asahi with the 26.5.2 row + fast-die caps, PMP, PMC/CLPC) + profile 3 (AOP jack)
# + a few options for user space
# (Landlock for pacman 7, the iwd crypto, virtio-gpu for the QEMU copy; all built in since roots carry no modules)
# + CRASH_DUMP so a crash kernel can be loaded with kexec -p. PMP_THERMAL, MCC, DCP and the PD driver
# stay off (sn201202x would also need bind=1).
# AURORA_PROFILE=daily-dcp: daily plus the dcp profile's display set. The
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
    EXTRA_DTBS="t6040-j614s-wallace-daily-sleep t6040-j614s-wallace-daily-sleep-cpuidle t6040-j614s-wallace-daily-sleep-dcp t6040-j614s-wallace-daily-sleep-dcp-d408 t6040-j614s-wallace-daily-thermal"  # + the pmp-gfx sleep claim; + &cpuidle; + DCP aliases; + D408 disp0 clock; + thermal zones stage 1
    EXTRA_DTBS="$EXTRA_DTBS ${MORE_DTBS:-}"  # base-specific profile DTs, e.g. t6040-j614s-wallace-daily-tip (7.3.3+ labels only)
    if [ "${DAILY_DCP:-0}" = 1 ]; then
        dd="DRM_APPLE TYPEC BACKLIGHT_CLASS_DEVICE APPLE_DISPLAY_GATE"
        want_y="$want_y $dd"
        for s in $dd; do want_n=$(echo " $want_n " | sed "s/ $s / /g"); done
        want_n="$want_n DRM_APPLE_AUDIO"  # DP/HDMI audio: off as in the display test (no SND there); external processors stay off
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
# AURORA_PROFILE=dcp (attended display test only): the gpu profile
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
# WANT_M builds symbols as modules (also one the profile builds in), WANT_N_EXTRA forces symbols off; a symbol named in
# the first two leaves want_n.
# KO lists the .ko files to build after the Image and copy to /out/modules-<suffix>/ (same vermagic as the Image).
# Never from the environment (hardware-safety deny list): these need a profile change and a review.
for s in ${WANT_Y_EXTRA:-} ${WANT_M:-}; do case "$s" in APPLE_PMP_THERMAL|APPLE_ADT_SYSFS|APPLE_SEP|TYPEC_TPS6598X_DEBUG_COMMANDS|SECURITY_LOCKDOWN_LSM|MODULE_SIG|SPI_APPLE_QSPI|MTD_SPI_NOR_*)
    echo "ERROR: $s may not be enabled through WANT_Y_EXTRA/WANT_M" >&2; exit 1 ;; esac; done
# WALLACE_FULL=1 (the full kernel): every feature track on top of the distribution configuration. The
# only way to APPLE_ADT_SYSFS and APPLE_SEP, and each only with the change that makes it safe in the tree:
# - ADT_SYSFS: the seed is cleared in a private copy; the write in place faulted;
# - SEP: a module that refuses to load without wallace.sep= (WALLACE_SEP_GATE).
if [ "${WALLACE_FULL:-0}" = 1 ]; then
    [ "${AURORA_PROFILE:-}" = daily ] && [ "${DAILY_ISP:-0}" = 1 ] && [ -n "${EXTRA_CONFIG:-}" ] ||
        { echo "ERROR: WALLACE_FULL=1 goes on top of AURORA_PROFILE=daily-dcp-isp and EXTRA_CONFIG" >&2; exit 1; }
    grep -q 'copy = kvmemdup(mapping' drivers/soc/apple/adt-sysfs.c && grep -q 'apple_adt_clear_rng_seed(copy' drivers/soc/apple/adt-sysfs.c ||
        { echo "ERROR: adt-sysfs.c still clears the seed in place: no APPLE_ADT_SYSFS" >&2; exit 1; }
    sed -n '/^config APPLE_SEP$/,/^config /p' drivers/soc/apple/Kconfig | grep -q 'select WALLACE_SEP_GATE' ||
        { echo "ERROR: APPLE_SEP does not bring WALLACE_SEP_GATE: no APPLE_SEP" >&2; exit 1; }
    WANT_Y_EXTRA="${WANT_Y_EXTRA:-} WALLACE_ARM APPLE_ADT_SYSFS APPLE_SIO DRM_APPLE_AUDIO DRM_APPLE_DCP_T6030_AUDIO WALLACE_SEP_GATE \
PM_DEBUG RTC_DRV_APPLE_PMU ARM_APPLE_CPUIDLE DEBUG_FS DEVMEM"
    WANT_M="${WANT_M:-} USB4 USB4_APPLE_SOC APPLE_SEP SPI_APPLE"
fi
# WALLACE_IMAGE=1 (the kernel of the public image): small enough for the 64 MiB boot file, and every driver that Aurora has
# for this Mac. Still off: APPLE_PMP_THERMAL and TYPEC_TPS6598X_DEBUG_COMMANDS.
if [ "${WALLACE_IMAGE:-0}" = 1 ]; then
    WANT_Y_EXTRA="${WANT_Y_EXTRA:-} PM_DEBUG RTC_DRV_APPLE_PMU PHY_APPLE_T6040_USB2 MUX_APPLE_DPXBAR APPLE_SIO DRM_APPLE_AUDIO DRM_APPLE_DCP_T6030_AUDIO \
APPLE_ADT_SYSFS APPLE_MCC DRM_ACCEL EDAC"
    WANT_M="${WANT_M:-} TYPEC_SN201202X VIDEO_APPLE_AVD BT_HCIBCM4377 USB4 USB4_APPLE_SOC IKHEADERS \
APPLE_SEP SPI_APPLE SPI_APPLE_QSPI VIDEO_APPLE_ISP VIDEO_APPLE_AVE VIDEO_APPLE_JPEG VIDEO_APPLE_PRORES VIDEO_APPLE_SCALER DRM_ACCEL_ANE \
NFC NFC_NCI NFC_APPLE_STOCKHOLM APPLE_PIODMA PHY_APPLE_ATC TYPEC_DP_ALTMODE TYPEC_TBT_ALTMODE POWER_RESET_MACSMC SENSORS_APPLE_AON_PTD \
EDAC_APPLE_SOC CRYPTO_DEV_APPLE_SIO_AES APPLE_AOP_VOICETRIGGER IIO_AOP_SENSOR_LAS IIO_AOP_SENSOR_ALS IIO_AOP_SENSOR_MOTION \
IIO_AOP_SENSOR_DEVMOTION IIO_AOP_SENSOR_TEMP \
BRCMFMAC BRCMUTIL CFG80211 MAC80211 APPLE_AOP SND_SOC_APPLE_AOP_AUDIO"  # built in, Wi-Fi asks for its firmware before anything has fetched it, once
    WANT_N_EXTRA="${WANT_N_EXTRA:-} KALLSYMS_ALL ACPI"
fi
# With a module tree udev loads what matches: the boot-flash controller's driver stays out of those kernels.
[ -z "${EXTRA_CONFIG:-}" ] || want_n="$want_n SPI_APPLE_QSPI"
for s in ${WANT_Y_EXTRA:-} ${WANT_M:-}; do want_n=$(echo " $want_n " | sed "s/ $s / /g"); done
for s in ${WANT_M:-}; do want_y=$(echo " $want_y " | sed "s/ $s / /g"); done  # e.g. BT_HCIBCM4377, built in by the profile
want_y="$want_y ${WANT_Y_EXTRA:-}"; want_n="$want_n ${WANT_N_EXTRA:-}"
for s in $want_y; do ./scripts/config --file .config -e "$s"; done
for s in ${WANT_M:-}; do ./scripts/config --file .config -m "$s"; done
# scripts/config uppercases names; FONT_TER16x32 has a lower-case x.
sed -i -e "/^# CONFIG_FONT_TER16x32 is not set/d" -e "/^CONFIG_FONT_TER16X32=/d" .config
echo CONFIG_FONT_TER16x32=y >> .config
for s in $want_n; do ./scripts/config --file .config -d "$s"; done
"${MK[@]}" -s olddefconfig
# RELEASE_TAG=<name>: uname -r becomes 7.3.0-<name>-<hash of the final config>-g<commit>. The config names
# the compiler too, so two builds whose modules could differ never share a release, and vermagic refuses a wrong module
# (MODVERSIONS is off).
if [ -n "${RELEASE_TAG:-}" ]; then
    ./scripts/config --file .config --set-str LOCALVERSION "-$RELEASE_TAG-$(sha256sum < .config | cut -c1-8)"
    "${MK[@]}" -s olddefconfig
fi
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
    # With MODULES=1 from the full build: alone, a module that needs another module's symbols does not link.
    if [ "${MODULES:-0}" = 1 ]; then "${MK[@]}" -j"$NPROC" modules; else "${MK[@]}" -j"$NPROC" $KO; fi
    mkdir -p "/out/modules-$SUFFIX"; for k in $KO; do cp "$k" "/out/modules-$SUFFIX/"; done
    sha256sum "/out/modules-$SUFFIX"/*.ko
fi
# MODULES=1: every module of the config, installed with depmod data (stripped, compressed as configured),
# plus what out-of-tree module builds need, as one tarball for the kernel package.
if [ "${MODULES:-0}" = 1 ]; then
    rel=$("${MK[@]}" -s kernelrelease)
    "${MK[@]}" -j"$NPROC" modules
    # A driver that must never load by itself has no alias (sn201202x: it powers a port).
    # The image's kernel keeps the aliases: udev loads them there.
    for k in drivers/usb/typec/tipd/sn201202x.ko drivers/usb/dwc3/dwc3-apple.ko; do
        [ ! -e "$k" ] || ! modinfo -F alias "$k" | grep . || { echo "$k has device aliases, udev would load it" >&2; [ "${WALLACE_IMAGE:-0}" = 1 ] || exit 1; }
    done
    rm -rf ../modroot && mkdir ../modroot
    "${MK[@]}" -s INSTALL_MOD_PATH="$PWD/../modroot/usr" INSTALL_MOD_STRIP=1 modules_install
    rm -f "../modroot/usr/lib/modules/$rel/build"
    # The build tree for external modules, by the kernel's own packaging script.
    srctree=. SRCARCH=arm64 CC=clang HOSTCC=clang MAKE="${MK[*]}" KCONFIG_CONFIG=.config \
        ./scripts/package/install-extmod-build ../modroot/headers
    # Fixed order, owner and times: the same build gives the same tarball.
    tar -C ../modroot --sort=name --owner=0 --group=0 --numeric-owner --mtime="$KBUILD_BUILD_TIMESTAMP" -cf - usr headers |
        zstd -q -T0 -10 -f -o "/out/modroot-$SUFFIX.tar.zst"
    echo "$rel" > "/out/kernel.release-$SUFFIX"
    find ../modroot/usr -name '*.ko*' | wc -l | sed 's/^/== modules installed: /'
    sha256sum "/out/modroot-$SUFFIX.tar.zst"
fi
cp System.map "/out/System.map-$SUFFIX"
cp "arch/arm64/boot/dts/apple/${DTB_NAME:-t6040-j614s-wallace}.dtb" "/out/${DTB_NAME:-t6040-j614s-wallace}-$SUFFIX.dtb"
strings arch/arm64/boot/Image | grep "Linux version" | sed -n 1p  # no grep -m1: SIGPIPE under pipefail
sha256sum "/out/Image-$SUFFIX" "/out/System.map-$SUFFIX" "/out/${DTB_NAME:-t6040-j614s-wallace}-$SUFFIX.dtb" "/out/config-$SUFFIX"
for d in ${EXTRA_DTBS:-}; do sha256sum "/out/$d-$SUFFIX.dtb"; done
