#!/usr/bin/env bash
# Offline placement fixtures: fake metadata and files; no disk, image builder or VM access.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/placement-test.XXXXXX")
T=$(cd "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/linux" "$T/home/vm" "$T/bundle"
export PATH="$T/bin:$PATH" HOME="$T/home" L="$T/linux" BUNDLE="$T/bundle"
export SRC="$HOME/vm/source.qcow2" HELPER="$HOME/vm/helper.qcow2" DEST="$L/wallace-home.img"
export FAKE_MOUNT="$L" FAKE_COUNTER="$T/count"
printf source > "$SRC"; printf helper > "$HELPER"; printf live > "$L/wallace-root.img"
printf kernel | gzip > "$BUNDLE/Image.gz"

cat > "$T/bin/diskutil" <<'EOS'
#!/usr/bin/env bash
[ "${FAIL_DISKUTIL:-0}" = 0 ] || exit 1
python3 - <<'PY'
import os, plistlib, sys
count = os.environ['FAKE_COUNTER']
try:
    n = int(open(count).read()) + 1
except FileNotFoundError:
    n = 1
open(count, 'w').write(str(n))
info = {'Content': os.getenv('META_TYPE', 'Microsoft Basic Data'),
        'VolumeName': os.getenv('META_LABEL', 'linux'),
        'FilesystemType': os.getenv('META_FS', 'exfat'),
        'MountPoint': os.getenv('META_MOUNT', os.environ['FAKE_MOUNT']),
        'Mounted': os.getenv('META_MOUNTED', '1') == '1'}
if os.getenv('CHANGE_MOUNT') and n > 1:
    info['MountPoint'] = '/not-the-mount'
plistlib.dump(info, sys.stdout.buffer)
PY
EOS
cat > "$T/bin/qemu-img" <<'EOS'
#!/usr/bin/env bash
case "$1" in
info) echo '{"virtual-size": 1024}' ;;
measure) [ "${FAIL_MEASURE:-0}" = 0 ] || exit 1; echo '{"fully-allocated": 1024}' ;;
convert) for last; do :; done; printf partial > "$last"; [ "${FAIL_CONVERT:-0}" = 0 ] || exit 1; printf converted > "$last" ;;
compare) [ "${FAIL_COMPARE:-0}" = 0 ] ;;
create) prev= last=; for arg; do prev=$last; last=$arg; done; printf new > "$prev" ;;
*) exit 1 ;;
esac
EOS
cat > "$T/bin/qemu-system-aarch64" <<'EOS'
#!/usr/bin/env bash
IFS= read -r command
for arg in "$@"; do
    case "$arg" in *file.filename=*.wallace-*)
        file=${arg#*file.filename=}; file=${file%%,*}; printf updated > "$file" ;;
    esac
done
case "$command" in *job.sh*) marker=JOB_EXIT ;; *) marker=HOME_EXIT ;; esac
printf '%s\n' "${FAKE_MARKER:-$marker=0}"
exit "${FAIL_QEMU:-0}"
EOS
cat > "$T/bin/pgrep" <<'EOS'
#!/usr/bin/env bash
exit 1
EOS
cat > "$T/bin/mkfile" <<'EOS'
#!/usr/bin/env bash
: > "$3"
EOS
cat > "$T/bin/sleep" <<'EOS'
#!/usr/bin/env bash
exit 0
EOS
cat > "$T/bin/df" <<'EOS'
#!/usr/bin/env bash
if [ "${LOW_SPACE:-0}" = 1 ]; then available=0; else available=999999999; fi
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\nfake 999999999 0 %s 0%% /fake\n' "$available"
EOS
cat > "$T/bin/shasum" <<'EOS'
#!/usr/bin/env bash
[ "${FAIL_HASH:-0}" = 0 ] || exit 1
exec /usr/bin/shasum "$@"
EOS
chmod +x "$T/bin/"*

