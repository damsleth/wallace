#!/bin/sh
# Guest half of t6040-build-root.sh arch. Runs as PID-1's shell in a throwaway
# Alpine (vda, snapshot) and builds the Arch Linux ARM root on vdb. Everything
# the Arch root contains is decided here; don't hand-edit the result.
#
# Self-pinning (CJ, 2026-11-06): ALARM keeps no archive of old package versions,
# so the tarball and every package pacman downloads are kept on a cache disk
# (vdd), and /media/arch-root.lock (from scripts/t6040-arch-root.lock) pins the
# tarball sha256 plus every installed package's version and file sha256.
#   - lock present: PINNED rebuild. No pacman sync; the locked set is installed
#     from the cache with sha256 checks, and the result must equal the lock.
#   - no lock (host UPDATE=1): download/upgrade to today's versions, then print
#     a new lock between ==LOCK-BEGIN/==LOCK-END for the host to save.
set -eu
export LANG=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
TARGET=/dev/vdb
M=/mnt/arch
ROOT_UUID=00000000-0000-4000-8000-000000000001
TARBALL_URL=http://os.archlinuxarm.org/os/ArchLinuxARM-aarch64-latest.tar.gz
CACHEDEV=/dev/vdd
CACHE=/cache
LOCK=/media/arch-root.lock
# Base set for the tracer bullet: boot, console, ssh. Desktop comes after the
# first boot test on the Wallace kernel passes.
PKGS="busybox openssh sudo less wireless-regdb iw"  # iw: wallace-regdb.service (4002)
# Daily-driver layer (CJ, 2026-11-06), matching the Alpine root: X + i3 started by
# t6040-startx, WiFi by wpa_supplicant (iwd needs kernel crypto the Wallace kernel
# lacks: CRYPTO_USER_API_HASH/SKCIPHER, KEY_DH_OPERATIONS), agent sessions in tmux.
# st is not in the ALARM repos; urxvt stands in behind an st-compatible shim.
PKGS="$PKGS xorg-server xorg-xauth xf86-input-libinput xorg-setxkbmap xorg-xrdb i3-wm i3status dmenu rxvt-unicode ttf-dejavu wpa_supplicant tmux zsh musl"
# kexec + vmcore-dmesg for kexec trials and the crash kernel (CJ, 2026-11-08). Without it the
# 5036 run had to borrow kexec from the Alpine root image in a read-only chroot.
PKGS="$PKGS kexec-tools"
# Desktop layer (claude 2026-11-08, handed over by wallace-buildhost; gap analysis
# evidence/2026-11-08-t6040-arch-desktop-gap-analysis.md). Config files live in
# scripts/arch-desktop/ and arrive as /media/arch-desktop/.
#   5051 niri session (greetd + tuigreet, waybar, fuzzel, mako, swaylock/swayidle, portals,
#        foot, fonts); 5062 laptop keys (brightnessctl, playerctl, wallace-keys);
#   5054 audio (PipeWire + WirePlumber; no speaker path); 5058 Bluetooth (bluez, obex, bluetui);
#   5059 NetworkManager with the iwd backend; 5063 upower + tuned-ppd (power profiles).
# No polkit agent: the session user is root, which polkit never asks.
PKGS="$PKGS niri xwayland-satellite greetd greetd-tuigreet waybar fuzzel mako swaylock swayidle"
PKGS="$PKGS xdg-desktop-portal-gnome xdg-desktop-portal-gtk foot brightnessctl playerctl libnotify"
PKGS="$PKGS wl-clipboard grim slurp noto-fonts noto-fonts-emoji ttf-nerd-fonts-symbols adwaita-cursors"
PKGS="$PKGS pipewire pipewire-alsa pipewire-pulse pipewire-jack wireplumber alsa-utils pavucontrol"
PKGS="$PKGS bluez bluez-utils bluez-obex bluetui networkmanager iwd upower tuned-ppd"
# Apps (5065, evidence/2026-11-08-t6040-5065-16k-app-compat.md): Firefox runs as root with its
# sandbox intact and handles 16K pages; chromium would need --no-sandbox as root, so it waits.
PKGS="$PKGS firefox mpv"
# chromium runs sandboxed as the desktop user cj (CJ, 2026-11-08); as root it needed --no-sandbox.
PKGS="$PKGS chromium"
# vulkan-icd-loader: the Vulkan loader the G16 Mesa (MESA=aurora below) needs; harmless with
# stock Mesa. libdisplay-info, its other new dependency, already comes with niri.
PKGS="$PKGS vulkan-icd-loader"
# One-line switches. Everything above is installed either way (so the lock is the same);
# these pick what starts at boot. The defaults keep the paths proven on the M4 until the
# new ones pass on bare metal: niri first light, and NM+iwd on brcmfmac with AF_ALG.
DESKTOP_DEFAULT=i3        # i3: wallace-x (Xorg + i3 on vt2) | niri: greetd + tuigreet -> niri on vt1
GREETD_AUTOLOGIN=0        # 1: greetd starts niri for cj without a greeter (cj has no password until wallace-passwd)
MESA=aurora               # stock: ALARM mesa | aurora: Aurora's G16 Mesa (renders on hardware since 2026-12-17)
CHARGE_LIMIT=80           # battery charge_control_end_threshold set at boot (CJ's SMC exception, 2026-11-08); 100 = off
WIFI_STACK=wpa            # wpa: networkd + wpa_supplicant@wlan0 | nm-iwd: NetworkManager + iwd
# Host MESA=aurora-edge (t6040-build-root.sh) sends /media/mesa.mode; without it the default above stands.
[ ! -f /media/mesa.mode ] || MESA=$(cat /media/mesa.mode)
# Host AV=1 sends /media/av.mode: speakers + camera userland (2026-12-21); off without it. Refuses MIC_DSP != 0.
AV=0; [ ! -f /media/av.mode ] || AV=$(cat /media/av.mode)
MIC_DSP=0                 # internal mics (5057): 0 raw only | mix: Aurora's J614 3-mic mix graph (no extra package; owner-tested on a J614s) | 1: Triforce beamformer (needs the pinned triforce-lv2 + lv2 packages below)
DT=/media/arch-desktop
# ALARM's tarball carries its own kernel, the full linux-firmware split and mkinitcpio.
# Wallace boots its own kernel with no distro initramfs, so they go (CJ, 2026-11-06);
# the only firmware the M4 needs is the Apple set below plus regulatory.db.
STRIP="linux-aarch64 linux-firmware mkinitcpio"
FWMAN=/media/apple-firmware.sha256

say() { echo "== $*"; }

say "helper environment"
mount -t sysfs sys /sys 2>/dev/null || true
mount -t tmpfs tmpfs /run; mount -t tmpfs tmpfs /tmp
mount -o remount,rw /
ip link set lo up; ip link set eth0 up
udhcpc -i eth0 -q -n >/dev/null
apk add -q e2fsprogs libarchive-tools ckbcomp bash   # bash: t6040-image-preflight.sh --root
say "page size $(getconf PAGESIZE)"

