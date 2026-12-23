#!/bin/bash
# wallace-passwd in a container, with the real shadow, PAM, gnome-keyring and a LUKS2 disk in a file: as yourself it wants the old
# password and the keyring opens with the new one afterwards; with sudo it does not ask. The disk follows every time, or nothing
# changes; the recovery key stays. Needs podman and the image below, and the network.
set -euo pipefail
if [ ! -e /run/.containerenv ]; then
    cd "$(dirname "$0")/.."
    exec podman run --rm -v "$PWD/scripts:/s:ro" "${1:-localhost/wallace-alarm-build:repo20261222}" bash /s/test-wallace-passwd.sh
fi
pacman -Sy --noconfirm --needed gnome-keyring libsecret sudo dbus cryptsetup > /tmp/pacman.log 2>&1 || { tail /tmp/pacman.log; exit 1; }
fail() { echo "FAIL: $*"; exit 1; }
useradd -m wtest; echo 'wtest:Gammel-hest-7' | chpasswd
echo 'wtest ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/wtest
mkdir -p /etc/wallace; echo OWNER=wtest > /etc/wallace/owner.conf
install -m755 /s/pkg/wallace-release/root/usr/{bin/wallace-passwd,lib/wallace/wallace-rescue} /usr/bin/
install -Dm755 /dev/null /usr/lib/wallace/wallace-home   # an older root: the hash is saved
. /s/pkg/wallace-desktop/wallace-desktop.install; _keyring; _keyring
[ "$(grep -c pam_gnome_keyring /etc/pam.d/passwd)" = 1 ] || fail "the PAM line is not there exactly once"
U=$(id -u wtest); install -d -o wtest -m700 "/run/user/$U"
# <keyring password> <command>: a new session with a new keyring daemon, as after a login
session() { runuser -u wtest -- env -i HOME=/home/wtest USER=wtest PATH=/usr/bin XDG_RUNTIME_DIR="/run/user/$U" P="$1" C="$2" timeout 60 dbus-run-session -- bash -c '
    printf %s "$P" | gnome-keyring-daemon --unlock --components=secrets > /dev/null; sleep 1; eval "$C"; r=$?; pkill -u "$(id -u)" gnome-keyring; exit $r' 2>&1; }
opens() { [ "$(session "$1" 'timeout 5 secret-tool lookup a b' | tail -1)" = hemmelig ]; }
is() { perl -e 'exit !(crypt($ARGV[0], $ARGV[1]) eq $ARGV[1])' "$1" "$(getent shadow wtest | cut -d: -f2)"; }
saved() { [ "$(cat /root/.wallace/wtest.passwd-hash)" = "$(getent shadow wtest | cut -d: -f2)" ]; }

session Gammel-hest-7 'printf hemmelig | secret-tool store --label=x a b' || fail "no keyring to test with"
opens Gammel-hest-7 || fail "the keyring does not open with its own password"
! opens Feil-hest-7 || fail "the keyring opens with a wrong password: this test proves nothing"

! session Gammel-hest-7 'printf "Feil-hest-7\nNy-hest-88\nNy-hest-88\n" | wallace-passwd' > /tmp/wrong || fail "a wrong old password was accepted"
is Gammel-hest-7 || fail "a wrong old password changed something"
[ ! -e /root/.wallace/wtest.passwd-hash ] || fail "a refused change was saved"

session Gammel-hest-7 'printf "Gammel-hest-7\nNy-hest-88\nNy-hest-88\n" | wallace-passwd' > /tmp/out || { cat /tmp/out; fail "the change was refused"; }
is Ny-hest-88 && saved || fail "the login password was not changed or not saved"
opens Ny-hest-88 || fail "the keyring did not follow"
! opens Gammel-hest-7 || fail "the keyring still opens with the old password"

session Ny-hest-88 'printf "Glemt-hest-9\nGlemt-hest-9\n" | sudo wallace-passwd' > /tmp/out || { cat /tmp/out; fail "sudo: refused"; }
is Glemt-hest-9 && saved || fail "sudo: not changed or not saved"

passwd -d wtest > /dev/null
session x 'printf "Forste-hest-1\nForste-hest-1\n" | wallace-passwd' > /tmp/out || { cat /tmp/out; fail "without a password: refused"; }
is Forste-hest-1 && saved || fail "without a password: not changed or not saved"
# The disk. Slots as Aurora's setup leaves them: the password in 1, the recovery key in 2.
D=/root/disk.img; REC=AB23-CD45-EF67-GH89-JKLM-NPQR; truncate -s 32M $D
mv /usr/bin/cryptsetup /usr/bin/cryptsetup.real   # with a cheap key derivation: the real one takes seconds for every key
printf '#!/bin/sh\ncase "$1" in luks[FAC]*) set -- "$@" --pbkdf pbkdf2 --pbkdf-force-iterations 1000 ;; esac\nexec cryptsetup.real "$@"\n' > /usr/bin/cryptsetup; chmod 755 /usr/bin/cryptsetup
printf %s Forste-hest-1 | cryptsetup luksFormat -q --type luks2 --key-slot 1 --key-file=- $D
printf %s $REC | cryptsetup luksAddKey -q --key-slot 2 --key-file <(printf %s Forste-hest-1) $D -
printf '#!/bin/sh\necho /dev/mapper/root btrfs\necho %s crypto_LUKS\n' $D > /usr/bin/lsblk; printf '#!/bin/sh\necho /dev/mapper/root\n' > /usr/bin/findmnt
in_slot() { printf %s "$2" | cryptsetup open --test-passphrase --key-slot "$1" --key-file=- $D 2> /dev/null; }
disk_is() { in_slot 1 "$1" && in_slot 2 $REC && [ "$(cryptsetup luksDump $D | grep -c '^  [0-9]*: luks2')" = 2 ]; }
disk_is Forste-hest-1 || fail "no disk to test with"
sum() { sha256sum < $D; }

s=$(sum)
! session Forste-hest-1 'printf "Feil-hest-7\nAndre-hest-2\nAndre-hest-2\nFeil-hest-7\n" | wallace-passwd' > /tmp/wrong || fail "disk: a wrong password was accepted"
[ "$(sum)" = "$s" ] && is Forste-hest-1 || fail "disk: a wrong password changed something"
! session Forste-hest-1 'printf "Forste-hest-1\nAndre-hest-2\nAndre-hest-3\n" | wallace-passwd' > /tmp/wrong || fail "disk: two different new ones were accepted"
[ "$(sum)" = "$s" ] || fail "disk: two different new ones changed it"
session Forste-hest-1 'printf "Forste-hest-1\nØl-hest @2\nØl-hest @2\n" | wallace-passwd' > /tmp/out || { cat /tmp/out; fail "disk: the change was refused"; }
is 'Øl-hest @2' && disk_is 'Øl-hest @2' && ! in_slot 1 Forste-hest-1 || fail "disk: account and disk are not both changed"

# The account refuses: the disk goes back.
mv /etc/pam.d/passwd /tmp/pam; printf 'password required pam_deny.so\n' > /etc/pam.d/passwd
! session x 'printf "Øl-hest @2\nTredje-hest-3\nTredje-hest-3\n" | wallace-passwd' > /tmp/wrong || fail "disk: a refused change was reported as done"
mv /tmp/pam /etc/pam.d/passwd
is 'Øl-hest @2' && disk_is 'Øl-hest @2' || fail "disk: the account refused and the disk did not go back"

# Forgotten: only the recovery key helps.
! session x 'printf "Fjerde-hest-4\nFjerde-hest-4\nfeil\n" | sudo wallace-passwd' > /tmp/wrong || fail "forgotten: went on without the recovery key"
is 'Øl-hest @2' && disk_is 'Øl-hest @2' || fail "forgotten: changed without the recovery key"
session x "printf 'Fjerde-hest-4\nFjerde-hest-4\n$REC\n' | sudo wallace-passwd" > /tmp/out || { cat /tmp/out; fail "forgotten: the recovery key was refused"; }
is Fjerde-hest-4 && disk_is Fjerde-hest-4 || fail "forgotten: account and disk are not both changed"

# The two have come apart: "passwd" alone changes only the account.
echo 'wtest:Femte-hest-5' | chpasswd
session x 'printf "Femte-hest-5\nSjette-hest-6\nSjette-hest-6\nFjerde-hest-4\n" | wallace-passwd' > /tmp/out || { cat /tmp/out; fail "apart: refused"; }
is Sjette-hest-6 && disk_is Sjette-hest-6 || fail "apart: not together again"

# Forgotten, from the rescue entry: as root, without any password. Enter alone goes on to the login.
s=$(sum); echo | wallace-rescue > /tmp/out 2>&1 && [ "$(sum)" = "$s" ] && is Sjette-hest-6 || fail "rescue: Enter changed something"
printf 'new\nTyv-hest-66\nTyv-hest-66\nTyv-hest-66\n\n' | wallace-rescue > /tmp/wrong 2>&1 || true
[ "$(sum)" = "$s" ] && is Sjette-hest-6 || fail "rescue: a new password without the recovery key"
printf 'new\nSyvende-hest-7\nSyvende-hest-7\nfeil\nnew\nSyvende-hest-7\nSyvende-hest-7\nab23cd45ef67gh89jklmnpqr\n' | wallace-rescue > /tmp/out 2>&1 || true
is Syvende-hest-7 && disk_is Syvende-hest-7 || { cat /tmp/out; fail "rescue: the recovery key in small letters was refused"; }
printf '#!/bin/sh\necho /dev/vda btrfs\n' > /usr/bin/lsblk   # no encryption: nothing would ask for the key
printf 'new\nTyv-hest-66\nTyv-hest-66\n' | wallace-rescue > /tmp/out 2>&1 || true
[ ! -s /tmp/out ] && is Syvende-hest-7 || fail "rescue: on a disk without encryption it changed the password"
echo "PASS: asks for the old password, the keyring follows, sudo and a first password do not ask, the disk follows or nothing changes; rescue wants the recovery key"
