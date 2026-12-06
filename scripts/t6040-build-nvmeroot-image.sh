#!/usr/bin/env bash
# Build the ticket-5005 NVMe daily root image on the host: the pinned Alpine
# dwm/i3 desktop root (initramfs-alpine-dwm-i3-v5) with a persistent-root
# OpenRC profile and the Norwegian layout, as a 16 GiB ext4 (UUID 00000001)
# compressed with xz for the one-shot installer. Never opens a block device.
# SD64 (the original clone source) is unavailable (CJ, 2026-10-25).
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=${OUT:-$HOME/code/linux-build-out}
BASE=${BASE:-$OUT/initramfs-alpine-dwm-i3-v5.cpio.xz}
BASE_SHA256=25d4b110038a13eaea7ffe0019df6728c4b996d2f0ea12458fe391cecf7347ee
# Keyboard (CJ, 2026-11-05): Norwegian Macintosh at every layer of the root, matching the
# MacBook's key legends. X uses xkb no(mac) with lv3:alt_switch (both Option keys act as
# macOS Option/AltGr); the console map is Alpine's own no-mac.bmap from kbd-bkeymaps in the
# base root, which is generated from the same xkb variant.
XKB_ARGS="-layout no -variant mac -option '' -option lv3:alt_switch"
# 5022: packages added live on the 2026-10-30 standalone root, pinned to the
# versions that ran there. NO_EXTRA_APKS=1 skips them (offline rebuild).
# spice-vdagent: QEMU VM clipboard (2026-11-05), started only under the VM gate below.
EXTRA_APKS=${EXTRA_APKS-"chrony=4.8-r7 openssh-server=10.3_p1-r1 jq=1.8.2-r0 perl=5.42.2-r1 kexec-tools=2.0.32-r2 spice-vdagent=0.23.0-r1"}
[ "${NO_EXTRA_APKS:-0}" = 1 ] && EXTRA_APKS=""
# Root sshd is key-only and enabled only when a public key is given.
AUTHORIZED_KEYS=${AUTHORIZED_KEYS:-}
DEST=${DEST:?set DEST to the output directory}
ROOT_UUID=00000000-0000-4000-8000-000000000001
ROOT_BYTES=17179869184
[ ! -e "$DEST" ] || { echo "refusing to overwrite $DEST" >&2; exit 1; }
printf '%s  %s\n' "$BASE_SHA256" "$BASE" | shasum -a 256 -c -
mkdir -p "$DEST"
cp "$BASE" "$DEST/base.cpio.xz"
cp "$ROOT/scripts/t6040-usb-root-keymap.initd" "$DEST/t6040-keymap.initd"
cp "$ROOT/scripts/t6040-crash-kernel.start" "$DEST/wallace-crash.start"
cp "$ROOT/scripts/t6040-m1n1-log.start" "$DEST/wallace-m1n1-log.start"
cp "$ROOT/scripts/t6040-vm.initd" "$DEST/wallace-vm.initd"
if [ -n "$AUTHORIZED_KEYS" ]; then cp "$AUTHORIZED_KEYS" "$DEST/authorized_keys"; fi
D=$(cd "$DEST" && pwd -P)