say "format $TARGET (ext4, label wallace-root, UUID $ROOT_UUID)"
# No lazy init: on the M4 the image is a loop over exFAT, which has no WRITE_ZEROES, and
# ext4's background itable init then logs a burst of errors at boot (first Arch boot, 5048).
mkfs.ext4 -q -F -L wallace-root -U "$ROOT_UUID" -E lazy_itable_init=0,lazy_journal_init=0 "$TARGET"
mkdir -p "$M"; mount "$TARGET" "$M"

# e2label, not blkid -s LABEL: busybox blkid ignores -s/-o. Labels must fit ext4's 16 bytes,
# or the check never matches and the cache is reformatted (both bit us 2026-11-06).
[ "$(e2label "$CACHEDEV" 2>/dev/null)" = w-arch-cache ] || {
    say "formatting the cache disk"; mkfs.ext4 -q -F -L w-arch-cache "$CACHEDEV"; }
mkdir -p "$CACHE"; mount "$CACHEDEV" "$CACHE"; mkdir -p "$CACHE/pkg"
if [ -f "$LOCK" ]; then MODE=pinned; else MODE=update; fi
say "mode: $MODE"

if [ "$MODE" = pinned ]; then
    set -- $(grep '^tarball ' "$LOCK"); TB_NAME=$2; TB_SHA=$3
    [ -f "$CACHE/$TB_NAME" ] || { echo "pinned tarball $TB_NAME is not in the cache"; exit 1; }
else
    say "download $TARBALL_URL"
    # busybox wget, not curl: Alpine's curl resolves through c-ares, which times out
    # against QEMU's user-mode DNS (2026-11-06); wget uses musl's resolver like apk.
    n=0; until wget -q -O "$CACHE/.new.tar.gz" "$TARBALL_URL"; do n=$((n+1)); [ $n -lt 3 ] || exit 1; sleep 5; done
    TB_SHA=$(sha256sum "$CACHE/.new.tar.gz" | cut -d' ' -f1)
    TB_NAME=ArchLinuxARM-aarch64-$(echo "$TB_SHA" | cut -c1-12).tar.gz
    mv "$CACHE/.new.tar.gz" "$CACHE/$TB_NAME"
fi
[ "$(sha256sum "$CACHE/$TB_NAME" | cut -d' ' -f1)" = "$TB_SHA" ] || { echo "tarball sha256 mismatch"; exit 1; }
say "unpacking $TB_NAME ($(du -h "$CACHE/$TB_NAME" | cut -f1))"
LC_ALL=C.UTF-8 bsdtar -xpf "$CACHE/$TB_NAME" -C "$M"
[ -x "$M/usr/bin/pacman" ] || { echo "unpack produced no pacman"; exit 1; }
say "unpacked: $(du -sh "$M" | cut -f1)"

say "chroot setup"
for d in dev proc sys; do mkdir -p "$M/$d"; mount --bind /$d "$M/$d"; done   # the Fedora WSL rootfs ships without them
mkdir -p "$M/dev/pts"; mount -t devpts devpts "$M/dev/pts"   # pacman hooks and mkinitcpio want it
mount -t tmpfs tmpfs "$M/run"; mount -t tmpfs tmpfs "$M/tmp"
mount --bind "$CACHE/pkg" "$M/var/cache/pacman/pkg"   # downloads land on the cache disk, not in the root
RESOLV_LINK=$(readlink "$M/etc/resolv.conf" 2>/dev/null || true)
rm -f "$M/etc/resolv.conf"; cp /etc/resolv.conf "$M/etc/resolv.conf"
C() { chroot "$M" /usr/bin/env LANG=C PATH=/usr/sbin:/usr/bin "$@"; }

say "pacman keyring"
C pacman-key --init >/dev/null
C pacman-key --populate archlinuxarm >/dev/null
C gpgconf --homedir /etc/pacman.d/gnupg --kill all 2>/dev/null || true   # pacman-key leaves gpg-agent running
# pacman 7 sandboxes downloads with Landlock, which the Wallace kernel lacks
# (CONFIG_SECURITY_LANDLOCK off, 2g-rwfi). Without this every sync fails with
# "Landlock is not supported by the kernel". Drop it once the kernel has Landlock.
grep -q '^DisableSandbox' "$M/etc/pacman.conf" ||
    sed -i '/^\[options\]/a DisableSandbox' "$M/etc/pacman.conf"
strip_kernel() {
    say "removing the distro kernel, firmware and initramfs tooling: $STRIP"
    C pacman -Rns --noconfirm --noprogressbar $STRIP
}

if [ "$MODE" = pinned ]; then
    # A package added to PKGS after the lock was written would be silently left out.
    for p in $PKGS; do
        grep -q "^pkg $p " "$LOCK" || { echo "$p is in PKGS but not in the lock: run UPDATE=1 scripts/t6040-build-root.sh arch"; exit 1; }
    done
    say "installing the locked package set from the cache"
    files=""
    while read -r kind name ver sha; do
        [ "$kind" = pkg ] || continue
        [ "$(C pacman -Q "$name" 2>/dev/null | cut -d' ' -f2)" = "$ver" ] && continue
        f=$(ls "$CACHE/pkg/$name-$ver-"*.pkg.tar.* 2>/dev/null | grep -v '\.sig$' | head -1)
        [ -n "$f" ] || { echo "locked $name $ver is not in the cache"; exit 1; }
        [ "$(sha256sum "$f" | cut -d' ' -f1)" = "$sha" ] || { echo "sha256 mismatch for $f"; exit 1; }
        files="$files /var/cache/pacman/pkg/${f##*/}"
    done < "$LOCK"
    [ -z "$files" ] || C pacman -U --noconfirm --needed --noprogressbar $files
    strip_kernel
    C pacman -Q | sed 's/^/pkg /' > /tmp/have
    grep '^pkg ' "$LOCK" | cut -d' ' -f1-3 > /tmp/want
    diff /tmp/want /tmp/have || { echo "installed set differs from the lock"; exit 1; }
    say "installed set equals the lock ($(wc -l < /tmp/want) packages)"
else
    say "pacman -Syu"
    C pacman -Syu --noconfirm --noprogressbar
    say "pacman -S $PKGS"
    C pacman -S --noconfirm --needed --noprogressbar $PKGS
    strip_kernel
fi

say "Apple WiFi/BT firmware from the helper root, checked against the pinned manifest"
(cd /lib/firmware && sha256sum -c "$FWMAN" >/dev/null) || { echo "helper firmware differs from the manifest"; exit 1; }
while read -r _ f; do install -D -m 0644 "/lib/firmware/$f" "$M/usr/lib/firmware/$f"; done < "$FWMAN"
(cd "$M/usr/lib/firmware" && sha256sum -c "$FWMAN" >/dev/null) && say "$(wc -l < "$FWMAN") firmware files installed"
# The cache package, its pinned digest and both installed files must agree.
REGDB_VER=$(C pacman -Q wireless-regdb | cut -d' ' -f2)
REGDB_PKG=$(ls "$CACHE/pkg/wireless-regdb-$REGDB_VER-"*.pkg.tar.* 2>/dev/null | grep -v '\.sig$' | head -1)
[ -n "$REGDB_PKG" ] || { echo "wireless-regdb $REGDB_VER is not in the cache"; exit 1; }
if [ "$MODE" = pinned ]; then
    REGDB_SHA=$(awk '$1 == "pkg" && $2 == "wireless-regdb" {print $4}' "$LOCK")