arch() { /bin/bash "$ROOT/scripts/t6040-place-arch-root.sh" > "$T/output" 2>&1; }
home() { /bin/bash "$ROOT/scripts/t6040-make-home-image.sh" > "$T/output" 2>&1; }
reset_fixture() {
    rm -f "$FAKE_COUNTER"
    printf oldarch > "$L/wallace-root-arch.img"
    printf oldhome > "$DEST"
    printf rollback > "$L/wallace-root-arch.prev.img"
}
unchanged() {
    [ "$(cat "$L/wallace-root-arch.img")" = oldarch ]
    [ "$(cat "$DEST")" = oldhome ]
    [ "$(cat "$L/wallace-root-arch.prev.img")" = rollback ]
    [ "$(cat "$L/wallace-root.img")" = live ]
    [ -z "$(find "$L" -name '.wallace-*' -print)" ]
}
reject_both() {
    reset_fixture; if arch; then echo "unexpected Arch success: $1" >&2; cat "$T/output" >&2; exit 1; fi; unchanged
    rm -f "$FAKE_COUNTER"; if home; then echo "unexpected home success: $1" >&2; cat "$T/output" >&2; exit 1; fi; unchanged
}

export META_TYPE=Apple_APFS; reject_both type; unset META_TYPE
export META_LABEL=wrong; reject_both label; unset META_LABEL
export META_FS=apfs; reject_both filesystem; unset META_FS
export META_MOUNT="$T"; reject_both mountpoint; unset META_MOUNT
export META_MOUNTED=0; reject_both unmounted; unset META_MOUNTED
export FAIL_DISKUTIL=1; reject_both diskutil; unset FAIL_DISKUTIL
export LOW_SPACE=1; reject_both space; unset LOW_SPACE
export CHANGE_MOUNT=1; reject_both mount_changed; unset CHANGE_MOUNT
reset_fixture; export FAIL_MEASURE=1; if home; then exit 1; fi; unchanged; unset FAIL_MEASURE
reset_fixture; export FAIL_CONVERT=1; if arch; then exit 1; fi; unchanged; unset FAIL_CONVERT
reset_fixture; export FAIL_COMPARE=1; if arch; then exit 1; fi; unchanged; unset FAIL_COMPARE
reset_fixture; export FAIL_HASH=1; if arch; then exit 1; fi; unchanged; unset FAIL_HASH
export FAIL_QEMU=1; reject_both qemu; unset FAIL_QEMU
export FAKE_MARKER=JOB_EXIT=1; reset_fixture; if arch; then exit 1; fi; unchanged; unset FAKE_MARKER
export FAKE_MARKER=HOME_EXIT=1; reset_fixture; if home; then exit 1; fi; unchanged; unset FAKE_MARKER
export FAKE_MARKER=JOB_EXIT=01; reset_fixture; if arch; then exit 1; fi; unchanged; unset FAKE_MARKER
export FAKE_MARKER=JOB_EXIT=0junk; reset_fixture; if arch; then exit 1; fi; unchanged; unset FAKE_MARKER
reset_fixture; arch; [ "$(cat "$L/wallace-root-arch.img")" = updated ]; [ "$(cat "$L/wallace-root-arch.prev.img")" = rollback ]
reset_fixture; home; [ "$(cat "$DEST")" = updated ]; [ "$(cat "$L/wallace-root.img")" = live ]
reset_fixture; export MERGE=1 DRY=1; home; unchanged; unset MERGE DRY
reset_fixture; rm "$DEST"; home; [ "$(cat "$DEST")" = updated ]
reset_fixture; rm "$DEST"; export FAIL_QEMU=1; if home; then exit 1; fi; [ ! -e "$DEST" ]; unset FAIL_QEMU
reset_fixture; rm "$DEST"; ln -s "$SRC" "$DEST"; if home; then exit 1; fi; [ "$(cat "$SRC")" = source ]; rm "$DEST"
reset_fixture; export META_TYPE=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7; arch; unset META_TYPE
reset_fixture; export DEST="$L/wallace-root.img"; if home; then exit 1; fi; [ "$(cat "$DEST")" = live ]
export DEST="$HOME/vm/wallace-home.qcow2"; printf old > "$DEST"; home; [ "$(cat "$DEST")" = updated ]
echo 'PASS: offline placement guards and transactional replacements'
