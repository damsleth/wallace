#!/bin/bash
# Offline release keys. Runs on a Mac. Writes the named USB directory and keys.
# wallace-keys.sh create|check|renew|revoke-subkey /Volumes/USB/wallace
# It asks for the passphrase itself, once. A create that was stopped goes on when it is run again.
# renew adds a replacement after revocation, otherwise extends the current subkey.
# Snapshot signing session. Set WALLACE_REPO, OUT and LIST
# to the package repository, new snapshot directory and package list, ORIGINS to the image's origins.txt, and AURORA to
# the release tag it was built with. Unlock in GPG.
# (
#   set -eu -o pipefail
#   KEY=$(cat keys/wallace.fpr)
#   GNUPGHOME=$(mktemp -d /tmp/wallace-sign.XXXXXXXX)
#   export GNUPGHOME
#   trap 'gpgconf --kill all; rm -rf "${GNUPGHOME:?}"' EXIT
#   gpg --import signing.asc   # from your password manager
#   KEYHOME=$GNUPGHOME KEY=$KEY WALLACE_REPO=$WALLACE_REPO AURORA=$AURORA ORIGINS=$ORIGINS scripts/wallace-snapshot-repo.sh build "$OUT" "$LIST"
# )
set -euo pipefail
umask 077
die() { echo "wallace-keys: $*" >&2; exit 1; }
[ $# = 2 ] || die "usage: $0 create|check|renew|revoke-subkey DIRECTORY"
cmd=$1
base=$(cd -P "$(dirname "$2")" && pwd)
name=$(basename "$2")
case $name in ''|.|..|/) die "name a new directory" ;; esac
dir=$base/$name
[ ! -L "$dir" ] || die "refusing a symbolic link"
pub=$(cd "$(dirname "$0")/.." && pwd)/keys
if [ "${WALLACE_KEYS_TEST:-}" = 1 ]; then
    [[ $base =~ ^/private/tmp/wallace-keys\.[a-zA-Z0-9]{8}$ || $base =~ ^/tmp/wallace-keys\.[a-zA-Z0-9]{8}$ ]] ||
        die "test mode requires a temporary wallace-keys directory"
    pub=$dir/public
    ask() { pass=throwaway; }  # Only throwaway keys.
