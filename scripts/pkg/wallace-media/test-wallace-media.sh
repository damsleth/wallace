#!/usr/bin/env bash
# Self-test of wallace-camera on a fake machine: test-wallace-media.sh <package root>. The release's kernel (camera ready at
# boot) and the lab's (off until "on"). Touches no device.
set -euo pipefail
R=$(cd "$1" && pwd); T=$(mktemp -d); T=$(cd "$T" && pwd -P); trap 'rm -rf "$T"' EXIT
mkdir -p "$T"/{bin,usr/bin,usr/lib/wallace}
for f in usr/bin/wallace-camera usr/lib/wallace/media-lib; do
    sed -E "s,([ =])/(sys|proc|usr/lib)/,\\1$T/\\2/,g" "$R/$f" > "$T/$f"
done
stub() { printf '#!/bin/sh\n%s\n' "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }
stub id 'echo 0'; for c in dmesg mountpoint sleep; do stub $c :; done
stub systemctl "echo \"\$*\" >> $T/calls"
stub modprobe "echo \"modprobe \$*\" >> $T/calls; [ ! -e $T/works ] || mkdir -p $T/sys/class/video4linux/video7/device; ln -s /x/\$(cat $T/works) $T/sys/class/video4linux/video7/device/driver"
stub timeout 'shift; exec "$@"'; stub ffmpeg 'printf "\\170"'
sed -i.bak 's,readlink -f,readlink,' "$T/usr/lib/wallace/media-lib"   # the fake driver link points nowhere
node() { mkdir -p "$T/proc/device-tree/$1"; printf '%s\0' "$2" > "$T/proc/device-tree/$1/status"; }
fresh() { rm -rf "$T"/{sys,proc,calls,works}; mkdir -p "$T/sys/class/video4linux"; : > "$T/calls"; }
video() { mkdir -p "$T/sys/class/video4linux/video0/device"; ln -s "/x/$1" "$T/sys/class/video4linux/video0/device/driver"; }
arm() { mkdir -p "$T/sys/kernel/debug/wallace-arm"; echo off > "$T/sys/kernel/debug/wallace-arm/camera"; }
# want <exit code> <text that must be in the output> <calls that must have been made> command...
want() {
    local code=$1 text=$2 calls=$3 out rc=0; shift 3
    out=$(PATH="$T/bin:$PATH" bash "$T/usr/bin/$1" "$2" 2>&1) || rc=$?
    [ $rc = "$code" ] && [[ $out == *"$text"* ]] && [ "$(paste -sd, "$T/calls")" = "$calls" ] ||
        { echo "FAIL: $* -> $rc (want $code, '$text', calls '$calls')"; echo "$out"; cat "$T/calls"; exit 1; }
}
# the release's kernel, camera ready
fresh; video apple-isp; node isp@580000000 okay
want 0 "camera    ready" "" wallace-camera status
want 0 "/dev/video0" "" wallace-camera on
want 0 "mean brightness 120" "" wallace-camera test
want 1 "enable does nothing here" "" wallace-camera enable
want 1 "disable does nothing here" "" wallace-camera disable
# ... left off by the boot loader, or failed
fresh; node isp@580000000 disabled
want 0 "camera    the boot loader left the camera off" "" wallace-camera status
for c in on test enable disable; do want 1 "STOP: the boot loader left the camera off" "" wallace-camera $c; done
fresh; node isp@580000000 okay; want 1 "the camera did not start" "" wallace-camera on
# the lab's kernel
fresh; arm; echo apple-isp > "$T/works"
want 0 "camera    off" "is-enabled wallace-camera.service" wallace-camera status; : > "$T/calls"
want 0 "the camera is ready" "modprobe apple-isp" wallace-camera on
[ "$(cat "$T/sys/kernel/debug/wallace-arm/camera")" = 1 ] || { echo "FAIL: on did not arm"; exit 1; }
want 0 "" "modprobe apple-isp,enable wallace-camera.service" wallace-camera enable
want 0 "off from the next boot" "modprobe apple-isp,enable wallace-camera.service,disable wallace-camera.service" wallace-camera disable
fresh; arm; want 1 "no camera device" "modprobe apple-isp" wallace-camera on
echo "wallace-camera: self-test passed"