# The container script goes through a file: podman machine ssh joins its
# arguments, so an inline sh -c script would run partly on the VM.
cat >"$DEST/build.sh" <<EOS
set -eu
ROOT_BYTES=$ROOT_BYTES
ROOT_UUID=$ROOT_UUID
EXTRA_APKS="$EXTRA_APKS"
XKB_ARGS="$XKB_ARGS"
EOS
cat >>"$DEST/build.sh" <<'EOS'
    apk add -q e2fsprogs e2fsprogs-extra xz cpio >/dev/null
    W=/var/tmp/nvmeroot; rm -rf $W; mkdir -p $W/r
    cd $W/r && xz -dc /d/base.cpio.xz | cpio -idm --quiet 2>/dev/null
    [ "$(cat etc/alpine-release)" = 3.24.0 ] && [ -x sbin/openrc ] && [ -x usr/libexec/Xorg ]
    rm -f init etc/machine-id
    # The RAM-root helper polls and mounts every NVMe partition read-write;
    # the nvmeroot init owns p3, so it and its sync partner must not exist.
    rm -f usr/local/sbin/t6040-data-mount usr/local/sbin/t6040-data-sync
    # 5022: extra packages, installed by the root's own apk so its database
    # format and maintainer scripts match.
    if [ -n "$EXTRA_APKS" ]; then
        [ ! -e etc/resolv.conf ] || mv etc/resolv.conf etc/resolv.conf.wallace-keep
        cp /etc/resolv.conf etc/resolv.conf
        chroot . /sbin/apk add --no-cache --no-progress $EXTRA_APKS
        rm -f etc/resolv.conf
        [ ! -e etc/resolv.conf.wallace-keep ] || mv etc/resolv.conf.wallace-keep etc/resolv.conf
    fi
    # Persistent-root OpenRC profile; inittab and helpers come from the
    # nvmeroot initramfs every boot (sdroot design).
    rm -rf etc/runlevels; for l in sysinit boot default shutdown; do mkdir -p etc/runlevels/$l; done
    for s in sysinit:devfs sysinit:dmesg sysinit:procfs sysinit:sysfs sysinit:wallace-vm boot:hostname boot:bootmisc \
             boot:swclock boot:t6040-keymap default:dbus default:bluetooth default:local \
             shutdown:killprocs shutdown:mount-ro; do
        l=${s%%:*}; n=${s#*:}
        [ "$n" = t6040-keymap ] || [ "$n" = wallace-vm ] || [ -f etc/init.d/$n ] || { echo "missing service $n"; exit 1; }
        ln -s /etc/init.d/$n etc/runlevels/$l/$n
    done
    # 5022: no RTC (the DTB disables smc/rtc), so swclock restores time at boot from
    # this seed, and chronyd alone (no busybox ntpd) disciplines the clock.
    mkdir -p var/lib/misc && touch -d 2026-10-30T00:00:00Z var/lib/misc/openrc-shutdowntime
    if [ -f etc/init.d/chronyd ]; then
        sed -i "s/^rtcsync/# rtcsync  (disabled: no RTC on this machine; swclock restores time at boot)/" etc/chrony/chrony.conf
        ln -s /etc/init.d/chronyd etc/runlevels/default/chronyd
    fi
    if [ -f /d/authorized_keys ] && [ -f etc/init.d/sshd ]; then
        install -d -m 0700 root/.ssh
        install -m 0600 /d/authorized_keys root/.ssh/authorized_keys
        mkdir -p etc/ssh/sshd_config.d
        printf "PermitRootLogin prohibit-password\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n" > etc/ssh/sshd_config.d/10-wallace.conf
        ln -s /etc/init.d/sshd etc/runlevels/default/sshd
    fi
    # iwd stays out of every runlevel: this kernel lacks its crypto (AF_ALG
    # hash/skcipher, KEY_DH_OPERATIONS). WiFi is wpa_supplicant via inittab.
    install -m 0755 /d/t6040-keymap.initd etc/init.d/t6040-keymap
    # Console keymap: Norwegian Macintosh from the root's kbd-bkeymaps, and the keymap
    # service's integrity pin moved from the old no-latin1 hash to this file.
    [ -f usr/share/bkeymaps/no/no-mac.bmap.gz ] || { echo "missing no-mac console keymap"; exit 1; }
    gunzip -c usr/share/bkeymaps/no/no-mac.bmap.gz > etc/wallace-no.bmap && chmod 0644 etc/wallace-no.bmap
    KMSHA=$(sha256sum etc/wallace-no.bmap | cut -d" " -f1)
    sed -i "s/606ecd98f83b72983f3cd35976df939dc9c7187283703736a81e89b65aee85a8/$KMSHA/" etc/init.d/t6040-keymap
    grep -q "$KMSHA" etc/init.d/t6040-keymap || { echo "keymap pin not updated"; exit 1; }
    # QEMU branch (the Mac-side VM copy of this root, 2026-11-05): a no-op unless the device tree
    # says linux,dummy-virt, so it changes nothing on the M4. Under QEMU it sets runtime-only state
    # (ttydc0 -> ttyAMA0, drivers, hostname wallace-vm, eth0, host battery/Wi-Fi for i3status).
    install -m 0755 /d/wallace-vm.initd etc/init.d/wallace-vm
    # 5041: load the crash kernel at boot. A no-op unless the boot object reserved a region
    # (crashkernel= in its bootargs), so it changes nothing on today's objects.
    install -d -m 0755 etc/local.d
    install -m 0755 /d/wallace-crash.start etc/local.d/wallace-crash.start
    # 2000: save the m1n1 stage2 log (mtd0, read-only node) to /var/log/m1n1 each boot; a no-op without MTD.
    install -m 0755 /d/wallace-m1n1-log.start etc/local.d/wallace-m1n1-log.start
    echo "keymap=\"no\"" > etc/conf.d/keymaps
    mkdir -p etc/X11/xorg.conf.d etc/profile.d
    printf "Section \"InputClass\"\n    Identifier \"system-keyboard\"\n    MatchIsKeyboard \"on\"\n    Option \"XkbLayout\" \"no\"\n    Option \"XkbVariant\" \"mac\"\n    Option \"XkbOptions\" \"lv3:alt_switch\"\nEndSection\n" \
        > etc/X11/xorg.conf.d/00-keyboard.conf
    printf "Section \"InputClass\"\n    Identifier \"touchpad natural scrolling\"\n    MatchIsTouchpad \"on\"\n    MatchDriver \"libinput\"\n    Option \"NaturalScrolling\" \"true\"\n    Option \"Tapping\" \"true\"\nEndSection\n" \
        > etc/X11/xorg.conf.d/30-touchpad.conf
    printf "export LANG=nb_NO.UTF-8\nexport LC_CTYPE=nb_NO.UTF-8\n" > etc/profile.d/wallace-locale.sh
    printf 'case ":$PATH:" in\n\t*":$HOME/.local/bin:"*) ;;\n\t*) [ -d "$HOME/.local/bin" ] && PATH="$PATH:$HOME/.local/bin" ;;\nesac\nexport PATH\n' > etc/profile.d/local-bin.sh
    # st under i3 inherits SHELL=/bin/sh and a minimal PATH from init and starts a non-login shell, so
    # claude (in ~/.local/bin) was not found. zsh reads .zshenv for every invocation, and the terminal
    # binding starts zsh. Consoles and boot scripts keep busybox sh on purpose.
    mkdir -p root
    cat > root/.zshenv <<'ZEOF'
# claude and other user-installed tools live in ~/.local/bin. zsh reads this file for every
# invocation (login or not, interactive or not), so the st terminals under i3 and scripts find them.
case ":$PATH:" in
    *":$HOME/.local/bin:"*) ;;
    *) export PATH="$HOME/.local/bin:$PATH" ;;
