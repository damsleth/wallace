#!/usr/bin/env bash
# Shared Mac-side image placement checks. Sourced by the image writers.

placement_guard() {
    local dir=$1
    [ -d "$dir" ] && [ ! -L "$dir" ] || { echo "refusing: invalid mountpoint $dir" >&2; return 1; }
    dir=$(cd "$dir" && pwd -P)
    diskutil info -plist "$dir" | python3 -c '
import plistlib, sys
try:
    info = plistlib.loads(sys.stdin.buffer.read())
    valid = (info.get("Content") in ("Microsoft Basic Data", "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7")
             and info.get("VolumeName") == "linux"
             and str(info.get("FilesystemType", "")).lower() == "exfat"
             and info.get("MountPoint") == sys.argv[1]
             and info.get("Mounted", True) is True)
except (ValueError, KeyError, TypeError):
    info, valid = {}, False
if not valid:
    sys.exit("refusing: destination is not the mounted exFAT linux GPT partition: " + repr(info))
' "$dir"
}

placement_space() {
    local dir=$1 bytes=$2
    df -Pk "$dir" | awk -v bytes="$bytes" 'NR == 2 { if ($4 * 1024 >= bytes) ok = 1 } END { if (!ok) { print "refusing: insufficient free space for staged image" > "/dev/stderr"; exit 1 } }'
}