else
    REGDB_SHA=$(sha256sum "$REGDB_PKG" | cut -d' ' -f1)
fi
mkdir -p "$M/usr/share/wallace"
sh /media/t6040-regdb-package.sh "$REGDB_PKG" "$REGDB_SHA" /media/t6040-regdb.sha256 verify "$M/usr/lib/firmware" > "$M/usr/share/wallace/regdb.sha256"
# cfg80211 is built in and asks for regulatory.db at ~1.6 s, before the root is mounted ("failed to load
# regulatory.db" on w1), and never retries; only NL80211_CMD_RELOAD_REGDB loads it later (ticket 4002).
# Order it before the WiFi daemons too: wpa_supplicant@wlan0 and iwd are not ordered after network-pre
# and start as soon as wlan0 exists. A country-IE hint from an association made before the reload fails
# (regdb is still ERR_PTR) and is not retried, and the reload resets the domain to the core one.
printf '[Unit]\nDescription=Load regulatory.db into the built-in cfg80211 (missed before the root was mounted)\nAfter=local-fs.target\nBefore=network-pre.target wpa_supplicant@wlan0.service iwd.service NetworkManager.service\nWants=network-pre.target\n\n[Service]\nType=oneshot\nRemainAfterExit=yes\nExecStart=/usr/bin/iw reg reload\n\n[Install]\nWantedBy=multi-user.target\n' \
    > "$M/etc/systemd/system/wallace-regdb.service"
C systemctl enable wallace-regdb.service >/dev/null

say "users and ssh"
C userdel -r alarm 2>/dev/null || true
C passwd -l root >/dev/null
install -d -m 0700 "$M/root/.ssh"
install -m 0600 /root/.ssh/authorized_keys "$M/root/.ssh/authorized_keys"
mkdir -p "$M/etc/ssh/sshd_config.d"
printf 'PermitRootLogin prohibit-password\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n' \
    > "$M/etc/ssh/sshd_config.d/10-wallace.conf"
C systemctl enable sshd.service >/dev/null

say "desktop user cj (CJ, 2026-11-08: a regular user with as much permission as possible short of root)"
# uid 1000. wheel + passwordless sudo, and polkit grants wheel everything without asking (no
# agent or password needed). Device groups for the desktop. Not disk or kmem: raw block
# access would bypass the rule that NVMe writes stay on the exFAT linux partition (sudo still
# can, deliberately). /home/user is bind-mounted from the shared home image at boot
# (wallace-home-cj.service), so it survives root rebuilds; root's own home and the agent
# sessions stay root's. No password at first: set one with wallace-passwd (greeter login and
# screen lock need it; the hash is kept in the home image and re-applied after a rebuild).
C useradd -m -u 1000 -U -G wheel,adm,systemd-journal,video,audio,input,render,uucp,lp -s /usr/bin/zsh cj
printf 'cj ALL=(ALL:ALL) NOPASSWD: ALL\n' > "$M/etc/sudoers.d/10-wallace-cj"
chmod 0440 "$M/etc/sudoers.d/10-wallace-cj"
C visudo -cf /etc/sudoers.d/10-wallace-cj >/dev/null || { echo "sudoers.d/10-wallace-cj is invalid"; exit 1; }
install -d -m 0750 "$M/etc/polkit-1/rules.d"
printf '// Wallace (2026-11-08): wheel (cj) may do every polkit action without a prompt, like its sudo.\npolkit.addRule(function(action, subject) {\n    if (subject.isInGroup("wheel")) {\n        return polkit.Result.YES;\n    }\n});\n' \
    > "$M/etc/polkit-1/rules.d/49-wallace-wheel.rules"
install -D -m 0755 "$DT/wallace-home-cj" "$M/usr/local/libexec/wallace-home-cj"
install -D -m 0644 "$DT/wallace-zshrc" "$M/usr/local/share/wallace/zshrc"
install -D -m 0755 "$DT/wallace-passwd" "$M/usr/local/bin/wallace-passwd"
printf '[Unit]\nDescription=/home/user from the shared home image, and cj'"'"'s saved password\nAfter=local-fs.target\nBefore=systemd-user-sessions.service greetd.service sshd.service\n\n[Service]\nType=oneshot\nRemainAfterExit=yes\nExecStart=/usr/local/libexec/wallace-home-cj\n\n[Install]\nWantedBy=multi-user.target\n' \
    > "$M/etc/systemd/system/wallace-home-cj.service"
C systemctl enable wallace-home-cj.service >/dev/null

# No explicit ttydc0 getty: systemd-getty-generator starts serial-getty@ for every
# console= on the kernel command line, and the M4 bootargs carry console=ttydc0.
# Enabling it by hand made QEMU boots wait 90 s for a device only the M4 has.
say "consoles: root autologin on generated serial gettys and VTs"
for u in serial-getty@ getty@; do
    mkdir -p "$M/etc/systemd/system/$u.service.d"
    printf '[Service]\nExecStart=\nExecStart=-/sbin/agetty --autologin root --noclear --keep-baud %%I 115200,38400,9600 $TERM\n' \
        > "$M/etc/systemd/system/$u.service.d/autologin.conf"
done

# Keyboard wake: Wallace 7.3 (Aurora dockchannel-hid) makes the keyboard a wakeup source,
# enabled by default, and CJ keeps that default (2026-11-08, ticket 2013): no rule here.

say "power: no suspend from logind (lid, sleep key) until 5060's Aurora s2idle review"
# logind's defaults suspend on lid close and on KEY_SLEEP, and the internal keyboard's F6
# sends KEY_SLEEP (142, 2026-11-01). On a Wallace 7.3 (Aurora) kernel a freeze is
# forbidden until an Aurora s2idle safety review exists (NEXT_STEPS 3a-SAFETY: genpd can
# power off ANS's domains under a running ANS, and the watchdog is stopped in suspend).
# On 7.1, s2idle saves nothing (5045). So: logind ignores lid and sleep keys, and the
# sleep targets are masked, so "systemctl suspend" or a desktop menu fails closed too.
# The power key keeps logind's default (clean poweroff). 5060 lifts this after its review.
mkdir -p "$M/etc/systemd/logind.conf.d"
printf '[Login]\nHandleSuspendKey=ignore\nHandleSuspendKeyLongPress=ignore\nHandleHibernateKey=ignore\nHandleHibernateKeyLongPress=ignore\nHandleLidSwitch=ignore\nHandleLidSwitchExternalPower=ignore\nHandleLidSwitchDocked=ignore\nIdleAction=ignore\n' \
    > "$M/etc/systemd/logind.conf.d/10-wallace-no-suspend.conf"
C systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target suspend-then-hibernate.target >/dev/null

