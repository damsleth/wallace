#!/usr/bin/env bash
# Freeze a set of Arch Linux ARM packages, and our own, as signed pacman repositories. Runs on a Mac with podman.
# Never uploads.
#
#   KEYHOME=<dir> KEY=<fingerprint> scripts/wallace-snapshot-repo.sh build <new dir> [<list> ...]
#     <list>             package names, any white space between them, # starts a comment; dependencies come by themselves
#     KEYHOME, KEY       Mac GnuPG directory and fingerprint. See wallace-keys.sh for a signing session.
#     SOFTWARE=<list>    names that go, with what they need beyond the rest, into [wallace-software]: distro/software.list
#     WALLACE_REPO=<dir> a [wallace] repository made by scripts/pkg/wallace-repo.sh: every package in it goes in, signed here
#     AURORA=<tag>       the release of alarm-aurora that the image was built with (testing-...). What comes from it, or from
#                        asahi-alarm, is verified with their keys (scripts/image/keys), goes into wallace/ and is signed here
#     ORIGINS=<file>     origins.txt of the image: all its packages go in, and the build stops when one has another version
#     CACHE=<dir>        downloads, kept between builds; default ~/wallace-build/snapshot-cache
#   PUBKEY=<file> scripts/wallace-snapshot-repo.sh check <dir>
#     verify a finished or downloaded snapshot with nothing but the public key; writes nothing
#
# Writes <new dir>/wallace{,-core,-extra,-software}/, each one flat directory to serve as "Server = <url>/$repo" with
# "SigLevel = Required DatabaseRequired": the packages, a .sig for each, <repo>.db, <repo>.files and their .sig. The directory
# appears only when check has passed. File names hold only what GitHub leaves alone in an asset name.
#
# Not "core" and "extra": pacman refuses two repositories of one name, and "wallace software live on" adds Arch Linux ARM's own.
# [wallace] also gets wallace-tested-versions, which conflicts with every newer version of a package in the snapshot. With the live
# mirrors on, pacman would else take a newer library from there as soon as a program asks for one.
#
# pacman resolves the set and verifies Arch Linux ARM's signature and hash of every download. check lets pacman verify all of it again
# from the snapshot alone, and compares each directory with its signed database: a file too many or too few stops it.
# Only the Mac signs. Containers receive public data only. Arch Linux ARM does not sign its databases, so a mirror can
# offer old versions, but not foreign ones.
set -euo pipefail
export LC_ALL=C
HERE=$(cd "$(dirname "$0")" && pwd)
TAG=${TAG:-localhost/wallace-alarm-build:repo20261222}
cp=(cp); [ "$(uname)" != Darwin ] || cp=(cp -c)   # -c clones on APFS; GNU cp does so by itself
LIMIT=950   # files per repository: a GitHub release takes 1000
die() { echo "STOP: $*" >&2; exit 1; }
usage() { sed -n '5,15s/^# \{0,1\}//p' "$0" >&2; exit 2; }