esac
ZEOF
    cat > root/.zshrc <<'ZRC'
# Minimal interactive zsh config (2026-11-01). Read only by interactive shells. No aliases and no
# output on purpose, so nothing here changes how scripts or the agent tool shell behave.

# st sets TERM=st-256color but this root has no terminfo entry for it, which breaks keys and colours in
# curses programs. Its capabilities are close to xterm-256color, so fall back to that when it is missing.
infocmp "$TERM" >/dev/null 2>&1 || export TERM=xterm-256color

# History, kept across terminals and reboots (the root is ext4 on the internal SSD).
HISTFILE=$HOME/.zsh_history
HISTSIZE=5000
SAVEHIST=5000
setopt APPEND_HISTORY INC_APPEND_HISTORY HIST_IGNORE_DUPS HIST_IGNORE_SPACE INTERACTIVE_COMMENTS

# Completion; -i skips directories zsh considers insecure instead of asking.
autoload -Uz compinit && compinit -i -d "$HOME/.zcompdump"
zstyle ':completion:*' menu select

# Prompt: user@host cwd, and a red # for root.
PROMPT='%F{green}%n@%m%f %F{blue}%~%f %B%(!.%F{red}#%f.%%)%b '

# Emacs-style line editing, and the keys st sends (only bound when terminfo knows them).
bindkey -e
typeset -A _k=(
    Home beginning-of-line  End end-of-line  Delete delete-char
    Up history-beginning-search-backward  Down history-beginning-search-forward
)
for _n in ${(k)_k}; do
    case $_n in
        Home) _c=${terminfo[khome]} ;; End) _c=${terminfo[kend]} ;; Delete) _c=${terminfo[kdch1]} ;;
        Up) _c=${terminfo[kcuu1]} ;; Down) _c=${terminfo[kcud1]} ;;
    esac
    [[ -n $_c ]] && bindkey -- "$_c" $_k[$_n]