say "network: $WIFI_STACK, resolved stub"
ln -sf /dev/null "$M/etc/systemd/network/99-default.link"
if [ "$WIFI_STACK" = wpa ]; then
printf '[Match]\nName=en* eth*\n\n[Network]\nDHCP=yes\n' > "$M/etc/systemd/network/20-wired.network"
# The M4 has only WiFi. Keep kernel interface names (wlan0, as on Alpine) instead of
# systemd's predictable ones, and don't let a slow or absent link hold up boot.
# ClientIdentifier=mac: identify to DHCP by MAC like Alpine's udhcpc, so the router hands
# out the same lease (the M1 pins 192.0.2.12); networkd's default is a DUID.
printf '[Match]\nName=wlan*\n\n[Network]\nDHCP=yes\n\n[DHCPv4]\nClientIdentifier=mac\n\n[Link]\nRequiredForOnline=no\n' > "$M/etc/systemd/network/25-wireless.network"
mkdir -p "$M/etc/systemd/system/systemd-networkd-wait-online.service.d"
printf '[Service]\nExecStart=\nExecStart=/usr/lib/systemd/systemd-networkd-wait-online --any --timeout=30\n' \
    > "$M/etc/systemd/system/systemd-networkd-wait-online.service.d/wallace.conf"
# wpa_supplicant@wlan0 starts when wlan0 appears (not at boot, so a missing radio, as in
# QEMU, costs nothing). The nvmeroot init installs /etc/wpa_supplicant/wpa_supplicant.conf
# from the initramfs every boot; the per-interface name points at it.
mkdir -p "$M/etc/wpa_supplicant"; ln -sf wpa_supplicant.conf "$M/etc/wpa_supplicant/wpa_supplicant-wlan0.conf"
mkdir -p "$M/etc/systemd/system/sys-subsystem-net-devices-wlan0.device.wants"
ln -sf /usr/lib/systemd/system/wpa_supplicant@.service \
    "$M/etc/systemd/system/sys-subsystem-net-devices-wlan0.device.wants/wpa_supplicant@wlan0.service"
C systemctl enable systemd-networkd.service systemd-resolved.service >/dev/null
C systemctl mask systemd-networkd-wait-online.service >/dev/null   # nothing needs network-online, and it can fail at boot
elif [ "$WIFI_STACK" = nm-iwd ]; then
    # NetworkManager manages wired and WiFi; iwd is its WiFi backend (needs the kernel's
    # AF_ALG hash/skcipher and KEY_DH_OPERATIONS, in k2006 and the Wallace 7.3 daily, 2009).
    # Credentials: wallace-nm-wifi turns the boot's wpa_supplicant.conf (installed from the
    # initramfs by the nvmeroot init) into keyfiles under /run, so nothing lands in git or
    # on the root. Fallback: set WIFI_STACK=wpa and rebuild, or on the device
    # "systemctl disable --now NetworkManager iwd" and restore the networkd files above.
    install -D -m 0755 "$DT/wallace-nm-wifi" "$M/usr/local/libexec/wallace-nm-wifi"
    printf '[Unit]\nDescription=NetworkManager WiFi profiles from the boot wpa_supplicant.conf\nBefore=NetworkManager.service\n\n[Service]\nType=oneshot\nRemainAfterExit=yes\nExecStart=/usr/local/libexec/wallace-nm-wifi\n\n[Install]\nWantedBy=NetworkManager.service\n' \
        > "$M/etc/systemd/system/wallace-nm-wifi.service"
    mkdir -p "$M/etc/NetworkManager/conf.d" "$M/etc/iwd"
    printf '[device]\nwifi.backend=iwd\n\n[main]\ndns=systemd-resolved\n' > "$M/etc/NetworkManager/conf.d/10-wallace.conf"
    # Keep the kernel's wlan0 (same name and DHCP identity as before); NM does DHCP, not iwd.
    printf '[General]\nEnableNetworkConfiguration=false\n\n[DriverQuirks]\nDefaultInterface=*\n' > "$M/etc/iwd/main.conf"
    C systemctl enable NetworkManager.service iwd.service wallace-nm-wifi.service systemd-resolved.service >/dev/null
    C systemctl disable systemd-networkd.service systemd-networkd.socket >/dev/null 2>&1 || true
else
    echo "WIFI_STACK=$WIFI_STACK: want wpa or nm-iwd"; exit 1
fi
# No RTC on the M4: timesyncd syncs over the network and saves the clock at
# shutdown, restoring it at boot (what chrony + swclock do on the Alpine root).
C systemctl enable systemd-timesyncd.service >/dev/null
rm -f "$M/etc/resolv.conf"
ln -s "${RESOLV_LINK:-/run/systemd/resolve/stub-resolv.conf}" "$M/etc/resolv.conf"

say "desktop: t6040-startx (X on vt2 + i3) as a service; st shim; agent sessions"
install -D -m 0755 /media/t6040-startx "$M/usr/local/sbin/t6040-startx"
printf '[Unit]\nDescription=Wallace X session (Xorg on vt2 + i3, t6040-startx)\nAfter=systemd-udevd.service systemd-user-sessions.service\nConflicts=getty@tty2.service\n\n[Service]\nExecStart=/usr/local/sbin/t6040-startx\nRestart=no\n\n[Install]\nWantedBy=multi-user.target\n' \
    > "$M/etc/systemd/system/wallace-x.service"
if [ "$DESKTOP_DEFAULT" = i3 ]; then C systemctl enable wallace-x.service >/dev/null; fi

say "desktop: niri session (5051), laptop keys (5062), default session $DESKTOP_DEFAULT"
install -D -m 0644 "$DT/niri-config.kdl" "$M/etc/niri/config.kdl"
C niri validate -c /etc/niri/config.kdl || { echo "niri rejects /etc/niri/config.kdl"; exit 1; }
install -D -m 0644 "$DT/waybar-config.jsonc" "$M/etc/xdg/waybar/config.jsonc"
install -D -m 0644 "$DT/waybar-style.css" "$M/etc/xdg/waybar/style.css"
install -D -m 0755 "$DT/wallace-lock" "$M/usr/local/bin/wallace-lock"
install -D -m 0755 "$DT/wallace-keys" "$M/usr/local/bin/wallace-keys"
# greetd on vt1 (it replaces getty@tty1; the other VTs and ttyDC0 keep root autologin as the
# rescue path). The desktop user is cj. tuigreet logs in through PAM, so a greeter login
# needs wallace-passwd first; GREETD_AUTOLOGIN=1 starts cj's niri without the greeter.
mkdir -p "$M/etc/greetd"
{
    printf '# Wallace (5051). GREETD_AUTOLOGIN in t6040-build-root.arch.guest.sh adds initial_session.\n'
    printf '[terminal]\nvt = 1\n\n[default_session]\ncommand = "tuigreet --time --remember --asterisks --cmd niri-session"\nuser = "greeter"\n'
    if [ "$GREETD_AUTOLOGIN" = 1 ]; then printf '\n[initial_session]\ncommand = "niri-session"\nuser = "cj"\n'; fi
} > "$M/etc/greetd/config.toml"
case "$DESKTOP_DEFAULT" in
    i3) ;;
    niri) C systemctl enable greetd.service >/dev/null ;;
    *) echo "DESKTOP_DEFAULT=$DESKTOP_DEFAULT: want i3 or niri"; exit 1 ;;
esac

