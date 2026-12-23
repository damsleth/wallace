#!/usr/bin/env bash
# Test of wallace-snapshot-repo.sh, on a Mac with podman and a throwaway key.
#
#   scripts/test-wallace-snapshot.sh            faults: a small snapshot, then one planted fault at a time (needs the mirror)
#   PUBKEY=<file> scripts/test-wallace-snapshot.sh install <snapshot> <list>
#     install the names in <list>, and the snapshot's [wallace] if it has one, into an empty root over local HTTP, in a
#     container without network, with "SigLevel = Required DatabaseRequired"
#   CACHE=<dir>          as in wallace-snapshot-repo.sh
#   WALLACE_SKIP="..."   [wallace] packages not to install
#
# Writes only to a temporary directory and CACHE; key and copies are deleted at the end. Exit 0: all passed.
set -euo pipefail
S=$(cd "$(dirname "$0")" && pwd)/wallace-snapshot-repo.sh
TAG=${TAG:-localhost/wallace-alarm-build:repo20261222}
cp=(cp); [ "$(uname)" != Darwin ] || cp=(cp -c)

install_set() {  # install_set <snapshot> <list> <public key>
    # The new root is in memory (at most 6 GB) and the downloads on the Mac: podman's own disk is small and shared.
    local d rc=0; d=$(mktemp -d "${TMPDIR:-/tmp}/snapshot-root.XXXXXX")
    podman run --rm -i --network none --cap-add SYS_ADMIN --security-opt unmask=ALL --tmpfs /new:rw,exec,suid,dev,size=6g,mode=755 \
        -e SKIP="${WALLACE_SKIP:-}" -v "$d:/w" \
        -v "$1:/srv/snap:ro" -v "$2:/list:ro" -v "$3:/pub:ro" "$TAG" bash -s <<'E' || rc=$?
set -euo pipefail
G=/run/keys; mkdir -m 700 $G
fpr=$(gpg --show-keys --with-colons /pub 2>/dev/null | awk -F: '/^fpr/ {print $10; exit}')
{ pacman-key --gpgdir $G --init; pacman-key --gpgdir $G --populate archlinuxarm
  pacman-key --gpgdir $G --add /pub; pacman-key --gpgdir $G --lsign-key "$fpr"; } > /tmp/log 2>&1 || { cat /tmp/log; exit 1; }
printf '[options]\nArchitecture = aarch64\nDisableSandbox\nParallelDownloads = 4\nGPGDir = %s\nSigLevel = Required DatabaseRequired\n' $G > /tmp/conf
for r in wallace wallace-core wallace-extra wallace-software; do [ ! -d /srv/snap/$r ] || printf '[%s]\nServer = http://127.0.0.1:8000/$repo\n' $r >> /tmp/conf; done
(cd /srv/snap; exec python3 -I -m http.server --bind 127.0.0.1 8000 > /tmp/http 2>&1) &
for i in $(seq 50); do curl -s -o /dev/null http://127.0.0.1:8000/ && break; sleep 0.1; done
R=/new; mkdir -p $R/var/lib/pacman $R/dev $R/proc $R/sys $R/run $R/etc
mount --rbind /proc $R/proc; mount --rbind /dev $R/dev   # install scripts and hooks run in the new root
p() { pacman --config /tmp/conf -r $R --cachedir /w --noconfirm "$@"; }
p -Sy
own=; [ ! -d /srv/snap/wallace ] || own=$(p -Slq wallace)
want=$(for n in $(sed 's/#.*//' /list) $own; do case " $SKIP " in *" $n "*) ;; *) echo "$n" ;; esac; done | sort -u)
p -S --noprogressbar $want > /tmp/log 2>&1 || { grep -v downloading /tmp/log | tail -25; exit 1; }
for n in $want; do p -Q "$n" > /dev/null || { echo "$n is not installed"; exit 1; }; done
p -Sl | grep -c '\[installed\]$' > /tmp/n    # name and version as in the snapshot; another version would say so
[ "$(cat /tmp/n)" = "$(p -Q | wc -l)" ] || { echo "installed packages that are not the snapshot's"; exit 1; }
echo "installed $(cat /tmp/n) packages ($(du -sxh $R | cut -f1)), $(grep -c 'GET .* 200' /tmp/http) files over HTTP, all from the snapshot"
grep -iE '^error|failed' /tmp/log | sort | uniq -c | head || true
E
    rm -rf "$d"; return $rc
}
abs() { echo "$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; }
if [ "${1:-}" = install ]; then install_set "$(abs "$2")" "$(abs "$3")" "$(abs "${PUBKEY:?PUBKEY=<file>}")"; exit; fi
[ $# = 0 ] || { sed -n '4,10s/^# \{0,1\}//p' "$0" >&2; exit 2; }

T=$(mktemp -d)
K=$(mktemp -d /tmp/wallace-keys.XXXXXXXX)
cleanup() {
    for h in "$K"/*; do [ ! -d "$h" ] || GNUPGHOME=$h gpgconf --kill all; done
    rm -rf "${K:?}" "${T:?}"
}
trap cleanup EXIT
export CACHE=${CACHE:-$HOME/wallace-build/snapshot-cache}
bad=0; ok() { echo "ok    $1"; }; fail() { echo "FAIL  $1"; bad=1; }
stops() {  # stops <what> <expected words> <command...>: it must fail, and for the reason that was planted
    local what=$1 why=$2 out; shift 2
    if out=$("$@" 2>&1); then fail "$what: was accepted"
    elif echo "$out" | grep -qE "$why"; then ok "$what: $(echo "$out" | grep -E "$why" | head -1 | cut -c1-120)"
    else fail "$what: stopped, but not for this: $(echo "$out" | tail -3)"; fi
}

# Keep every secret outside the Podman mounts. Import only the protected signing export.
WALLACE_KEYS_TEST=1 "${S%/*}/wallace-keys.sh" create "$K/offline" > "$T/key.log" 2>&1 || { cat "$T/key.log"; exit 1; }
mkdir -m 700 "$K/key" "$K/other" "$K/nokey"; mkdir "$T/own"
export KEYHOME=$K/key KEY PUBKEY=$T/key.pub
cp "$K/offline/public/wallace.gpg" "$PUBKEY"
KEY=$(cat "$K/offline/public/wallace.fpr")
# The no-key case has the public half so that it reaches the actual signing call.
gpg --homedir "$K/nokey" --batch --import "$PUBKEY"
# Any second prompt fails. Warm the agent once as pinentry would in a signing session.
echo 'pinentry-program /usr/bin/false' > "$KEYHOME/gpg-agent.conf"
unlock() { printf 'throwaway\n' | gpg --homedir "$KEYHOME" --batch --pinentry-mode loopback --passphrase-fd 0 "$@"; }
unlock --import "$K/offline/signing.asc"
unlock --detach-sign "$K/offline/primary"
printf '\n' | gpg --homedir "$K/other" --batch --pinentry-mode loopback --passphrase-fd 0 --quick-gen-key 'Throwaway stranger' ed25519 sign never
gpg --homedir "$K/other" --export > "$T/other.pub"
podman run --rm -i --network none -v "$T:/t" "$TAG" bash -s <<'E' > /dev/null 2>&1
set -e
mkdir /tmp/b; cd /tmp/b
printf 'pkgname=wallace-snaptest\nepoch=1\npkgver=1+2\npkgrel=1\narch=(any)\ndepends=(bash which)\nprovides=(iana-etc=99999999)\nconflicts=(iana-etc)\npackage() { install -d "$pkgdir/usr/share/snaptest"; }\n' > PKGBUILD
chown -R build: .; su -s /bin/bash build -c 'makepkg --nodeps'
cp *.pkg.tar.*[!g] /t/own/; cd /t/own; repo-add wallace.db.tar.gz *.pkg.tar.*; rm wallace.db wallace.files
mv wallace.db.tar.gz wallace.db; mv wallace.files.tar.gz wallace.files; sha256sum * > SHA256SUMS
E
echo 'bash # with what it needs' > "$T/list"; echo 'nano # and bash, which is in the other list' > "$T/software"
WALLACE_REPO=$T/own SOFTWARE=$T/software "$S" build "$T/good" "$T/list"
ok "protected signing subkey, one unlock for all signatures"
where() { (cd "$T/good"; ls */"$1"-[0-9]*[!g] | cut -d/ -f1 | xargs); }
[ "$(where nano) $(where which) $(where bash)" = "wallace-software wallace-software wallace-core" ] && ok "[wallace-software] holds what only its list and our packages bring" || fail "wallace-software: $(ls "$T/good/wallace-software")"
[ -z "$(where iana-etc 2> /dev/null)" ] && ok "one of ours replaces Arch's, as mesa-aurora does with mesa: only ours is there" || fail "iana-etc is there beside ours"
v=$(tar -xOf "$T"/good/wallace/wallace-tested-versions-*[!g] .PKGINFO | sed -n 's/^conflict = //p')
[ "$(wc -l <<< "$v")" -eq "$(ls "$T"/good/*/*.pkg.tar.*[!g] | grep -vc tested-versions)" ] && grep -q '^bash>5.*-' <<< "$v" && grep -q '^wallace-snaptest>1:1+2-1$' <<< "$v" &&
    ok "wallace-tested-versions names every package once" || fail "wallace-tested-versions: $v"
[ -e "$T/good/wallace/wallace-snaptest-1_1_2-1-any.pkg.tar.xz" ] && ok "names that GitHub would change are changed first" || fail "file name: $(ls "$T/good/wallace")"
out=$(install_set "$T/good" "$T/list" "$PUBKEY" 2>&1) && ok "clean root: $(echo "$out" | grep ^installed)" || fail "clean root: $out"

# Faults in a finished snapshot: check must stop, and pacman too where its own download sees the fault.
plant() { rm -rf "$T/$1"; "${cp[@]}" -R "$T/good" "$T/$1"; cd "$T/$1/wallace-core"; }
altered() { printf X | dd of="$1" bs=1 seek=5000 conv=notrunc 2>/dev/null; }
P=readline-8*.pkg.tar.xz
(plant removed; rm $P)
(plant renamed; f=$(echo $P); mv "$f" "x$f"; mv "$f.sig" "x$f.sig")
(plant added; cp ../wallace/*.pkg.tar.xz ../wallace/*.pkg.tar.xz.sig .)
(plant altered; altered $P)
(plant swapped; f=$(echo $P); g=$(echo tzdata-*.pkg.tar.xz); cp "$g" "$f"; cp "$g.sig" "$f.sig")
(plant unsigned; rm wallace-core.db.sig)
(plant dbaltered; altered wallace-core.db)
(plant repo; mkdir ../more)
for f in removed renamed added altered swapped unsigned dbaltered repo; do
    case $f in
    removed | renamed | added) why='signed database \(<\) differ' ;;
    altered | swapped) why='invalid or corrupted|pacman refuses' ;;
    unsigned | dbaltered) why='database is missing, or its signature' ;;
    repo) why='not a snapshot' ;;
    esac
    stops "check, $f" "$why" "$S" check "$T/$f" > "$T/$f.out" 2>&1 &
done; wait
PUBKEY=$T/other.pub stops "check, a stranger's key" 'signature is not from' "$S" check "$T/good" > "$T/key.out" 2>&1 &
stops "pacman, removed" '404|failed retrieving' install_set "$T/removed" "$T/list" "$PUBKEY" > "$T/p1.out" 2>&1 &
wait
stops "pacman, altered" 'invalid or corrupted|corrupted' install_set "$T/altered" "$T/list" "$PUBKEY" > "$T/p2.out" 2>&1 &
stops "pacman, swapped" 'invalid or corrupted|corrupted' install_set "$T/swapped" "$T/list" "$PUBKEY" > "$T/p3.out" 2>&1 &
stops "pacman, unsigned" 'wallace-core.db.sig|signature' install_set "$T/unsigned" "$T/list" "$PUBKEY" > "$T/p4.out" 2>&1 &
wait

# Faults in what the builder is given. A cache of its own: pacman deletes a corrupt download.
mkdir "$T/cache" "$T/own2" "$T/own3"; while read -r f; do "${cp[@]}" "$CACHE/$f" "$CACHE/$f.sig" "$T/cache/"; done < <(cd "$CACHE" && ls readline-8*.xz glibc-2*.xz)
altered "$(echo "$T"/cache/$P)"
cp "$T"/own/* "$T/own2/"; altered "$(echo "$T"/own2/*.pkg.tar.xz)"
cp "$T"/own/* "$T/own3/"; cp "$(echo "$T"/good/wallace-core/tzdata-*.pkg.tar.xz)" "$(echo "$T"/own3/*.pkg.tar.xz)"; (cd "$T/own3"; rm SHA256SUMS; shasum -a 256 * > SHA256SUMS)
echo 'bash no-such-package-here' > "$T/list2"
b() { "$S" build "$@"; }
CACHE=$T/cache stops "build, altered download" 'corrupted' b "$T/b1" "$T/list" > "$T/b1.out" 2>&1 &
WALLACE_REPO=$T/own2 stops "build, altered package of ours" 'fails its SHA256SUMS' b "$T/b2" "$T/list" > "$T/b2.out" 2>&1 &
stops "build, unknown name" 'no-such-package-here' b "$T/b3" "$T/list2" > "$T/b3.out" 2>&1 &
wait
WALLACE_REPO=$T/own3 stops "build, another package under our name" 'resolved set .* differ' b "$T/b6" "$T/list" > "$T/b6.out" 2>&1 &
KEYHOME=$K/nokey stops "build, no key to sign with" 'signing failed' b "$T/b4" "$T/list" > "$T/b4.out" 2>&1 &
stops "build, over an old snapshot" 'never changed' b "$T/good" "$T/list" > "$T/b5.out" 2>&1 &
echo 'core bash 0-0' > "$T/origins"
ORIGINS=$T/origins stops "build, another version than in the image" 'not the packages of the image' b "$T/b7" "$T/list" > "$T/b7.out" 2>&1 &
wait
cat "$T"/*.out; ! grep -q ^FAIL "$T"/*.out || bad=1
for d in b1 b2 b3 b4 b6 b7; do [ ! -e "$T/$d" ] && [ ! -e "$T/$d.part" ] || fail "$d left something behind"; done
[ $bad = 0 ] && echo "test-wallace-snapshot: passed" || echo "test-wallace-snapshot: FAILED"
exit $bad