else
    info=$(diskutil info "$(df -P "$base" | awk 'END {print $1}')")
    [[ $base = /Volumes/* && $info =~ Device\ Location:\ +External ]] || die "use a mounted external USB volume"
    [[ $info =~ FileVault:\ +Yes ]] || die "the stick is not encrypted: erase it in Disk Utility as APFS (Encrypted)"
    [ "$(printf %s "$dir" | wc -c)" -le 70 ] || die "the stick's name is too long for gpg-agent's socket: rename it"
    ask() { { IFS= read -r -s -p "$1: " pass && echo; } < /dev/tty > /dev/tty 2>&1 || die "stopped at the passphrase"; }
fi
# Through a pipe, never an argument or a file. gpg's own window asks for it six times and gives up after a minute.
key() { printf '%s\n' "$pass" | gpg --batch --pinentry-mode loopback --passphrase-fd 0 "$@"; }
primary() { gpg --with-colons --list-secret-keys | awk -F: '/^fpr:/ && !seen++ {print $10}'; }
if [ "$cmd" = create ]; then
    [ ! -e "$pub/wallace.fpr" ] || [ -s "$dir/primary" ] || die "public key already exists"
    mkdir -p "$dir/home"
fi
export GNUPGHOME=$dir/home
[ -d "$GNUPGHOME" ] && [ ! -L "$GNUPGHOME" ] || die "missing offline key directory"
trap 'gpgconf --kill all' EXIT
trap 'exit 1' INT TERM HUP
pass=
if [ "$cmd" = create ]; then
    if [ -z "$(primary)" ]; then
        [ ! -s "$dir/primary" ] || die "the key $(cat "$dir/primary") is missing from $GNUPGHOME: use the other copy"
        until ask "New passphrase, 8 characters or more"; new=$pass; ask "The same passphrase again"
            [ "$pass" = "$new" ] && [ ${#pass} -ge 8 ]; do echo "Not the same, or too short. Once more." > /dev/tty; done
        key --quick-generate-key 'Wallace Linux Release Signing' ed25519 cert never
    fi
    primary > "$dir/primary"
fi
fpr=$(cat "$dir/primary")
[[ $fpr =~ ^[A-F0-9]{40}$ ]] || die "missing primary fingerprint"
rev=$GNUPGHOME/openpgp-revocs.d/$fpr.rev
[ -s "$rev" ] || die "missing revocation certificate"
[ ! -e "$pub/wallace.fpr" ] || [ "$(cat "$pub/wallace.fpr")" = "$fpr" ] || die "public key mismatch"
for left in 2 1 0; do
    [ -z "$pass" ] || break
    ask "Passphrase of the release key"
    key --export-secret-keys "$fpr" > /dev/null && break
    pass=
    [ $left != 0 ] || die "wrong passphrase. Nothing has changed: run the same command again"
    echo "Wrong passphrase. Once more." > /dev/tty
done
active() {
    gpg --with-colons --list-keys "$fpr" | awk -F: '
        /^sub:/ { i++; usekey=($2!="r" && $12~/s/); expiry=$7 }
        /^fpr:/ && usekey { print i, $10, expiry; usekey=0 }'
}
sub=$(active)
case $cmd in
    create|renew)
        if [ -z "$sub" ]; then
            key --quick-add-key "$fpr" ed25519 sign 2y
        elif [ "$cmd" = renew ]; then
            read -r _ signing _ <<< "$sub"
            key --quick-set-expire "$fpr" 2y "$signing"
        fi ;;
    revoke-subkey)
        [ -n "$sub" ] || die "no signing subkey"
        read -r index _ <<< "$sub"
        key --no-tty --command-fd 3 --edit-key "$fpr" 3<<END
key $index
revkey
y
1

y
save
END
        [ -z "$(active)" ] || die "revocation failed"
        rm -f "$dir/signing.asc" ;;
    check) ;;
    *) die "unknown command" ;;
esac
if [ "$cmd" != check ]; then
    mkdir -p "$pub"
    echo "$fpr" > "$pub/wallace.fpr"
    gpg --export "$fpr" > "$pub/wallace.gpg.new"
    mv "$pub/wallace.gpg.new" "$pub/wallace.gpg"
    if [ "$cmd" = revoke-subkey ]; then
        echo "Revoked. Run renew, replace signing.asc in the password manager and ship the updated keyring."
        exit
    fi
    read -r _ signing _ <<< "$(active)"
    if [ "$cmd" = renew ] || [ ! -s "$dir/signing.asc" ]; then
        key --armor --export-secret-subkeys "$signing!" > "$dir/signing.asc.new"
        mv "$dir/signing.asc.new" "$dir/signing.asc"
    fi
fi
read -r _ signing expiry <<< "$(active)" || die "no signing subkey"
[ "$(cat "$pub/wallace.fpr")" = "$fpr" ] && gpg --export "$fpr" | cmp - "$pub/wallace.gpg" || die "public key mismatch"
[ -s "$dir/signing.asc" ] || die "missing signing export"
# Check the exported subkey in isolation, including a fresh unlock.
gpgconf --kill all
checkhome=$(mktemp -d "$dir/c.XXXXXX")
GNUPGHOME=$checkhome
trap 'gpgconf --kill all; rm -rf "${GNUPGHOME:?}"' EXIT
key --import "$dir/signing.asc"
gpg --with-colons --list-secret-keys | grep -q '^sec:.*:#:' || die "export contains primary secret"
key -u "$signing!" -o "$GNUPGHOME/test.sig" --detach-sign "$dir/primary"
gpgv --keyring "$pub/wallace.gpg" "$GNUPGHOME/test.sig" "$dir/primary"
echo "$fpr, signing subkey $signing, $(( (expiry - $(date +%s)) / 86400 )) days left."
echo "Store signing.asc in a password manager. Print $rev and keep it safe. Keep the encrypted USB offline."
echo "Publish only $pub/wallace.gpg and wallace.fpr, and copy the fingerprint to the public README."
