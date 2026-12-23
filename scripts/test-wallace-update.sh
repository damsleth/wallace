#!/usr/bin/env bash
# Test of "wallace update" in QEMU, on an Apple silicon Mac (hvf and podman): from one signed snapshot to the next over
# local HTTP.
#
#   scripts/test-wallace-update.sh       OLD, NEW: two kernels, as in test-wallace-snapshot-boot.sh. KEEP=1 uses the disk of the last run again (after a change in the test only)
#
# The disk is that of test-wallace-snapshot-boot.sh, the two snapshots are made by wallace-snapshot-repo.sh. Three keys are made
# for it in a temporary directory, which is deleted at the end: Wallace's (a signing subkey, as in a release), the same one
# revoked, and one of a stranger whom pacman trusts. What is tested is in test-wallace-update.py.
#
# Writes only to WORK (default ~/wallace-build/wallace-snapshot-test; 3 GB) and the temporary directory.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
export WORK=${WORK:-$HOME/wallace-build/wallace-snapshot-test}
export TAG=${TAG:-localhost/wallace-alarm-build:repo20261222} CACHE=$WORK/cache
[ "${KEEP:-0}" = 1 ] && [ -f "$WORK/update.img" ] || "$HERE/test-wallace-snapshot-boot.sh" --disk "$WORK/update.img"

T=$(mktemp -d)
K=$(mktemp -d /tmp/wallace-update.XXXXXXXX)
trap 'GNUPGHOME=$K gpgconf --kill all; rm -rf "${K:?}" "${T:?}"' EXIT
mkdir "$T/serve"
podman run --rm -i --network none -v "$T:/t" -v "$WORK/pkgs:/pkgs:ro" "$TAG" bash -s > "$T/log" 2>&1 <<'E' || { tail -20 "$T/log"; exit 1; }
set -euo pipefail
for v in 1:old 2:new; do
    d=/t/own${v%:*}; mkdir "$d"
    cp /pkgs/wallace-{release,demo}-${v%:*}-* /pkgs/wallace-branding-1-* /pkgs/linux-wallace-common-* "/pkgs/${v#*:}"/* "$d"
    cd "$d"; repo-add wallace.db.tar.gz *.pkg.tar.*; rm wallace.db wallace.files
    mv wallace.db.tar.gz wallace.db; mv wallace.files.tar.gz wallace.files; sha256sum * > SHA256SUMS
done
E
export GNUPGHOME=$K
new() { printf '\n' | gpg --batch --pinentry-mode loopback --passphrase-fd 0 --quick-gen-key "Throwaway $1" ed25519 "$2" never; gpg --list-keys --with-colons "Throwaway $1" | awk -F: '/^fpr/ {print $10; exit}'; }
W=$(new wallace cert | tail -1); X=$(new stranger sign | tail -1)
printf '\n' | gpg --batch --pinentry-mode loopback --passphrase-fd 0 --quick-add-key "$W" ed25519 sign never
gpg --export "$W" > $T/serve/wallace.gpg; gpg --export "$X" > $T/serve/stranger.gpg

pointer() {  # <directory> <key, or none> <line>
    mkdir "$T/serve/$1"; echo "$3" > "$T/serve/$1/stable"
    [ "$2" = none ] || gpg --batch --detach-sign -u "$2" -o "$T/serve/$1/stable.sig" "$T/serve/$1/stable"
}
pointer first "$W" 'stable 2026.12.20'
pointer second "$W" 'stable 2026.12.21'
pointer older "$W" 'stable 2026.12.19'
pointer unsigned none 'stable 2026.12.21'
pointer altered "$W" 'stable 2026.12.20'; echo 'stable 2026.12.21' > $T/serve/altered/stable
pointer stranger "$X" 'stable 2026.12.21'
pointer edge "$W" 'edge 2026.12.21'
pointer path "$W" 'stable ../../elsewhere'
pointer absent "$W" 'stable 2026.12.22'

echo bash > "$T/list"; KEY=$W
for v in 1 2; do
    KEYHOME=$K KEY=$KEY WALLACE_REPO=$T/own$v "$HERE/wallace-snapshot-repo.sh" build "$T/snap$v" "$T/list" > "$T/log$v" 2>&1 || { tail -20 "$T/log$v"; exit 1; }
    for r in wallace wallace-core wallace-software; do ln -s "$T/snap$v/$r" "$T/serve/snap-2026.12.$((19 + v))-$r"; done
done
printf 'key 1\nrevkey\ny\n1\n\ny\nsave\n' | gpg --no-tty --command-fd 0 --status-fd 1 --pinentry-mode loopback --passphrase-fd 3 3<<< '' --edit-key "$W"
gpg --list-keys --with-colons "$W" | grep -q '^sub:r'; gpg --export "$W" > $T/serve/revoked.gpg

python3 -IB "$HERE/test-wallace-update.py" "$WORK" "$T/serve"