done
unset _k _n _c

# The codes above are the application-mode ones terminfo reports; the terminal only sends them while
# keypad mode is on, so switch it on for the line editor and back off for programs.
if (( ${+terminfo[smkx]} && ${+terminfo[rmkx]} )); then
    zle-line-init() { echoti smkx }
    zle-line-finish() { echoti rmkx }
    zle -N zle-line-init
    zle -N zle-line-finish
fi
ZRC
    if [ -f root/.config/i3/config ] && { [ -x usr/bin/zsh ] || [ -x bin/zsh ]; }; then
        sed -i "s|exec st -f|exec env SHELL=/bin/zsh st -f|" root/.config/i3/config
    fi
    # The X session's keyboard: t6040-startx in older initramfs builds runs a plain
    # "setxkbmap no", which drops the mac variant, so i3 re-applies the full spec after it.
    # xorg.conf.d covers keyboards plugged in later.
    if [ -f root/.config/i3/config ] && ! grep -q 'variant mac' root/.config/i3/config; then
        printf '\n# Norwegian Macintosh, both Option keys as AltGr (build script XKB_ARGS)\nexec --no-startup-id setxkbmap %s\n' "$XKB_ARGS" \
            >> root/.config/i3/config
    fi
    # QEMU VM only, gated on /run/wallace-vm (the wallace-vm service; nothing runs on the M4):
    # spice-vdagent bridges the host clipboard over the vdagent port that ~/vm/run.sh adds.
    if [ -f root/.config/i3/config ] && ! grep -q '/run/wallace-vm' root/.config/i3/config; then
        cat >> root/.config/i3/config <<'I3VM'

# wallace-vm (QEMU only): host clipboard via spice-vdagent
exec --no-startup-id sh -c '[ -e /run/wallace-vm ] && rc-service spice-vdagentd start && exec spice-vdagent'
I3VM
    fi
    echo wallace > etc/hostname
    echo "# / is the loop-mounted wallace-root.img, mounted by the nvmeroot init" > etc/fstab
    echo nvmeroot-5005-v5 > etc/wallace-root-profile   # v4: OpenRC local + the 5041 crash loader; v5: + wallace-vm QEMU branch, Mac Norwegian keyboard
    cd $W
    truncate -s $ROOT_BYTES img
    E2FSPROGS_FAKE_TIME=1 mkfs.ext4 -q -F -L wallace-root -U $ROOT_UUID \
        -E lazy_itable_init=0,lazy_journal_init=0,hash_seed=$ROOT_UUID -d r img
    e2fsck -fn img
    dumpe2fs -h img 2>/dev/null | grep -E "^(Filesystem UUID|Filesystem state|Block count|Filesystem features)" > /d/dumpe2fs.txt
    sha256sum img | cut -d" " -f1 > /d/wallace-root.img.sha256
    xz -T0 -6 --check=crc32 -c img > /d/wallace-root.img.xz
    (cd r && find . | sort) > /d/tree.txt
    rm -rf $W
EOS
podman machine ssh -- sudo podman run --rm -v "$D:/d" docker.io/library/alpine:3.22 sh /d/build.sh
rm -f "$DEST/build.sh" "$DEST/base.cpio.xz" "$DEST/t6040-keymap.initd" "$DEST/authorized_keys" \
    "$DEST/wallace-crash.start" "$DEST/wallace-m1n1-log.start" "$DEST/wallace-vm.initd"
echo "raw sha256: $(cat "$DEST/wallace-root.img.sha256")"
shasum -a 256 "$DEST/wallace-root.img.xz"
ls -la "$DEST/wallace-root.img.xz"