check() {  # check <snapshot> <public key> [<expected "repo name version" lines>]
    podman run --rm -i --network none -e LIMIT=$LIMIT -v "$1:/snap:ro" -v "$2:/pub:ro" ${3:+-v "$3:/expected:ro"} "$TAG" bash -s <<'E'
set -euo pipefail
die() { echo "STOP: $*" >&2; exit 1; }
quiet() { "$@" > /tmp/log 2>&1 || { grep -E '^(error|warning)|invalid|corrupt' /tmp/log | head -20 >&2; return 1; }; }
G=/run/keys; mkdir -m 700 "$G"
fpr=$(gpg --show-keys --with-colons /pub 2>/dev/null | awk -F: '/^fpr/ {print $10; exit}')
[ -n "$fpr" ] || die "no public key in the key file"
{ pacman-key --gpgdir $G --init; pacman-key --gpgdir $G --populate archlinuxarm
  pacman-key --gpgdir $G --add /pub; pacman-key --gpgdir $G --lsign-key "$fpr"; } > /tmp/log 2>&1 || { cat /tmp/log >&2; die "keyring"; }
printf '[options]\nArchitecture = aarch64\nDisableSandbox\nGPGDir = %s\nSigLevel = Required DatabaseRequired\n' $G > /tmp/conf
repos= cache=
for r in wallace wallace-core wallace-extra wallace-software; do
    [ -d /snap/$r ] || continue
    repos="$repos $r"; cache="$cache --cachedir /snap/$r"
    printf '[%s]\nServer = file:///snap/$repo\n' $r >> /tmp/conf
done
[ "$(ls -A /snap | sort | xargs)" = "$(printf '%s\n' $repos | sort | xargs)" ] || die "not a snapshot: $(ls -A /snap | xargs)"
mkdir /tmp/db; p() { pacman --config /tmp/conf --dbpath /tmp/db "$@"; }
quiet p -Sy || die "a database is missing, or its signature is not from $fpr"
quiet p -Fy || die "a file list is missing, or its signature is not from $fpr"
for r in $repos; do
    { bsdtar -xOf /tmp/db/sync/$r.db '*/desc' | awk '/^%FILENAME%$/ {getline; print; print $0 ".sig"}'
      printf "$r.%s\n" db db.sig files files.sig; } | sort > /tmp/want
    ls -A /snap/$r | sort | diff /tmp/want - > /tmp/diff || { head -20 /tmp/diff >&2; die "$r: files (>) and signed database (<) differ"; }
    ! grep '[^A-Za-z0-9._-]' /tmp/want >&2 || die "$r: GitHub would rename these files"
    n=$(wc -l < /tmp/want); [ "$n" -le "$LIMIT" ] || die "$r: $n files, more than $LIMIT"
done
p -Sl $repos | cut -d' ' -f1-3 | sort > /tmp/have
[ ! -f /expected ] || diff /expected /tmp/have > /tmp/diff || { head -20 /tmp/diff >&2; die "the resolved set (<) and the snapshot (>) differ"; }
# Files in place are used as pacman's cache, so this copies nothing; it checks each signature and hash, and every dependency.
quiet p $cache -Sw --noconfirm --noprogressbar $(awk '{print $1 "/" $2}' /tmp/have) || die "pacman refuses a package"
for r in $repos; do echo "ok   $r: $(grep -c "^$r " /tmp/have) packages, $(ls -A /snap/$r | wc -l) files, $(du -shL --apparent-size /snap/$r | cut -f1)"; done
E
}

case ${1:-} in
check)
    [ $# = 2 ] && [ -d "$2" ] && [ -f "${PUBKEY:-}" ] || usage
    check "$(cd "$2" && pwd)" "$(cd "$(dirname "$PUBKEY")" && pwd)/$(basename "$PUBKEY")"
    exit ;;
build) [ $# -ge 2 ] && [ $# -ge 3 -o -n "${ORIGINS:-}" ] && [ -n "${KEY:-}" ] && [ -d "${KEYHOME:-}" ] || usage ;;
*) usage ;;
esac

OUT=$2; shift 2
[ ! -e "$OUT" ] || die "$OUT exists; a snapshot is never changed"
mkdir "$OUT.part" || die "another build, or a killed one, left $OUT.part"
W=$(cd "$OUT.part" && pwd); T=$(mktemp -d); trap 'rm -rf "$W" "$T"' EXIT
CACHE=${CACHE:-$HOME/wallace-build/snapshot-cache}; mkdir -p "$CACHE"; CACHE=$(cd "$CACHE" && pwd)
KEYHOME=$(cd "$KEYHOME" && pwd)
names() { cat "$@" | sed 's/#.*//' | tr -s '[:space:]' '\n' | sed '/^$/d' | sort -u; }
{ names /dev/null "$@"; [ -z "${ORIGINS:-}" ] || awk '{print $2}' "$ORIGINS"; } | sort -u > "$T/names"; names "${SOFTWARE:-/dev/null}" > "$T/software"
[ -s "$T/names" ] || die "the lists are empty"
! cat "$T/names" "$T/software" | grep -vE '^[a-z0-9@_+][a-z0-9@._+-]*$' >&2 || die "not package names"
if [ -n "${WALLACE_REPO:-}" ]; then
    WALLACE_REPO=$(cd "$WALLACE_REPO" && pwd)
    (cd "$WALLACE_REPO" && shasum -a 256 -c SHA256SUMS >/dev/null) || die "$WALLACE_REPO fails its SHA256SUMS"
