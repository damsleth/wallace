#!/bin/bash
# scripts/test-wallace-keys.sh — offline Mac and Arch rehearsal. Writes only a temporary directory and container.
set -euo pipefail
cd "$(dirname "$0")"
T=$(mktemp -d /tmp/wallace-keys.XXXXXXXX)
export WALLACE_KEYS_TEST=1
cleanup() {
    for home in "$T"/*/home; do
        [ ! -d "$home" ] || GNUPGHOME=$home gpgconf --kill all
    done
    rm -rf "${T:?}"
    [ -z "${D:-}" ] || rm -rf "${D:?}"
}
D=
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
D=$(mktemp -d)  # Podman shares the Mac user temporary directory, not /tmp.
echo 'stable 2026.12.22' > "$D/stable"
tar -czf "$D/wallace.db" -T /dev/null
keys() { /bin/bash ./wallace-keys.sh "$1" "$T/${2:-a}" > "$T/log" 2>&1 || { cat "$T/log"; exit 1; }; echo "ok $1 ${2:-a}"; }
sign() {
    export GNUPGHOME=$T/$1/home
    for f in stable wallace.db; do
        printf 'throwaway\n' | gpg --batch --pinentry-mode loopback --passphrase-fd 0 -o "$D/$f.$2" --detach-sign "$D/$f"
    done
    gpgconf --kill all
}
if ./wallace-keys.sh check "$PWD/example" 2>"$T/log"; then exit 1; fi
grep -q 'test mode requires' "$T/log"; echo 'ok test guard'
keys create
keys check
keys renew
cp "$T/a/public/wallace.gpg" "$D/old.gpg"
GNUPGHOME=$T/a/home gpg --armor --export > "$D/armor"
sign a old
keys create b
sign b stranger
keys revoke-subkey
keys renew
sign a new
cp "$T/a/public/wallace.gpg" "$D/new.gpg"
cp -R pkg/wallace-keyring "$D/pkg"
cp pkg/wallace-release/root/usr/lib/wallace/cmd/update "$D/update"
podman run --name "wallace-keys-$$" --rm -i --network none -v "$D:/data:ro" "${TAG:-localhost/wallace-alarm-build:repo20261222}" bash -s <<'ARCH'
set -eEuo pipefail
trap 'tail -25 /tmp/log' ERR
cp -R /data/pkg /tmp/build
chown -R build /tmp/build
cd /tmp/build
build() {
    su -s /bin/bash build -c "WALLACE_PKGVER=$1 WALLACE_TEST_KEY=$2 makepkg -f --nodeps --noconfirm" >/tmp/log 2>&1
}
if build 1 ''; then exit 1; fi
grep -q 'to supply .*wallace.gpg' /tmp/log; echo 'ok missing key'
if build 1 /data/armor; then exit 1; fi
grep -q 'binary public key' /tmp/log; echo 'ok armor'
pacman-key --init >/tmp/log 2>&1
mkdir -p /etc/wallace /tmp/repo
cd /tmp/repo
cp /data/{stable,wallace.db} .
echo 'Server = file:///tmp/snap-2026.12.21-$repo' > /etc/pacman.d/wallace-mirrorlist
printf 'CHANNEL=stable\nPOINTERS=file:///tmp/repo\n' > /etc/wallace/update.conf
cat >/tmp/conf <<'CONF'
[options]
Architecture = auto
[wallace]
SigLevel = Required DatabaseRequired
Server = file:///tmp/repo
CONF
install_ring() {
    (cd /tmp/build && build "$1" "/data/$2.gpg")
    pacman -U --noconfirm /tmp/build/wallace-keyring-"$1"-*.pkg.tar.* >/tmp/log 2>&1
    cmp /usr/share/pacman/keyrings/wallace.gpg "/data/$2.gpg"
    echo "ok installed $2"
}
verify() {
    cp "/data/wallace.db.$1" wallace.db.sig
    cp "/data/stable.$1" stable.sig
    mkdir "/tmp/db-$1-$2"
    if pacman --dbpath "/tmp/db-$1-$2" --config /tmp/conf -Sy --noconfirm >/tmp/log 2>&1; then
        [ "$2" = accept ]
    else
        [ "$2" = reject ]; grep -Ei 'signature|key .*unknown' /tmp/log
    fi
    echo "ok database $2 $1"
    if bash /data/update --check >/tmp/log 2>&1; then
        [ "$2" = accept ]; grep -q '2026.12.22 available' /tmp/log
    else
        [ "$2" = reject ]; grep -q 'not signed by Wallace' /tmp/log
    fi
    echo "ok pointer $2 $1"
}
install_ring 1 old
verify old accept
verify stranger reject
install_ring 2 new
verify old reject
verify new accept
ARCH
