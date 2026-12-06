#!/usr/bin/env bash
# Mechanical preflight for every T6040 image or boot object.
#
# WHY THIS EXISTS: the Norwegian keyboard layout has been forgotten three times,
# and a ten-day-stale $OUT/Image once produced an entire evening of false
# hardware diagnoses. A checklist someone has to remember to read fails the same
# way the memory it replaces fails. This runs the checks instead.
#
# Usage:
#   scripts/t6040-image-preflight.sh --kernel <Image> [--initramfs <cpio.gz>] \
#       [--object <raw-object.bin>] [--bootargs '<args>'] [--m1n1 <m1n1.bin>] \
#       [--stage2-loader | --proxy-payload] [--crash-kernel] [--dtb <board.dtb>]
#   scripts/t6040-image-preflight.sh --root <mounted root directory>
#
# --root (ticket 5051): a built root filesystem (Arch build guest, or a mounted root image).
# Checks the Norwegian layout at every layer the root ships: the console keymap, Xorg when
# Xorg is installed, and the Wayland compositor's own config when niri is installed.
#
# --crash-kernel (tickets 5026, 5041): the kernel is a T6040_CRASH_KERNEL=1 kdump kernel,
# which must NOT contain the coprocessor drivers the daily kernel must contain, and must
# contain the watchdog, ramoops and simpledrm.
#
# Exit 0 only if every applicable invariant holds. See docs/BUILD_RECIPE.md.
set -uo pipefail

KERNEL="" INITRAMFS="" OBJECT="" BOOTARGS="" M1N1="" DTB="" STAGE2_LOADER=0 PROXY_PAYLOAD=0 CRASH_KERNEL=0 ROOTDIR=""
while [ $# -gt 0 ]; do
    case "$1" in
        --kernel) KERNEL=$2; shift 2 ;;
        --initramfs) INITRAMFS=$2; shift 2 ;;
        --object) OBJECT=$2; shift 2 ;;
        --bootargs) BOOTARGS=$2; shift 2 ;;
        --m1n1) M1N1=$2; shift 2 ;;
        --dtb) DTB=$2; shift 2 ;;
        --stage2-loader) STAGE2_LOADER=1; shift ;;
        --proxy-payload) PROXY_PAYLOAD=1; shift ;;
        --crash-kernel) CRASH_KERNEL=1; shift ;;
        --root) ROOTDIR=$2; shift 2 ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
done