say "audio (5054), Bluetooth (5058), power profiles (5063)"
# PipeWire for every user session (socket-activated), WirePlumber as its session manager.
C systemctl --global enable pipewire.socket pipewire-pulse.socket wireplumber.service >/dev/null
install -D -m 0644 "$DT/wireplumber-wallace.conf" "$M/etc/wireplumber/wireplumber.conf.d/50-wallace.conf"
# bluez: the adapter powers on at start (AutoEnable is bluez's default); BLE HID goes
# through bluez's HoG plugin and the kernel's UHID. Pairings live in /var/lib/bluetooth on
# this root, so a root rebuild forgets them.
C systemctl enable bluetooth.service >/dev/null
# tuned-ppd serves the power-profiles-daemon API using governor-only profiles.
# Never ask UPower to suspend or hibernate on critical battery while sleep is masked.
grep -q '^CriticalPowerAction=' "$M/etc/UPower/UPower.conf" || { echo 'UPower critical action missing'; exit 1; }
sed -i 's/^CriticalPowerAction=.*/CriticalPowerAction=PowerOff/' "$M/etc/UPower/UPower.conf"
mkdir -p "$M/etc/tuned/profiles"
for pr in wallace-powersave wallace-balanced wallace-performance; do
    install -D -m 0644 "$DT/tuned/$pr/tuned.conf" "$M/etc/tuned/profiles/$pr/tuned.conf"
done
install -m 0644 "$DT/tuned/ppd.conf" "$M/etc/tuned/ppd.conf"
echo wallace-balanced > "$M/etc/tuned/active_profile"
echo manual > "$M/etc/tuned/profile_mode"
# tuned-ppd is WantedBy graphical.target; this root boots multi-user.target.
C systemctl enable tuned.service >/dev/null
C systemctl add-wants multi-user.target tuned-ppd.service >/dev/null
# Charge limit (CJ's SMC exception, 2026-11-08, evidence/2026-11-08-t6040-charge-limit-smc-exception.md):
# macsmc-power writes CHLS (end threshold, newer SMC firmware) or CHWA (fixed 80 %) when
# charge_control_end_threshold is set. Once per boot, when the battery appears ("add"
# only; "change" events fire on every gauge update and would rewrite the key each time).
if [ "$CHARGE_LIMIT" -lt 100 ]; then
    install -d -m 0755 "$M/etc/udev/rules.d"
    printf '%s\n' "# Wallace: battery charge limit $CHARGE_LIMIT % (SMC exception 2026-11-08). Remove this file for 100 %." \
        "ACTION==\"add\", SUBSYSTEM==\"power_supply\", ATTR{type}==\"Battery\", TEST==\"charge_control_end_threshold\", ATTR{charge_control_end_threshold}=\"$CHARGE_LIMIT\"" \
        > "$M/etc/udev/rules.d/61-wallace-charge-limit.rules"
fi
# The shared home image's i3 config (from the Alpine root) runs "st -f <font>"; st is
# not packaged for ALARM, so map it onto urxvt until the i3 config lives in dotfiles.
cat > "$M/usr/local/bin/st" <<'ST'
#!/bin/sh
# st-compatible shim on the Arch root (5048): st -f FONT [args] -> urxvt -fn xft:FONT [args]
font=""
[ "${1:-}" = -f ] && { font="xft:$2"; shift 2; }
exec urxvt ${font:+-fn "$font"} "$@"
ST
chmod 0755 "$M/usr/local/bin/st"
# Crash-kernel loader (5041/5070): the Alpine root's local.d script as a oneshot unit. It does
# nothing unless the boot reserved a region (crashkernel= in the bootargs), and loads only a
# wallace-crash/ that matches its SHA256SUMS. /mnt/linux is bind-mounted by the nvmeroot init
# before switch_root, so the unit needs no mount ordering.
install -D -m 0755 /media/wallace-crash.start "$M/usr/local/libexec/wallace-crash"
printf '[Unit]\nDescription=Load the Wallace crash kernel (kexec -p) when crashkernel= is set\nConditionKernelCommandLine=crashkernel\n\n[Service]\nType=oneshot\nRemainAfterExit=yes\nExecStart=/usr/local/libexec/wallace-crash\n\n[Install]\nWantedBy=multi-user.target\n' \
    > "$M/etc/systemd/system/wallace-crash.service"
C systemctl enable wallace-crash.service >/dev/null
# Save the transient stage2 log after local filesystems and device discovery (2000).
install -D -m 0755 /media/wallace-m1n1-log.start "$M/usr/local/libexec/wallace-m1n1-log"
printf '[Unit]\nDescription=Save the m1n1 stage2 log\nWants=systemd-udev-settle.service\nAfter=local-fs.target systemd-udev-settle.service\n\n[Service]\nType=oneshot\nExecStart=/usr/local/libexec/wallace-m1n1-log\n\n[Install]\nWantedBy=multi-user.target\n' \
    > "$M/etc/systemd/system/wallace-m1n1-log.service"
C systemctl enable wallace-m1n1-log.service >/dev/null
# The home image is shared with the Alpine root, so its native tools (claude in
# ~/.local/bin, installed on Alpine) are musl builds. musl's dynamic loader under its
# standard name lets them run here too (claude 2.1.318 checked 2026-11-06).
ln -sf musl/lib/libc.so "$M/usr/lib/ld-musl-aarch64.so.1"
# One claude for both roots: the musl build in the shared home, updated only from Alpine.
# Claude's updater keeps versions at ~/.local/share/claude/versions/<version>, so an update
# run here would fetch the glibc build onto the same path and break Alpine (CJ, 2026-11-07).
# Set for PAM/ssh logins and zsh.
echo DISABLE_AUTOUPDATER=1 >> "$M/etc/environment"
mkdir -p "$M/etc/zsh"
printf '# Wallace: claude is the musl build shared with the Alpine root; update it from Alpine only.\nexport DISABLE_AUTOUPDATER=1\n' >> "$M/etc/zsh/zshenv"
printf 'export DISABLE_AUTOUPDATER=1\n' > "$M/etc/profile.d/wallace-claude.sh"

say "locale, time, keyboard (Norwegian, Macintosh variant in X)"
echo wallace > "$M/etc/hostname"
ln -sf /usr/share/zoneinfo/UTC "$M/etc/localtime"
sed -i 's/^#\(nb_NO.UTF-8\)/\1/; s/^#\(en_US.UTF-8\)/\1/' "$M/etc/locale.gen"
C locale-gen >/dev/null
echo LANG=nb_NO.UTF-8 > "$M/etc/locale.conf"
# locale.conf covers systemd units and login shells; ssh sessions get their environment from
# pam_env (/etc/environment), so set it there too (LANG was empty over ssh on the first M4 boot).
echo LANG=nb_NO.UTF-8 >> "$M/etc/environment"
# Console: Norwegian Macintosh, like the Alpine root's no-mac.bmap and like X. Arch's kbd
# ships only the PC "no" map, so generate no-mac from the xkb data with ckbcomp (same
# source as Alpine's kbd-bkeymaps) and point vconsole at it.
mkdir -p "$M/usr/share/kbd/keymaps/xkb"
ckbcomp -layout no -variant mac -option lv3:alt_switch | gzip -9n > "$M/usr/share/kbd/keymaps/xkb/no-mac.map.gz"
say "console keymap no-mac: $(gzip -dc "$M/usr/share/kbd/keymaps/xkb/no-mac.map.gz" | grep -c '^keycode') keycodes, sha256 $(sha256sum "$M/usr/share/kbd/keymaps/xkb/no-mac.map.gz" | cut -c1-16)"
echo KEYMAP=no-mac > "$M/etc/vconsole.conf"
mkdir -p "$M/etc/X11/xorg.conf.d"
printf 'Section "InputClass"\n    Identifier "system-keyboard"\n    MatchIsKeyboard "on"\n    Option "XkbLayout" "no"\n    Option "XkbVariant" "mac"\n    Option "XkbOptions" "lv3:alt_switch"\nEndSection\n' \
    > "$M/etc/X11/xorg.conf.d/00-keyboard.conf"