fi

echo "== resolve and download ($(wc -l < "$T/names" | xargs) names)"
podman run --rm -i -v "$T:/t" -v "$CACHE:/cache" ${WALLACE_REPO:+-v "$WALLACE_REPO:/wallace:ro"} \
    ${AURORA:+-e "AURORA=$AURORA" -v "$HERE/image/keys:/keys:ro"} "$TAG" bash -s <<'E' || die "pacman could not resolve, download or verify the set"
set -euo pipefail
printf '[options]\nArchitecture = aarch64\nDisableSandbox\nParallelDownloads = 4\nSigLevel = Required DatabaseOptional\n' > /tmp/conf
# First, as on an installed system: our package hides the one of the same name. Its hashes were checked above.
[ ! -d /wallace ] || printf '[wallace]\nSigLevel = Never\nServer = file:///wallace\n' >> /tmp/conf
if [ -n "${AURORA:-}" ]; then   # in the order of scripts/image/build-image
    { pacman-key --add /keys/asahi-alarm.gpg /keys/aurora-alarm.asc
      for k in 12CE6799A94A3F1B5DDFFE88F576553597FB8FEB "$(cat /keys/fingerprint.txt)"; do pacman-key --lsign-key "$k"; done; } > /tmp/log 2>&1 || { cat /tmp/log >&2; exit 1; }
    printf '[aurora]\nSigLevel = Required DatabaseRequired\nServer = https://github.com/aurora-silicon/alarm-aurora/releases/download/%s\n' "$AURORA" >> /tmp/conf
    printf '[asahi-alarm]\nServer = https://github.com/asahi-alarm/asahi-alarm/releases/download/aarch64\n' >> /tmp/conf
fi
for r in core extra; do printf '[%s]\nServer = http://mirror.archlinuxarm.org/aarch64/%s\n' $r $r >> /tmp/conf; done
mkdir /tmp/db   # empty, so nothing counts as installed; and not on a Mac directory, where pacman cannot lock it
p() { pacman --config /tmp/conf --dbpath /tmp/db --noconfirm "$@"; }
p -Sy > /dev/null
own=; [ ! -d /wallace ] || own=$(p -Slq wallace)
p -Sp --print-format '%r %n %v %f' $(cat /t/names) $own $(cat /t/software) | sort > /t/all
# Without ours, only to know what is the image's: what just ours need (aurora-flatpak-gl needs Flatpak) goes to the third repository,
# because the image's are nearly full. Nothing comes from this list itself: it has Arch's mesa where the set has mesa-aurora.
p -Sp --print-format '%r %n %v %f' $(cat /t/names) | sort > /t/set
get=$(awk '$1 != "wallace" {print $1 "/" $2}' /t/all)
awk 'NR == FNR {set[$2]; next} $1 ~ /^(core|extra)$/ {$1 = "wallace-" ($2 in set ? $1 : "software")} 1' /t/set /t/all > /t/closure
[ -z "$get" ] || p --cachedir /cache --noprogressbar -Swdd $get > /tmp/log 2>&1 || { grep -v downloading /tmp/log | tail -20 >&2; exit 1; }
E