FAIL=0
pass() { printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
fail() { printf '  \033[31mFAIL\033[0m  %s\n' "$1"; FAIL=$((FAIL + 1)); }
warn() { printf '  \033[33mWARN\033[0m  %s\n' "$1"; }

if [ "$PROXY_PAYLOAD" -eq 1 ] && { [ -n "$OBJECT" ] || [ "$STAGE2_LOADER" -eq 1 ]; }; then
    fail "--proxy-payload is only for tethered split payloads, never enrolled objects"
fi

# --- kernel -----------------------------------------------------------------
if [ -n "$KERNEL" ]; then
    echo "kernel: $KERNEL"
    if [ ! -f "$KERNEL" ]; then
        fail "kernel file does not exist"
    else
        if [ "$CRASH_KERNEL" -eq 1 ]; then
            # A crash kernel finds every coprocessor in the dead kernel's session; a driver
            # that wakes one gets -ETIME at best (5021 B2). Absent means not built in.
            for sym in pcie-apple macsmc dockchannel-hid nvme-apple 'apple,t8103-dart'; do
                if [ "$(strings -a "$KERNEL" | grep -ci "$sym")" -eq 0 ]; then
                    pass "crash kernel has no $sym"
                else
                    fail "crash kernel contains '$sym' -- it would touch a coprocessor"
                fi
            done
            for sym in 'apple,wdt' ramoops simple-framebuffer; do
                if [ "$(strings -a "$KERNEL" | grep -c "$sym")" -gt 0 ]; then
                    pass "crash kernel contains $sym"
                else
                    fail "crash kernel contains NO '$sym' -- watchdog, record or screen missing"
                fi
            done
        else
            # A whole missing subsystem means the wrong kernel, not broken hardware.
            for sym in pcie-apple macsmc dockchannel-hid; do
                if [ "$(strings -a "$KERNEL" | grep -ci "$sym")" -gt 0 ]; then
                    pass "kernel contains $sym"
                else
                    fail "kernel contains NO '$sym' -- wrong or stale kernel"
                fi
            done
        fi
        # Control string: proves the grep pipeline works, so a 0 above is real.
        if [ "$(strings -a "$KERNEL" | grep -c 'Linux version')" -gt 0 ]; then
            pass "kernel version string readable: $(strings -a "$KERNEL" |
                grep -m1 'Linux version' | cut -c1-58)"
        else
            fail "cannot read a version string -- strings/grep unreliable here"
        fi
        # UTS consistency (REX, 2026-11-08): every UTS_VERSION copy ("#N SMP ...") must carry the same #N. Without a pinned
        # KBUILD_BUILD_VERSION a 7.3 build mixes "#" (two sites) with the .version counter "#N" (two sites); in a reused tree
        # the counter drifts (w1 27888c9c: "#"+"#12"), which makes exact twins depend on build history. Pin it.
        uts=$(strings -a "$KERNEL" | grep -oE '#[0-9]* SMP' | sort -u)
        n=$(printf '%s\n' "$uts" | grep -c 'SMP')
        if [ "$n" -eq 1 ]; then
            case "$uts" in
                "# SMP") warn "UTS version has no build number (KBUILD_BUILD_VERSION unset?): '$uts'" ;;
                *) pass "UTS version strings consistent: '$uts'" ;;
            esac
        elif [ "$n" -eq 0 ]; then
            warn "no UTS version string ('#N SMP') found"
        else
            fail "UTS version strings disagree ($(printf '%s' "$uts" | tr '\n' ',')) -- KBUILD_BUILD_VERSION not pinned; rebuild with it set"
        fi
    fi
fi

# --- initramfs --------------------------------------------------------------
if [ -n "$INITRAMFS" ]; then
    echo "initramfs: $INITRAMFS"
    if [ ! -f "$INITRAMFS" ]; then
        fail "initramfs file does not exist"
    else
        LIST=$(gzip -dc "$INITRAMFS" 2>/dev/null | cpio -it 2>/dev/null)
        member() { printf '%s\n' "$LIST" | grep -x "./$1" >/dev/null; }  # not -q: an early grep exit SIGPIPEs printf, and pipefail turns that into a false FAIL

        # MANDATORY: Norwegian console keymap (AGENTS.md non-negotiable).
        if member etc/wallace-no.bmap; then
            pass "Norwegian keymap present (etc/wallace-no.bmap)"
        else
            fail "NO Norwegian keymap -- every image must ship one"
        fi
        # And init must actually load it; shipping it unused is the same bug.
        # Extract ./init and grep THAT, not the whole archive: a whole-archive
        # match is a false positive on Alpine's stock /etc/conf.d/loadkmap and
        # on the busybox binary's own applet-name table, so an image whose init
        # never loads the keymap still passed (found 2026-08-04 reviewing the
        # OBEX image, which shipped no keymap at all yet "passed" this line).
        # bsdtar, not `cpio --to-stdout`: macOS ships bsdcpio, whose
        # --to-stdout silently yields nothing here. bsdtar -xOf - is the
        # extraction pattern already proven elsewhere in this repo.
        # Without bsdtar (Linux hosts, the on-device bookworm chroot) use GNU
        # cpio, whose --to-stdout works; only macOS bsdcpio's is broken.
        if command -v bsdtar >/dev/null 2>&1; then
            INIT_TXT=$(gzip -dc "$INITRAMFS" 2>/dev/null | \
                bsdtar -xOf - ./init 2>/dev/null || true)
        else
            INIT_TXT=$(gzip -dc "$INITRAMFS" 2>/dev/null | \
                cpio -i --quiet --to-stdout ./init 2>/dev/null || true)
        fi
        if [ "$(printf '%s' "$INIT_TXT" | grep -ac 'loadkmap')" -gt 0 ]; then
            pass "init loads the keymap (loadkmap call in ./init)"
        else
            fail "keymap is never loaded -- no loadkmap call in ./init"
        fi

        for m in init bin/busybox; do
            if member "$m"; then pass "member $m"; else fail "missing member $m"; fi
        done
        # exfatprogs installs to /usr/sbin; the sdroot-fsck image has it there,
        # so checking only ./sbin/fsck.exfat warned on an image that does ship
        # the tool (observed 2026-08-04 on the ticket-215 repair image).
        if member sbin/fsck.exfat || member usr/sbin/fsck.exfat; then
            pass "member fsck.exfat (SD repair available)"
        else
            warn "no fsck.exfat -- a dirty SD64 cannot be repaired in place"
        fi
        for m in lib/firmware/brcm/brcmfmac4388c0-pcie.apple,mriya-WLMT-u.bin \
                 lib/firmware/brcm/brcmbt4388c2-apple,mriya-u.bin; do
            if member "$m"; then
                pass "firmware $(basename "$m")"
            else
                warn "missing $(basename "$m") -- WiFi/BT probe before switch_root"
            fi
        done
    fi