say "preflight --root (keymap at every layer the root ships)"
bash /media/t6040-image-preflight.sh --root "$M" || { echo "root preflight failed"; exit 1; }

say "finish"
: > "$M/etc/machine-id"
echo arch-tracer-v0 > "$M/etc/wallace-root-profile"
say "fstab: $(grep -v '^#' "$M/etc/fstab" | grep -c . || true) active lines"
say "packages: $(C pacman -Q | wc -l), kernel pkg: $(C pacman -Q linux-aarch64 2>/dev/null || echo none), firmware: $(du -sh "$M/usr/lib/firmware" | cut -f1)"
say "size: $(du -sh "$M" | cut -f1)"
if [ "$MODE" = update ]; then
    # One line per installed package; sha256 of its cached file, or "-" when the
    # version came from the tarball itself (pinned by the tarball sha256).
    echo "==LOCK-BEGIN"
    echo "tarball $TB_NAME $TB_SHA"
    C pacman -Q | while read -r name ver; do
        f=$(ls "$CACHE/pkg/$name-$ver-"*.pkg.tar.* 2>/dev/null | grep -v '\.sig$' | head -1)
        if [ -n "$f" ]; then sha=$(sha256sum "$f" | cut -d' ' -f1); else sha=-; fi
        echo "pkg $name $ver $sha"
    done
    echo "==LOCK-END"
