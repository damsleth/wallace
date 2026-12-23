#!/bin/bash
# "wallace software", and "wallace update" with the live mirrors on, in a container with throwaway keys. Needs podman.
#
#   scripts/test-wallace-software.sh       small made-up repositories, no network, 20 s: our packages stay, a program that needs a
#                                          newer library is refused, updates go on, turning it off says what is left
#   scripts/test-wallace-software.sh real <snapshot> <public key>
#                                          real programs from the signed set, the live mirrors and Flathub, in a container of the
#                                          public image's root (IMAGE); 1.5 GB of downloads
set -euo pipefail
if [ ! -e /run/.containerenv ]; then
    HERE=$(cd "$(dirname "$0")" && pwd)
    if [ "${1:-}" = real ]; then
        [ $# = 3 ] || { sed -n '4,9s/^# \{0,1\}//p' "$0" >&2; exit 2; }
        exec podman run --rm --privileged -v "$HERE:/s:ro" -v "$(realpath "$2"):/snap:ro" -v "$(realpath "$3"):/pub:ro" \
            "${IMAGE:?the root.img of a public image, imported with podman import}" bash /s/test-wallace-software.sh real
    fi
    exec podman run --rm --network none -v "$HERE:/s:ro" "${IMAGE:-localhost/wallace-alarm-build:repo20261222}" bash /s/test-wallace-software.sh
fi
export LC_ALL=C
R=/s/pkg/wallace-release/root
fail() { cat /tmp/log; echo "FAIL: $*"; exit 1; }
ok() { echo "ok   $*"; }
w() { wallace "$@" < <(yes 2> /dev/null) > /tmp/log 2>&1; }
p() { pacman --noconfirm "$@" > /tmp/log 2>&1; }
says() { grep -qF -- "$1" /tmp/log || fail "it does not say: $1"; }
has() { [ "$(pacman -Q "$1" 2> /dev/null)" = "$1 $2" ] || fail "$1 is not $2: $(pacman -Q "$1" 2>&1)"; }
no() { ! pacman -Q "$1" > /dev/null 2>&1 || fail "$1 is installed"; }
mkdir -p /t; PATH=/t:$PATH
printf '#!/bin/sh\necho "asked: $*"; [ ! -e /tmp/no ]\n' > /t/gum; chmod +x /t/gum
LIST=/etc/pacman.d/wallace-mirrorlist; REPOS="wallace wallace-core wallace-extra wallace-software"
conf() {  # what build-image writes
    sed -i -E '/^\[(wallace|core)\]/,$d' /etc/pacman.conf
    for r in $REPOS; do printf '[%s]\nSigLevel = Required DatabaseRequired\nInclude = %s\n' $r $LIST; done >> /etc/pacman.conf
}
trust() { pacman-key --add "$1"; pacman-key --lsign-key "$(gpg --show-keys --with-colons "$1" | awk -F: '/^fpr/ {print $10; exit}')"; }

if [ "${1:-}" = real ]; then
    { pacman-key --init; pacman-key --populate archlinuxarm; trust /pub; } > /tmp/log 2>&1 || fail keyring
    mkdir /tmp/srv; for r in $REPOS; do ln -s /snap/$r /tmp/srv/snap-1-$r; done
    (cd /tmp/srv; exec python3 -I -m http.server --bind 127.0.0.1 8000 > /tmp/http 2>&1) &
    conf; echo 'Server = http://127.0.0.1:8000/snap-1-$repo' > $LIST; sed -i 's/^#*DisableSandbox.*//; s/^\[options\]/&\nDisableSandbox/' /etc/pacman.conf
    for i in $(seq 300); do curl -s -o /dev/null http://127.0.0.1:8000/ && break; sleep 0.1; done
    p -Syu || fail "the snapshot does not update this image"     # brings "wallace software" itself
    pacman -Q | sort > /tmp/before; w software; cat /tmp/log
    p -S helix rustup fish || fail "from the tested set"
    helix --version; fish --version; rustup --version 2>&1 | head -1; ok "programs from the tested set"
    w software live on || fail "live on"
    p -S cowsay cmatrix || fail "from the live mirrors"
    cowsay moo | head -2; cmatrix -V; ok "programs from the live mirrors"
    w software; cat /tmp/log; says "not from the tested set: cmatrix cowsay"
    p -Su || fail "-Su"; pacman -Q | sort | comm -23 /tmp/before - > /tmp/log; [ ! -s /tmp/log ] || fail "our packages changed"
    ok "no package of ours changed ($(wc -l < /tmp/before))"
    w software live off; cat /tmp/log; says "no longer updated: cmatrix cowsay"
    w software flatpak || fail flatpak; tail -5 /tmp/log
    flatpak install --system -y --noninteractive flathub "${APP:=org.gnome.clocks}" > /tmp/log 2>&1 || fail "from Flathub"
    flatpak list --columns=ref,origin
    # In a login shell, as after "log out and in again": that is where Aurora's package says which graphics Flatpak takes.
    bash -lc "flatpak run --command=sh $APP -c 'sed -n 1,2p /etc/os-release; cat \${VK_DRIVER_FILES%%:*}'" | tee /tmp/log
    says "library_path" || fail "a Flatpak program does not start"
    [[ $(bash -lc 'echo $XDG_DATA_DIRS') = *flatpak/exports/share:/usr/share/wallace/hidden:* ]] || fail "the launcher would show Flatpak's programs without hiding ours"
    ok "a program from Flathub, with Aurora's graphics in its sandbox"
    echo PASS; exit
fi

# Made-up packages: pkg <repository directory> <name> <version> [<line of .PKGINFO> ...]; what lies in /tmp/x goes in too.
mkdir -p /tmp/x /srv; export GNUPGHOME=/tmp/keys; mkdir -m 700 $GNUPGHOME
for k in wallace alarm; do gpg --batch --quiet --passphrase '' --quick-gen-key "Throwaway $k" ed25519 sign never 2> /dev/null; gpg --export "Throwaway $k" > /tmp/$k.gpg; done
pkg() {
    local d=/srv/$1 n=$2 v=$3; shift 3; mkdir -p "$d" /tmp/x/usr/share/t; echo "$v" > "/tmp/x/usr/share/t/$n"
    { printf 'pkgname = %s\npkgbase = %s\npkgver = %s\npkgdesc = t\nurl = t\nbuilddate = 1\npackager = t\nsize = 1\narch = any\n' "$n" "$n" "$v"; [ $# = 0 ] || printf '%s\n' "$@"; } > /tmp/x/.PKGINFO
    (cd /tmp/x; bsdtar -czf "$d/$n-$v-any.pkg.tar.gz" .PKGINFO usr); rm -rf /tmp/x/usr
}
repo() {  # <directory> <repository> <key>
    (cd "/srv/$1"; rm -f "$2".{db,files}*; for f in *.pkg.tar.gz; do [ "$f" = unsigned-1-1-any.pkg.tar.gz ] || gpg --batch --yes -u "Throwaway $3" --detach-sign "$f"; done
    repo-add -q --include-sigs "$2.db.tar.gz" *.pkg.tar.gz > /dev/null 2>&1; [ "$3" != wallace ] || gpg --batch --yes -u "Throwaway $3" --detach-sign "$2.db")
}
for v in 1 2; do
    pkg snap-2026.12.2$v-wallace-core bar $v-1 "provides = libbar.so=$v-64"
    pkg snap-2026.12.2$v-wallace-extra app $v-1 'depend = bar'
    pkg snap-2026.12.2$v-wallace-software tool $v-1
    pkg snap-2026.12.2$v-wallace wallace-tested-versions $v-1 "conflict = bar>$v-1" "conflict = app>$v-1" "conflict = tool>$v-1"
    for r in $REPOS; do repo snap-2026.12.2$v-$r $r wallace; done
    mkdir -p /srv/channel$v; echo "stable 2026.12.2$v" > /srv/channel$v/stable; gpg --batch -u 'Throwaway wallace' --detach-sign /srv/channel$v/stable
done
pkg core bar 3-1 'provides = libbar.so=3-64'
pkg extra app 9-1 'depend = bar'
pkg extra good 1-1 'depend = bar'
pkg extra unsigned 1-1
pkg extra needsnew 1-1 'depend = bar>=3'
pkg extra needsso 1-1 'depend = libbar.so=3-64'
pkg extra needsold 1-1 'depend = libbar.so=1-64'
mkdir -p /tmp/x/usr/bin; echo 'int f(void) { return 0; }' | gcc -shared -Wl,-soname,libgone.so.9 -o /tmp/libgone.so -x c -
echo 'int f(void); int main(void) { return f(); }' | gcc -o /tmp/x/usr/bin/gone -x c - -x none /tmp/libgone.so
pkg extra gone 1-1
repo core core alarm; repo extra extra alarm

{ pacman-key --init; trust /tmp/wallace.gpg; trust /tmp/alarm.gpg; } > /tmp/log 2>&1 || fail keyring
mkdir -p /etc/wallace; cp -r $R/usr/{bin,lib} /usr/; cp /tmp/wallace.gpg /usr/share/pacman/keyrings/wallace.gpg
printf 'CHANNEL=stable\nPOINTERS=file:///srv/channel2\nPACKAGES=file:///srv\n' > /etc/wallace/update.conf
echo 'Server = file:///srv/snap-2026.12.21-$repo' > $LIST; echo 'Server = file:///srv/$repo' > /etc/pacman.d/mirrorlist
conf; sed -i 's/^#*DisableSandbox.*//; s/^\[options\]/&\nDisableSandbox/' /etc/pacman.conf
rm -rf /var/lib/pacman; mkdir -p /var/lib/pacman/local   # only our made-up packages count as installed

w software || fail state; says "are off"
p -Sy app tool || fail "the tested set"
! p -S good || fail "a live package, though the mirrors are off"
cp /etc/pacman.conf /tmp/conf; touch /tmp/no; w software live on || fail "live on, answered no"; says "not tested with Wallace"; says "asked: confirm --default=no"
cmp -s /tmp/conf /etc/pacman.conf && no wallace-tested-versions || fail "it was turned on without a yes"
rm /tmp/no; ok "off by default; a warning and a question come first"

w software live on || fail "live on"
[ "$(pacman-conf --repo-list | xargs)" = "$REPOS core extra" ] || fail "the order of the repositories"
! pacman-conf | grep -E 'TrustAll|Never' || fail "a signature is not needed"
w status; says "live mirrors of Arch Linux ARM are ON"
p -S good || fail good; p -Su || fail -Su; p -S app || fail app
has good 1-1; has app 1-1; has bar 1-1; ok "on: a live program installs, and our packages stay"
! p -S unsigned || fail "an unsigned package was accepted"; says "unsigned-1-1-any.pkg.tar.gz.sig"; ok "an unsigned live package is refused"
for n in needsnew needsso extra/app; do
    ! p -S $n || fail "$n was accepted"; says "and wallace-tested-versions-1-1 are in conflict"; tail -1 /tmp/log
done
has bar 1-1; has app 1-1; no needsnew; no needsso; ok "a live program that needs a newer library is refused, and says which"

p -S needsold gone || fail needsold
w software; says "not from the tested set: gone good needsold"; says "gone: /usr/bin/gone needs libgone.so.9"; ok "a program whose library is missing is named"
! w update || fail "an update that breaks a live program was not stopped"
says "required by needsold"; says "not from the tested set: gone good needsold"; says "remove it"; says "stays on 2026.12.21"
grep -q 2026.12.21 $LIST && has bar 1-1 || fail "a stopped update changed something"
ok "an update that a live program stops changes nothing, and says what to do"
mv /srv/snap-2026.12.22-wallace-extra /tmp/away; rm -rf /var/lib/pacman/sync
! w update || fail "an update without one of the repositories"
says "stays on 2026.12.21"; ! grep -E "tested set|remove it" /tmp/log || fail "it names what it cannot know"
mv /tmp/away /srv/snap-2026.12.22-wallace-extra; p -Sy || fail -Sy; ok "a download that fails names no package to remove"
p -R needsold gone; rm /srv/extra/good-1-1*; pkg extra good 2-1 'depend = bar'; repo extra extra alarm
w update || fail update
has bar 2-1; has app 2-1; has tool 2-1; has wallace-tested-versions 2-1; has good 2-1; grep -q 2026.12.22 $LIST || fail "the mirror list"
ok "wallace update: ours to the new version, the live program to its newest"
! p -S needsnew || fail "needsnew after the update"; says "bar-3-1 and wallace-tested-versions-2-1"

pacman -S needsnew < <(yes 2> /dev/null) > /tmp/log 2>&1 || fail "the owner's own yes"; has bar 3-1
w software live off || fail "live off"
says "no longer updated: good needsnew"; says "Newer than the tested version: bar"; no wallace-tested-versions
cmp /tmp/conf /etc/pacman.conf || fail "pacman.conf is not as before"
w software; says "are off"; says "not from the tested set: good needsnew"; says "another version than the tested one: bar"
ok "off: it says what is left over"
echo PASS
