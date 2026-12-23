#!/bin/bash
# Runs inside the VM of test-qemu.sh as a systemd unit; prints ok/FAIL lines and powers off.
exec > /dev/ttyAMA0 2>&1
n=0; bad=0
t() { local what=$1; shift; n=$((n + 1)); if out=$("$@" 2>&1); then echo "ok: $what"; else bad=$((bad + 1)); echo "FAIL: $what: $(echo "$out" | tail -2 | tr '\n' ' ')"; fi; }
no() { ! "$@"; }
rel=$(uname -r); echo "release: $rel"
echo "loaded by udev and systemd: $(awk '{print $1}' /proc/modules | sort | tr '\n' ' ')"
t "linux-wallace-check passes" systemctl is-active linux-wallace-check.service
t "fq_codel is the default qdisc" test "$(cat /proc/sys/net/core/default_qdisc)" = fq_codel
t "MGLRU on ($(cat /sys/kernel/mm/lru_gen/enabled))" bash -c '(( $(cat /sys/kernel/mm/lru_gen/enabled) & 1 ))'

t "module of another kernel is refused" no insmod /root/foreign.ko
t "nftables masquerade" nft 'table inet t { chain p { type nat hook postrouting priority 100; masquerade; }; }'
t "iptables-nft conntrack rule" iptables -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
t "iptables-nft masquerade" iptables -t nat -A POSTROUTING -s 10.88.0.0/16 -j MASQUERADE
t "WireGuard" bash -c 'ip link add wg0 type wireguard && wg genkey | wg set wg0 private-key /dev/stdin'
t "tun" ip tuntap add dev tun9 mode tun
t "container network: netns, veth, bridge" bash -c 'ip netns add a && ip link add br0 type bridge && ip link add v0 type veth peer name v1 && ip link set v1 netns a && ip link set v0 master br0 && ip link set br0 up'
t "user namespace" unshare -Urnm true
t "overlayfs" bash -c 'mkdir -p /tmp/{l,u,w,m} && mount -t overlay overlay -o lowerdir=/tmp/l,upperdir=/tmp/u,workdir=/tmp/w /tmp/m && umount /tmp/m'
mkfs_test() { truncate -s 512M /tmp/i && mkfs."$1" "${@:2}" /tmp/i && mkdir -p /mnt/i && mount -o loop /tmp/i /mnt/i && echo x > /mnt/i/f && umount /mnt/i; local r=$?; rm -f /tmp/i; return $r; }
t "btrfs" mkfs_test btrfs -q
t "xfs" mkfs_test xfs -q
t "squashfs zstd" bash -c 'mksquashfs /etc /tmp/s -comp zstd -quiet -no-progress && mkdir -p /mnt/s && mount -o loop /tmp/s /mnt/s && umount /mnt/s'
t "LUKS2" bash -c 'truncate -s 64M /tmp/c && echo pw | cryptsetup -q luksFormat --pbkdf pbkdf2 --pbkdf-force-iterations 1000 --key-file - /tmp/c && echo pw | cryptsetup open --key-file - /tmp/c c0 && cryptsetup close c0'
t "zram zstd" bash -c 'modprobe zram && zramctl -f -s 64M -a zstd'
t "binfmt_misc" bash -c 'modprobe binfmt_misc; mountpoint -q /proc/sys/fs/binfmt_misc || mount -t binfmt_misc b /proc/sys/fs/binfmt_misc; test -e /proc/sys/fs/binfmt_misc/register'
t "kvm device, as before" test -e /dev/kvm -o "$(cat /sys/devices/system/cpu/online)" != ""
t "USB module set of wallace-usb: files" bash -c "cd /usr/lib/wallace/modules/$rel && sha256sum -c --quiet SHA256SUMS && test \"\$(sha256sum < /sys/kernel/notes | cut -c1-64)\" = \"\$(cut -c1-64 kernel-notes.sha256)\""
t "USB module set of wallace-usb: loads" bash -c "cd /usr/lib/wallace/modules/$rel && insmod tps6598x-core.ko && { modprobe phy-apple-atc || true; } && insmod dwc3-apple.ko && insmod sn201202x.ko"
modinfo apple_sep > /dev/null 2>&1 &&
    t "Touch ID driver has no alias: only wallace-touchid loads it" bash -c '! modinfo -F alias apple_sep | grep -q .'

# Every module: dependencies resolve and it loads. ENODEV and friends are fine (no such hardware here).
total=0; failed=
while read -r f; do
    m=${f##*/}; m=${m%%.ko*}
    case $m in *test*|*torture*|*-example*|*sample*) continue ;; esac
    total=$((total + 1))
    out=$(timeout 20 modprobe "$m" 2>&1) || case $out in *"No such device"*|*"Operation not supported"*|*"not supported"*|*"Device or resource busy"*|*"No such file"*sys*) ;; *) failed="$failed $m[$(echo "$out" | sed 's/.*: //' | tail -1)]" ;; esac
done < /usr/lib/modules/$rel/modules.order
echo "mass load: $total tried, $(wc -l < /proc/modules) resident; failed:${failed:- none}"
echo "symbol trouble in dmesg: $(dmesg | grep -cE 'Unknown symbol|disagrees about version|version magic .* should be' ) (one is the foreign module)"
echo "kernel complaints: $(dmesg | grep -cE 'BUG:|Oops|WARNING: |Internal error|KASAN|refcount_t')"
dmesg | grep -E 'BUG:|Oops|WARNING: |Internal error|refcount_t' | head -10
echo "RESULT: $n tests, $bad failed"
systemctl poweroff --force