fi
# G16 Mesa (5049, evidence/2026-11-09-t6040-5049-mesa-g16-package.md), only with MESA=aurora.
# After the lock check and the lock print on purpose: the lock stays the stock ALARM set, and
# this swap is an explicit, hash-pinned delta on top. Default off: the Wallace 7.3 daily has
# the GPU on, and with this Mesa Xorg and niri would render on it, which is 5050's attended
# first-render test, not something the daily should do first.
MESA_PKG=mesa-1:26.3.0_devel.20261108.g8ac88a26-1-aarch64.pkg.tar.xz
MESA_SHA=5412308ff05a9e9294e5e791965cf11a91db4f812722254924e90e32728ba743
VKA_PKG=vulkan-asahi-1:26.3.0_devel.20261108.g8ac88a26-1-aarch64.pkg.tar.xz
VKA_SHA=c2e68f4c7c5baf802bdaa8bed87d05549ae9c3ab2ceba232c0a09597c0627c2f
MESA_LLVM=23.1.4-1.1      # llvm-libs the packages were built against (their .BUILDINFO)
EDGE_MESA_PKG=mesa-1:27.0.0_devel.20261217.g39a87856-1-aarch64.pkg.tar.xz
EDGE_MESA_SHA=8cc30cc1a8986d658d92d302191a0dc289cd1302133cc75130c1cbd26f034cc8
EDGE_VKA_PKG=vulkan-aurora-1:27.0.0_devel.20261217.g39a87856-1-aarch64.pkg.tar.xz
EDGE_VKA_SHA=3a868e184abc80a876446ae9eb5aa4c02fa567120b2f624d54f5ecff05c23d16
case "$MESA" in
stock) ;;
aurora)
    say "G16 Mesa (5049) over the stock set"
    # Pairs as separate words: the file names carry the epoch ("1:"), so no ':' packing.
    set -- "$MESA_PKG" "$MESA_SHA" "$VKA_PKG" "$VKA_SHA"
    while [ $# -ge 2 ]; do
        [ -f "/media/mesa-aurora/$1" ] || { echo "MESA=aurora: /media/mesa-aurora/$1 missing (host MESA_AURORA_DIR)"; exit 1; }
        [ "$(sha256sum "/media/mesa-aurora/$1" | cut -d' ' -f1)" = "$2" ] || { echo "sha256 mismatch: $1"; exit 1; }
        shift 2
    done
    llvm=$(C pacman -Q llvm-libs | cut -d' ' -f2)
    [ "$llvm" = "$MESA_LLVM" ] || { echo "MESA=aurora: root has llvm-libs $llvm, the G16 Mesa was built against $MESA_LLVM; rebuild it (scripts/pkg/mesa-aurora/build.sh)"; exit 1; }
    mkdir -p "$M/tmp/mesa-aurora"; cp /media/mesa-aurora/*.pkg.tar.xz "$M/tmp/mesa-aurora/"
    C pacman -U --noconfirm --noprogressbar "/tmp/mesa-aurora/$MESA_PKG" "/tmp/mesa-aurora/$VKA_PKG"
    rm -rf "$M/tmp/mesa-aurora"
    # llvm-libs too: libgallium is built against 23.1.4, a later -Syu must not move it.
    grep -q '^IgnorePkg *= *mesa vulkan-asahi llvm-libs' "$M/etc/pacman.conf" ||
        sed -i '/^\[options\]/a IgnorePkg = mesa vulkan-asahi llvm-libs' "$M/etc/pacman.conf"
    say "mesa now $(C pacman -Q mesa | cut -d' ' -f2), $(C pacman -Q vulkan-asahi)"
    for f in aurora_dri.so asahi_dri.so apple_dri.so asahi_icd.json; do  # apple_dri: the DCP card (kmsro)
        { C pacman -Qlq mesa vulkan-asahi | grep -q "/$f\$"; } || { echo "MESA=aurora: $f not installed"; exit 1; }
    done
    ;;
aurora-edge)
    # Edge Mesa for the edge kernel (aurora-wip 39a87856).
    # Upstream renamed asahi -> aurora: the Vulkan package is vulkan-aurora, ICD aurora_icd.json. Built against
    # ALARM's llvm 23.1.7 (no 23.1.4 toolchain survives); runs on the lock's llvm-libs 23.1.4 (same soname
    # libLLVM.so.23.1, symbol version LLVM_23.1), so ldd must resolve everything below.
    say "edge Mesa (aurora-wip 39a87856) over the stock set"
    set -- "$EDGE_MESA_PKG" "$EDGE_MESA_SHA" "$EDGE_VKA_PKG" "$EDGE_VKA_SHA"
    while [ $# -ge 2 ]; do
        [ -f "/media/mesa-aurora-edge/$1" ] || { echo "MESA=aurora-edge: /media/mesa-aurora-edge/$1 missing (host MESA_EDGE_DIR)"; exit 1; }
        [ "$(sha256sum "/media/mesa-aurora-edge/$1" | cut -d' ' -f1)" = "$2" ] || { echo "sha256 mismatch: $1"; exit 1; }
        shift 2
    done
    llvm=$(C pacman -Q llvm-libs | cut -d' ' -f2)
    [ "$llvm" = "$MESA_LLVM" ] || { echo "MESA=aurora-edge: root has llvm-libs $llvm, want the lock's $MESA_LLVM"; exit 1; }
    mkdir -p "$M/tmp/mesa-aurora-edge"; cp "/media/mesa-aurora-edge/$EDGE_MESA_PKG" "/media/mesa-aurora-edge/$EDGE_VKA_PKG" "$M/tmp/mesa-aurora-edge/"
    C pacman -U --noconfirm --noprogressbar "/tmp/mesa-aurora-edge/$EDGE_MESA_PKG" "/tmp/mesa-aurora-edge/$EDGE_VKA_PKG"
    rm -rf "$M/tmp/mesa-aurora-edge"
    grep -q '^IgnorePkg *= *mesa vulkan-aurora llvm-libs' "$M/etc/pacman.conf" ||
        sed -i '/^\[options\]/a IgnorePkg = mesa vulkan-aurora llvm-libs' "$M/etc/pacman.conf"
    say "mesa now $(C pacman -Q mesa | cut -d' ' -f2), $(C pacman -Q vulkan-aurora)"
    for f in aurora_dri.so asahi_dri.so apple_dri.so aurora_icd.json libvulkan_aurora.so; do
        { C pacman -Qlq mesa vulkan-aurora | grep -q "/$f\$"; } || { echo "MESA=aurora-edge: $f not installed"; exit 1; }
    done
    if C sh -c 'ldd /usr/lib/libgallium-*.so /usr/lib/libvulkan_aurora.so /usr/lib/libEGL_mesa.so.0 /usr/lib/libgbm.so.1' | grep 'not found'; then
        echo "MESA=aurora-edge: unresolved libraries"; exit 1
    fi
    ;;
*) echo "MESA=$MESA: want stock, aurora or aurora-edge"; exit 1 ;;
esac
# Internal-mic beamformer (5057, evidence/2026-11-09-t6040-5057-internal-mics.md), only with MIC_DSP=1.
# Like MESA=aurora: an explicit, hash-pinned delta after the lock check, so the lock stays the ALARM set.
# triforce-lv2 is not in ALARM; wallace-buildhost builds it (scripts/pkg/triforce-lv2/, from asahi-alarm/PKGBUILDs
# 0.3.2) and pins it here together with lv2, its only dependency, so pacman -U needs no repository.
# Fill in the four values below from that build; with MIC_DSP=1 and any of them empty the build stops.
TRIFORCE_PKG=
TRIFORCE_SHA=
LV2_PKG=
LV2_SHA=
case "$MIC_DSP" in
0) ;;
mix)
    say "internal-mic DSP (5057): Aurora's J614 3-mic mix graph + WirePlumber filter for AppleJ614HPAI"
    install -D -m 0644 "$DT/mic-j614-mix.json" "$M/usr/share/wallace-audio/j614/mic.json"
    install -D -m 0644 "$DT/wireplumber-wallace-mic.conf" "$M/etc/wireplumber/wireplumber.conf.d/51-wallace-mic.conf"
    ;;
1)
    say "internal-mic beamformer (5057): triforce-lv2 + WirePlumber filter for AppleJ614HPAI"
    for v in "$TRIFORCE_PKG" "$TRIFORCE_SHA" "$LV2_PKG" "$LV2_SHA"; do
        [ -n "$v" ] || { echo "MIC_DSP=1: TRIFORCE_PKG/TRIFORCE_SHA/LV2_PKG/LV2_SHA not pinned yet"; exit 1; }
    done
    set -- "$TRIFORCE_PKG" "$TRIFORCE_SHA" "$LV2_PKG" "$LV2_SHA"
    while [ $# -ge 2 ]; do
        [ -f "/media/triforce-lv2/$1" ] || { echo "MIC_DSP=1: /media/triforce-lv2/$1 missing (host TRIFORCE_DIR)"; exit 1; }
        [ "$(sha256sum "/media/triforce-lv2/$1" | cut -d' ' -f1)" = "$2" ] || { echo "sha256 mismatch: $1"; exit 1; }
        shift 2
    done
    mkdir -p "$M/tmp/triforce-lv2"; cp "/media/triforce-lv2/$TRIFORCE_PKG" "/media/triforce-lv2/$LV2_PKG" "$M/tmp/triforce-lv2/"
    C pacman -U --noconfirm --noprogressbar "/tmp/triforce-lv2/$LV2_PKG" "/tmp/triforce-lv2/$TRIFORCE_PKG"
    rm -rf "$M/tmp/triforce-lv2"
    install -D -m 0644 "$DT/mic-j614.json" "$M/usr/share/wallace-audio/j614/mic.json"
    install -D -m 0644 "$DT/wireplumber-wallace-mic.conf" "$M/etc/wireplumber/wireplumber.conf.d/51-wallace-mic.conf"
    say "triforce $(C pacman -Q triforce-lv2 | cut -d' ' -f2), lv2 $(C pacman -Q lv2 | cut -d' ' -f2)"
    ;;
*) echo "MIC_DSP=$MIC_DSP: want 0, mix or 1"; exit 1 ;;
esac
# Speakers and camera userland (AV=1). Like MESA: a hash-pinned
# delta after the lock check and the lock print, so the lock stays the ALARM set. Packages from scripts/pkg/av/
# (built on an arm64 host); python-cffi, python-pycparser (the lock lacks them) and spandsp 3.1.2 (pipewire-audio needs
# libspandsp.so.4, the lock has 0.0.6) are ALARM binaries.
# - PipeWire: Aurora's 1.6.12 + patches 1000-1018 (provides pipewire-speaker-graph=3), only the seven splits the
#   lock already has. speakerguardd v2 enables its own units; with no tuning its gate refuses and the amps stay at
#   the kernel floor. aurora-speaker-upgrade downloads Apple's restore image: never enabled here, run by hand.
# - The camera setfile (Apple data, from the build host) goes to /usr/lib/firmware/apple. v4l-utils is in the lock.
AV_PKGS="
alsa-card-profiles-1:1.6.12-1.2-aarch64.pkg.tar.xz 1e1c3d26aae590fd32df5cf8c26c13ddedb3c59ea890ad169ec58e185d1b6835
alsa-ucm-conf-aurora-10.aurora2-15-any.pkg.tar.xz f5efac39eec51638a394fc72ffbe97b738dbb2377392844f427bb332599a7fff
aurora-audio-4.1.aurora2-34.1-any.pkg.tar.xz ced9fbb0a9d5599e22971eacf99ab3baa46d9ccfa48a9f11b722939fdf35c7a6
aurora-speaker-upgrade-0.1-0.57-any.pkg.tar.xz ba3ccf8cd0bb65ff5004871645c3fb4d719b292fd249744f980235692bba4463
libpipewire-1:1.6.12-1.2-aarch64.pkg.tar.xz 6beef50965520483c1e1b60d20023d6dc7e74dac09f9a2bea25c81c2f717cc2c
lzfse-1.0-1-aarch64.pkg.tar.xz e92113ba65626239790919cf8e754c79c5c2be8834cef9d782e58aac7791ad2a
pipewire-1:1.6.12-1.2-aarch64.pkg.tar.xz 14879904aae9f6221f00579993f0f3362734c2b4723e265e5ca06f0e70cf2996
pipewire-alsa-1:1.6.12-1.2-aarch64.pkg.tar.xz 9be5e7a2926da3a34adf192cd414e9ff8988612246ca323688f7671b753376a3
pipewire-audio-1:1.6.12-1.2-aarch64.pkg.tar.xz df746cd2052329949e06d3fc1b5b549dd1e077ea330c4ebc8e0e7b795675d103
pipewire-jack-1:1.6.12-1.2-aarch64.pkg.tar.xz 43b330709cefd0967a1557bf6f48e8a8ed2ca1530c626996c5ba35c5638fce14
pipewire-pulse-1:1.6.12-1.2-aarch64.pkg.tar.xz 224325d2301ca2ea991de98f57bdc45cde6fcfbe5ca0202ede4719375707809b
python-cffi-2.1.1-1-aarch64.pkg.tar.xz 261dad7b3a50cacd4b86eb3494ccccc5f6a6cf99532ab5b5bbbf9445f5afaa63
python-cryptography-51.0.1-1.1-aarch64.pkg.tar.xz 2e1695d6fc206c3f37324053a0cf924b1f040ef7356740ddfea4fe6731eb1737
python-pycparser-3.12-1-any.pkg.tar.xz 9007a087f9d559f05d2b58bc8b70f38e2bf0563c19401486dbc5d8a2d2cff697
spandsp-3.1.2-1-aarch64.pkg.tar.xz 25033aa315856677641e1a880975cf49c4aaeff411f1dcf553500409303c0c97
speakerguardd-v2-1.0.0alpha.2-42.1-aarch64.pkg.tar.xz d54b3e7edb0c19f1d44b7c051cc769bd7dbc22e1461876e51986ee0c84960464
"
case "$AV" in
0) ;;
1)
    say "AV: Aurora PipeWire, speakerguardd v2, aurora-audio, UCM, camera setfile"
    [ "$MIC_DSP" = 0 ] || { echo "AV=1: aurora-audio carries the J614 mic graph (both card ids); want MIC_DSP=0, not $MIC_DSP"; exit 1; }
    [ -n "$(echo $AV_PKGS)" ] || { echo "AV=1: AV_PKGS is not pinned yet"; exit 1; }
    files=""
    for f in $(echo "$AV_PKGS" | awk 'NF {print $1}'); do
        sha=$(echo "$AV_PKGS" | awk -v f="$f" '$1 == f {print $2}')
        [ -f "/media/av/$f" ] || { echo "AV=1: /media/av/$f missing (host AV_DIR)"; exit 1; }
        [ "$(sha256sum "/media/av/$f" | cut -d' ' -f1)" = "$sha" ] || { echo "sha256 mismatch: $f"; exit 1; }
        files="$files /tmp/av/$f"
    done
    mkdir -p "$M/tmp/av"; cp /media/av/*.pkg.tar.* "$M/tmp/av/"
    C pacman -U --noconfirm --noprogressbar $files
    rm -rf "$M/tmp/av"
    sed -i '/^\[options\]/a IgnorePkg = pipewire libpipewire alsa-card-profiles pipewire-alsa pipewire-audio pipewire-jack pipewire-pulse python-cryptography' "$M/etc/pacman.conf"
    C pacman -Q v4l-utils >/dev/null || { echo "AV=1: v4l-utils missing (it comes with the lock)"; exit 1; }
    [ -z "$(C pacman -T 'pipewire-speaker-graph>=3')" ] || { echo "AV=1: no pipewire-speaker-graph>=3"; exit 1; }
    if C sh -c 'ldd /usr/bin/pipewire /usr/bin/wireplumber /usr/lib/libpipewire-0.3.so.0 /usr/lib/spa-0.2/*/*.so /usr/lib/pipewire-0.3/*.so /usr/lib/alsa-lib/*.so /usr/lib/libjack.so.0 /usr/lib/lv2/sgv2.lv2/libsgv2_lv2.so /usr/lib/speakerguardd-v2/speakerguardd /usr/bin/aurora-speaker-tuning /usr/lib/liblzfse.so /usr/lib/python3*/site-packages/cryptography/hazmat/bindings/_rust.abi3.so' | grep 'not found'; then
        echo "AV=1: unresolved libraries"; exit 1
    fi
    C python -I -c 'from cryptography.hazmat.primitives.ciphers.aead import AESGCM; from cryptography.hazmat.primitives.asymmetric import ec' ||
        { echo "AV=1: python-cryptography does not import"; exit 1; }
    # aurora-speaker-upgrade.service must stay off: no unit file enables it, and nothing wants it.
    C systemctl disable aurora-speaker-upgrade.service >/dev/null 2>&1 || true
    [ "$(C systemctl is-enabled aurora-speaker-upgrade.service 2>/dev/null)" = disabled ] || { echo "AV=1: aurora-speaker-upgrade.service is enabled"; exit 1; }
    [ -z "$(find "$M/etc/systemd" "$M/usr/lib/systemd" -path '*.wants/aurora-speaker-upgrade.service')" ] || { echo "AV=1: something wants aurora-speaker-upgrade.service"; exit 1; }
    [ -L "$M/usr/lib/systemd/system/multi-user.target.wants/speakerguardd-v2.service" ] || { echo "AV=1: the speakerguardd-v2 package no longer enables its supervisor"; exit 1; }
    install -D -m 0644 "$DT/wireplumber-wallace-av.conf" "$M/etc/wireplumber/wireplumber.conf.d/99-wallace-av.conf"
    install -D -m 0644 /media/av/isp_2224_01XX.dat "$M/usr/lib/firmware/apple/isp_2224_01XX.dat"
    (cd "$M/usr/lib/firmware" && sha256sum -c /media/av/isp.sha256 >/dev/null) || { echo "AV=1: camera setfile hash"; exit 1; }
    bash /media/t6040-image-preflight.sh --root "$M" || { echo "root preflight failed after AV"; exit 1; }
    say "AV: pipewire $(C pacman -Q pipewire | cut -d' ' -f2), $(C pacman -Q speakerguardd-v2), $(C pacman -Q aurora-audio), setfile $(cut -c1-16 /media/av/isp.sha256)"
    ;;
*) echo "AV=$AV: want 0 or 1"; exit 1 ;;
esac
say "cache disk: $(du -sh "$CACHE" | cut -f1)"
sync
# Anything still running inside the chroot (gpg-agent, keyboxd) keeps /dev busy.
for p in /proc/[0-9]*; do [ "$(readlink "$p/root" 2>/dev/null)" = "$M" ] && kill "${p#/proc/}" 2>/dev/null; done
sleep 1
umount "$M/var/cache/pacman/pkg" "$M/tmp" "$M/run" "$M/sys" "$M/proc" "$M/dev/pts" "$M/dev"
umount "$M" "$CACHE"
e2fsck -fn "$TARGET" >/dev/null
say "e2fsck clean"