fi

# --- root filesystem --------------------------------------------------------
if [ -n "$ROOTDIR" ]; then
    echo "root: $ROOTDIR"
    if [ ! -d "$ROOTDIR/etc" ]; then
        fail "root directory has no etc/"
    else
        # Console: systemd roots name the map in vconsole.conf, OpenRC roots in conf.d/keymaps.
        km=""
        [ -f "$ROOTDIR/etc/vconsole.conf" ] && km=$(sed -n 's/^KEYMAP=//p' "$ROOTDIR/etc/vconsole.conf" | tr -d '"' | tail -1)
        [ -z "$km" ] && [ -f "$ROOTDIR/etc/conf.d/keymaps" ] &&
            km=$(sed -n 's/^keymap="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$ROOTDIR/etc/conf.d/keymaps" | tail -1)
        case "$km" in
            # find fails on the search dirs a root lacks; pipefail must not turn that into a FAIL.
            no*|*/no*) if { find "$ROOTDIR/usr/share/kbd" "$ROOTDIR/usr/share/bkeymaps" "$ROOTDIR/etc/keymap" \
                            -name "$(basename "$km")*" 2>/dev/null || true; } | grep . >/dev/null; then
                           pass "console keymap $km (map file present)"
                       else
                           fail "console keymap $km is named but no map file for it is in the root"
                       fi ;;
            "") fail "no console keymap (etc/vconsole.conf KEYMAP= or etc/conf.d/keymaps)" ;;
            *) fail "console keymap is '$km', not Norwegian" ;;
        esac
        # Xorg: only when the root ships an X server.
        if [ -e "$ROOTDIR/usr/bin/Xorg" ] || [ -e "$ROOTDIR/usr/lib/Xorg" ]; then
            if grep -h -i 'XkbLayout' "$ROOTDIR"/etc/X11/xorg.conf.d/*.conf 2>/dev/null | grep '"no"' >/dev/null; then
                pass "Xorg: XkbLayout \"no\" in etc/X11/xorg.conf.d"
            else
                fail "Xorg is installed but no xorg.conf.d file sets XkbLayout \"no\""
            fi
        fi
        # niri: the compositor sets the layout itself and ignores xorg.conf.d.
        if [ -e "$ROOTDIR/usr/bin/niri" ]; then
            nc="$ROOTDIR/etc/niri/config.kdl"
            if [ ! -f "$nc" ]; then
                fail "niri is installed but etc/niri/config.kdl is missing (niri would write a US default)"
            elif sed 's://.*$::' "$nc" | tr -d '\n' | grep -E 'xkb[[:space:]]*\{[^}]*layout[[:space:]]+"no"' >/dev/null; then
                pass "niri: xkb layout \"no\" in etc/niri/config.kdl"
            else
                fail "niri is installed but etc/niri/config.kdl sets no xkb layout \"no\""
            fi
            if [ -f "$ROOTDIR/root/.config/niri/config.kdl" ]; then
                warn "root/.config/niri/config.kdl overrides etc/niri/config.kdl; check its layout"
            fi
        fi
    fi
fi

# --- bootargs ---------------------------------------------------------------
if [ -n "$BOOTARGS" ]; then
    echo "bootargs: $BOOTARGS"
    # Every console= receives printk, but the LAST becomes /dev/console, which is
    # what init's shell reads. With ttydc0 last the panel shows a shell that
    # ignores the keyboard.
    LASTCON=$(printf '%s\n' "$BOOTARGS" | tr ' ' '\n' | grep '^console=' | tail -1)
    case "$LASTCON" in
        console=tty0) pass "last console is tty0 (panel keeps /dev/console)" ;;
        "") fail "no console= at all" ;;
        *) fail "last console is '$LASTCON'; put console=tty0 last or the keyboard is dead" ;;
    esac
    case "$BOOTARGS" in
        *console=ttydc0*) pass "ttydc0 present (serial logging works)" ;;
        *console=ttyDC0*) pass "ttyDC0 present (serial logging works; Aurora 7.3 base name)" ;;
        *) warn "no console=ttydc0/ttyDC0 -- no serial log for this boot" ;;
    esac
    # maxcpus: parse the exact value (a glob like *maxcpus=1* also matches 14).
    # More than one core is safe only when the m1n1 reserves the TrustCache and
    # CTRR C (variant B, 5015 step 4); otherwise ticket 205 faults a secondary.
    MAXCPUS=$(printf '%s\n' "$BOOTARGS" | tr ' ' '\n' | sed -n 's/^maxcpus=//p' | tail -1)
    SMP_SRC="${OBJECT:-$M1N1}"
    case "$MAXCPUS" in
        "") fail "no maxcpus= -- an m1n1 without the 5015 reservation faults secondaries (205)" ;;
        1) pass "maxcpus=1" ;;
        *[!0-9]*) fail "maxcpus='$MAXCPUS' is not a number" ;;
        *)
            if [ -z "$SMP_SRC" ] || [ ! -f "$SMP_SRC" ]; then
                warn "maxcpus=$MAXCPUS: pass --m1n1 or --object so the 5015 reservation can be checked"
            elif [ "$(strings -a "$SMP_SRC" | grep -c 'SMP-RO CTRR area')" -ge 1 ] &&
                 [ "$(strings -a "$SMP_SRC" | grep -cx 'TrustCache')" -ge 1 ]; then
                pass "maxcpus=$MAXCPUS with an m1n1 that reserves CTRR C and the TrustCache (5015 variant B)"
            else
                fail "maxcpus=$MAXCPUS but the m1n1 lacks the CTRR C/TrustCache reservation -- fault 205"
            fi ;;
    esac
    # Default WFI idle on a secondary kills the boot before the console (5015
    # step 4: 14/14 dead at maxcpus 2/6/14, with and without SIQ_CFG=0); the boot
    # CPU alone survives it (maxcpus=1 clean), so only multi-core needs idle=nop.
    case " $BOOTARGS " in
        *" idle=nop "*|*" idle=poll "*|*" nohlt "*) pass "WFI idle avoided (idle=nop/idle=poll/nohlt)" ;;
        # 5039: needs a T6040_IDLE_WFE=1 kernel; any other kernel ignores idle=rwfi/wfe and WFI-hangs at maxcpus>1.
        *" idle=rwfi "*|*" idle=rwfie "*|*" idle=wfe "*) warn "idle=rwfi/rwfie/wfe (5039): safe only on a T6040_IDLE_WFE=1 (-idlewfe; rwfie also -rwfiesb) kernel; not daily-proven" ;;
        *) if [ -n "$MAXCPUS" ] && [ "$MAXCPUS" != 1 ] && [ -n "$KERNEL" ] && [ -f "$KERNEL" ] &&
                 [ "$(strings -a "$KERNEL" | grep -c 'Apple: preserving registers across WFI')" -ge 1 ]; then
               # Aurora 7.3 base: the default WFI idle saves GPRs and drops FP ownership on M4+ (arch/arm64/kernel/idle.c
               # apple_wfi_quirk_init / apple_cpu_wfi), which addresses the 5015 register loss. Inferred from source only.
               warn "maxcpus=$MAXCPUS with default WFI on an Aurora kernel (M4 register-saving WFI): NOT rig-proven -- attended chainload before any enrollment"
           elif [ -n "$MAXCPUS" ] && [ "$MAXCPUS" != 1 ]; then
               fail "maxcpus=$MAXCPUS without idle=nop -- WFI idle on a secondary hangs the boot"
           else
               warn "no idle=nop -- default idle at maxcpus=1 is clean on the harness but not daily-proven"
           fi ;;
    esac
fi

# --- m1n1 -------------------------------------------------------------------
if [ -n "$M1N1" ]; then
    echo "m1n1: $M1N1"
    [ -f "$M1N1" ] || fail "m1n1 file does not exist"
    if [ "$(strings -a "$M1N1" | grep -cE 'Vectoring to next stage|Boot policy: sip0|m1n1')" -eq 0 ]; then
        warn "control string absent; window check below may be meaningless"
    fi
    if [ "$(strings -a "$M1N1" | grep -c 'Waiting for proxy connection')" -eq 0 ]; then
        pass "window-free m1n1 (boots straight through)"
    elif [ "$PROXY_PAYLOAD" -eq 1 ]; then
        pass "proxy-enabled m1n1 for tethered split payload (not an enrolled object)"
    elif [ "$STAGE2_LOADER" -eq 1 ]; then
        pass "stage-2 loader has the reviewed permanent proxy escape window"
    else
        warn "this m1n1 waits for a proxy -- correct for a rollback object only"
    fi
    if [ "$STAGE2_LOADER" -eq 1 ]; then
        for marker in 'stage2: consumed one-shot no-media proxy cookie' \
                      'stage2: exact gP19 endpoint power enabled'; do
            if [ "$(strings -a "$M1N1" | grep -Fc "$marker")" -eq 1 ]; then
                pass "stage-2 marker: $marker"
            else
                fail "missing unique stage-2 marker: $marker"
            fi
        done
    fi
fi

# --- object -----------------------------------------------------------------
if [ -n "$OBJECT" ]; then
    echo "object: $OBJECT"
    if [ ! -f "$OBJECT" ]; then
        fail "object file does not exist"
    else
        SZ=$(command ls -l "$OBJECT" | awk '{print $5}')
        if [ $((SZ % 16384)) -eq 0 ]; then
            pass "16 KiB aligned ($((SZ / 16384)) pages, $SZ bytes)"
        else
            fail "NOT 16 KiB aligned ($SZ bytes) -- iBoot will never run it"
        fi

        # Check what the object ACTUALLY CONTAINS, not a file sitting next to it.
        # Checking a standalone initramfs proves nothing about the object: the two
        # can diverge, and member offsets/sizes shift whenever a member changes
        # size, so cached offsets from a previous build are wrong.
        EMBEDDED=$(python3 - "$OBJECT" <<'PY'
import gzip, subprocess, sys
blob = open(sys.argv[1], 'rb').read()
pos, found = 0, False
while True:
    pos = blob.find(b'\x1f\x8b\x08', pos)
    if pos < 0:
        break
    try:
        raw = gzip.decompress(blob[pos:])          # trailing garbage is tolerated
    except Exception:
        try:
            d = gzip.zlib.decompressobj(gzip.zlib.MAX_WBITS | 16)
            raw = d.decompress(blob[pos:])
        except Exception:
            pos += 1
            continue
    # Require the newc magic at offset 0. A false gzip magic inside another
    # member can decompress to something that merely CONTAINS "TRAILER!!!",
    # which cpio then cannot parse -- that produced an empty listing and a
    # confident set of false failures.
    if not raw.startswith(b'070701'):
        pos += 1
        continue
    names = set(subprocess.run(['cpio', '-t'], input=raw,
                               capture_output=True).stdout.decode(errors='replace').split())
    for want in ('./init', './bin/busybox', './etc/wallace-no.bmap', './sbin/fsck.exfat'):
        print(f'{"OK" if want in names else "NO"} {want}')
    print(f'{"OK" if b"loadkmap" in raw else "NO"} loadkmap-call-in-init')
    found = True
    break
if not found:
    print('NOFIND embedded-initramfs')
PY
)
        while read -r verdict what; do
            case "$verdict" in
                OK) pass "object embeds $what" ;;
                NO) if [ "$what" = "./sbin/fsck.exfat" ]; then
                        warn "object does NOT embed $what (no in-place SD repair)"
                    else
                        fail "object does NOT embed $what"
                    fi ;;
                NOFIND) if [ "$STAGE2_LOADER" -eq 1 ]; then
                            pass "stage-2 loader intentionally has no embedded initramfs"
                        else
                            warn "could not locate an embedded initramfs to inspect"
                        fi ;;
            esac
        done <<EOF
$EMBEDDED
EOF
    fi
fi

# DTB/kernel pairing (REX, 2026-11-08, ticket 2019): `apple,sleep-retained` on a pmp-report entry is honoured only by a kernel
# carrying the pmp-report sleep-retained change; an older kernel silently ignores
# it and the GPU's PMP request drops in s2idle. Require that change's log format string in the Image whenever the DTB uses it.
if [ -n "$DTB" ]; then
    echo "dtb: $DTB"
    if [ ! -f "$DTB" ]; then
        fail "dtb file does not exist"
    elif ! command -v dtc >/dev/null 2>&1; then
        warn "dtc not found: pmp-report sleep-retained pairing not checked"
    else
        sr=$(dtc -q -I dtb -O dts "$DTB" 2>/dev/null | python3 -c '
import sys, re
path = []; hits = 0
for line in sys.stdin:
    t = line.strip()
    m = re.match(r"^(?:[\w,.-]+:\s*)?([\w,.@-]+|/)\s*\{", t)
    if m:
        path.append(m.group(1)); continue
    if t.startswith("};"):
        path and path.pop(); continue
    if t.startswith("apple,sleep-retained") and any("pmp-report" in p or p.startswith("report@") for p in path):
        hits += 1
print(hits)')
        if [ "${sr:-0}" -eq 0 ]; then
            pass "no pmp-report sleep-retained entries in the DTB (no kernel pairing needed)"
        elif [ -z "$KERNEL" ] || [ ! -f "$KERNEL" ]; then
            fail "DTB has $sr pmp-report sleep-retained entr(y/ies) but no --kernel to check the pairing"
        elif grep -aqF 'pmp-report: %s kept on for system sleep' "$KERNEL"; then  # not strings|grep -q: pipefail + SIGPIPE gave a false FAIL
            pass "DTB pmp-report sleep-retained ($sr) paired with a kernel that honours it (67a6fea7 marker)"
        else
            fail "DTB has pmp-report sleep-retained ($sr) but the kernel lacks the 67a6fea7 marker -- it would be silently ignored"
        fi
        # Thermal cooling maps (5064): only CPU (cpufreq) cooling devices. A fan, GPU or pmc-dcs device would mean an SMC
        # or PMC write outside the allowlist/exceptions when the zone throttles.
        nc=$(dtc -q -I dtb -O dts "$DTB" 2>/dev/null | python3 -c '
import sys, re
path = []; ph = {}; refs = []
for line in sys.stdin:
    t = line.strip()
    m = re.match(r"^(?:[\w,.-]+:\s*)?([\w,.@-]+|/)\s*\{", t)
    if m:
        path.append(m.group(1)); continue
    if t.startswith("};"):
        path and path.pop(); continue
    m = re.match(r"phandle = <(0x[0-9a-f]+)>;", t)
    if m:
        ph[int(m.group(1), 16)] = "/".join(path)
    if t.startswith("cooling-device ="):
        refs += [int(c, 16) for c in re.findall(r"<(0x[0-9a-f]+) ", t)]
bad = sorted({ph.get(r, "?") for r in refs if not re.search(r"/cpu@", ph.get(r, "?"))})
print(" ".join(bad) if bad else "")')
        if [ -n "$nc" ]; then
            fail "DTB thermal cooling maps name non-CPU cooling devices: $nc"
        else
            pass "DTB thermal cooling maps (if any) name only CPU cooling devices"
        fi
    fi
fi

echo
if [ "$FAIL" -eq 0 ]; then
    echo "preflight: OK"
    exit 0
fi
echo "preflight: $FAIL FAILURE(S) -- do not enroll or boot this"
exit 1