if [ -n "${ORIGINS:-}" ]; then
    awk 'NR == FNR {have[$2] = $3; next} have[$2] != $3 {print "  " $2 ": the image has " $3 ", the repositories " have[$2]}' "$T/closure" "$ORIGINS" > "$T/differ"
    [ ! -s "$T/differ" ] || { cat "$T/differ" >&2; die "not the packages of the image. Build the image again from what there is now"; }
fi
while read -r r n v f; do
    from=$r; case $r in aurora | asahi-alarm) r=wallace ;; esac   # signed here
    a=${f//[^A-Za-z0-9._-]/_}
    mkdir -p "$W/$r"; [ ! -e "$W/$r/$a" ] || die "$r: two packages would be called $a"
    if [ "$from" = wallace ]; then "${cp[@]}" "$WALLACE_REPO/$f" "$W/$r/$a"
    else "${cp[@]}" "$CACHE/$f" "$W/$r/$a"; [ "$r" = wallace ] || "${cp[@]}" "$CACHE/$f.sig" "$W/$r/$a.sig"; fi
done < "$T/closure"
sed -E 's/^(aurora|asahi-alarm) /wallace /' "$T/closure" | cut -d' ' -f1-3 | sort > "$T/expected"
if [ -n "${WALLACE_REPO:-}" ]; then
    podman run --rm -i --network none -v "$T:/t" "$TAG" bash -s > "$T/log" 2>&1 <<'E' || { tail "$T/log" >&2; die "wallace-tested-versions does not build"; }
set -euo pipefail
mkdir /tmp/b; cd /tmp/b
{ echo "pkgname=wallace-tested-versions pkgver=$(date -u +%Y%m%d.%H%M) pkgrel=1 arch=(any)"
  echo 'pkgdesc="Keeps the packages of this Wallace version when the live mirrors offer newer ones"'
  echo 'package() { :; }'; awk '{print "conflicts+=(\047" $2 ">" $3 "\047)"}' /t/closure; } > PKGBUILD
chown build: .; su -s /bin/bash build -c makepkg
cp *.pkg.tar.*[!g] /t/
E
    cp "$T"/wallace-tested-versions-*.pkg.tar.* "$W/wallace/"
    f=$(basename "$T"/wallace-tested-versions-*); f=${f%-any.*}; echo "wallace wallace-tested-versions ${f#wallace-tested-versions-}" >> "$T/expected"; sort -o "$T/expected" "$T/expected"
fi

echo "== sign ($(wc -l < "$T/expected" | xargs) packages)"
sign() {
    gpg --homedir "$KEYHOME" --quiet --no-armor --detach-sign -u "$KEY" "$1" &&
        [ -s "$1.sig" ] || die "signing failed for $1"
}
gpg --homedir "$KEYHOME" --export "$KEY" > "$T/pub" && [ -s "$T/pub" ] || die "signing failed: no public key for $KEY"
# repo-add embeds the adjacent binary package signatures in both indexes.
for f in "$W"/wallace/*.pkg.tar.*; do [ ! -f "$f" ] || sign "$f"; done
podman run --rm -i --network none -v "$W:/snap" "$TAG" bash -s <<'E' || die "repo-add failed"
set -euo pipefail
one() {
    cd "/snap/$1"
    repo-add -q --include-sigs "$1.db.tar.gz" *.pkg.tar.*[!g] > "/tmp/$1.log" 2>&1 || { tail -5 "/tmp/$1.log" >&2; return 1; }
    # GitHub assets are real files. Replace the short links before signing.
    for d in db files; do unlink "$1.$d"; mv "$1.$d.tar.gz" "$1.$d"; done
}
jobs=; for r in $(ls /snap); do (set -e; one "$r") & jobs="$jobs $!"; done
for j in $jobs; do wait "$j"; done
E

for r in "$W"/*; do
    sign "$r/${r##*/}.db"
    sign "$r/${r##*/}.files"
done

echo "== check"
check "$W" "$T/pub" "$T/expected"
mv "$W" "$OUT"; echo "done: $OUT"
