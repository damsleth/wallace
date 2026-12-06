#!/usr/bin/env bash
# Distro bake-off yardstick (CJ, 2026-11-06): boot one root disk headless on the
# WALLACE kernel (bundle 2g-rwfi, 16K pages, no initramfs) and measure it the same
# way for every candidate. Writes are discarded (snapshot=on). Needs root ssh with
# a key in the image's authorized_keys.
#
#   scripts/t6040-distro-bakeoff.sh ~/vm/wallace-root-arch.qcow2 arch
#
# Prints one markdown table row and appends it to $RESULTS. Columns:
#   boot_s   QEMU start -> first successful ssh
#   init     PID 1's command name
#   procs    processes after a 30 s settle (comparable across inits, unlike unit counts)
#   failed   failed services by the init's own count
#   ram_mib  MemTotal - MemAvailable after the settle
#   disk_mib used on /
#   idle_cpu QEMU's host CPU time over 60 s of guest idle, as % of one core (battery proxy)
#   ctxt/s   guest context switches per second over the same window
#   16k      getconf PAGESIZE
#   glibc    does a prebuilt vendor binary (Node from nodejs.org, linux-arm64) run?
# Run with nothing else busy on the Mac; host load skews boot_s and idle_cpu.
set -euo pipefail

DISK=${1:?disk image}; LABEL=${2:-$(basename "$DISK" .qcow2)}
BUNDLE=${BUNDLE:-/Volumes/linux/wallace-bundle-2g-rwfi}
PORT=${PORT:-2224}
NODE_VER=${NODE_VER:-v22.21.0}
CACHE=${CACHE:-$HOME/vm/bakeoff}
RESULTS=${RESULTS:-$CACHE/results.md}
W=$(mktemp -d "${TMPDIR:-/tmp}/bakeoff.XXXXXX")
mkdir -p "$CACHE"
gunzip -c "$BUNDLE/Image.gz" > "$W/Image"

NODE_TGZ=$CACHE/node-$NODE_VER-linux-arm64.tar.xz
[ -f "$NODE_TGZ" ] || curl -fsSL -o "$NODE_TGZ" "https://nodejs.org/dist/$NODE_VER/node-$NODE_VER-linux-arm64.tar.xz"
[ -f "$CACHE/node" ] || tar -xJf "$NODE_TGZ" -O "node-$NODE_VER-linux-arm64/bin/node" > "$CACHE/node"

s() { ssh -p "$PORT" -o BatchMode=yes -o ConnectTimeout=3 -o IdentitiesOnly=yes \
        -i "${SSH_KEY:-$HOME/.ssh/id_ed25519}" -o UserKnownHostsFile="$W/kh" \
        -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR root@127.0.0.1 "$@"; }
cpu_s() { ps -o time= -p "$1" | awk -F: '{ if (NF==3) print $1*3600+$2*60+$3; else print $1*60+$2 }'; }

T0=$(date +%s)
qemu-system-aarch64 -M virt,gic-version=3 -accel hvf -cpu host -smp 4 -m 4G -nographic -no-reboot \
    -kernel "$W/Image" -drive "file=$DISK,if=virtio,format=qcow2,snapshot=on" \
    -nic "user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:$PORT-:22" \
    -append "console=ttyAMA0 root=/dev/vda rw rootfstype=ext4" \
    -serial "file:$W/serial.log" -monitor none -display none &
Q=$!
trap 'kill $Q 2>/dev/null; rm -rf "$W"' EXIT

BOOT=timeout
for i in $(seq 1 180); do
    if s true 2>/dev/null; then BOOT=$(( $(date +%s) - T0 )); break; fi
    sleep 1
done
[ "$BOOT" != timeout ] || { echo "no ssh after 180 s; serial tail:" >&2; tr -d '\r' < "$W/serial.log" | tail -20 >&2; exit 1; }
sleep 30

read -r INIT PROCS FAILED RAM DISK PAGE CTXT0 < <(s 'sh -s' <<'EOS'
init=$(cat /proc/1/comm)
procs=$(ls -d /proc/[0-9]* | wc -l)
if command -v systemctl >/dev/null 2>&1 && [ "$init" = systemd ]; then
    failed=$(systemctl --failed --no-legend | wc -l)
elif command -v dinitctl >/dev/null 2>&1; then
    failed=$(dinitctl list 2>/dev/null | grep -ci 'fail')
elif command -v rc-status >/dev/null 2>&1; then
    failed=$(rc-status --crashed 2>/dev/null | grep -c .)
else failed=?; fi
# Plain sh only: minimal roots (Fedora's) ship without awk.
while read -r k v _; do case $k in MemTotal:) t=$v ;; MemAvailable:) a=$v ;; esac; done < /proc/meminfo
ram=$(( (t - a) / 1024 ))
set -- $(df -m / | tail -1); disk=$3
page=$(getconf PAGESIZE 2>/dev/null || echo ?)
ctxt=$(grep '^ctxt' /proc/stat | cut -d' ' -f2)
echo "$init $procs $failed $ram $disk $page $ctxt"
EOS
)
C0=$(cpu_s "$Q"); sleep 60; C1=$(cpu_s "$Q")
CTXT1=$(s "grep '^ctxt' /proc/stat | cut -d' ' -f2")
IDLE=$(awk -v a="$C0" -v b="$C1" 'BEGIN{printf "%.1f%%", (b-a)/60*100}')
CTXTS=$(( (CTXT1 - CTXT0) / 60 ))

scp -q -P "$PORT" -o BatchMode=yes -o IdentitiesOnly=yes -i "${SSH_KEY:-$HOME/.ssh/id_ed25519}" \
    -o UserKnownHostsFile="$W/kh" -o LogLevel=ERROR "$CACHE/node" root@127.0.0.1:/root/bakeoff-node
GLIBC=$(s 'chmod +x /root/bakeoff-node; /root/bakeoff-node -e "process.stdout.write(process.version)" 2>&1 | head -c 60' || true)
case "$GLIBC" in v[0-9]*) GLIBC="yes ($GLIBC)" ;; *) GLIBC="no: ${GLIBC:-no output}" ;; esac

ROW="| $LABEL | $BOOT | $INIT | $PROCS | $FAILED | $RAM | $DISK | $IDLE | $CTXTS | $PAGE | $GLIBC |"
[ -f "$RESULTS" ] || printf '| root | boot_s | init | procs | failed | ram_mib | disk_mib | idle_cpu | ctxt/s | page | glibc binary |\n|---|---|---|---|---|---|---|---|---|---|---|\n' > "$RESULTS"
echo "$ROW" | tee -a "$RESULTS"
