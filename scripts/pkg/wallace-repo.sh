#!/usr/bin/env bash
# Build the pacman repository [wallace] into a directory. Needs podman on an arm64 computer; writes only <out-dir>.
#
#   scripts/pkg/wallace-repo.sh <empty out-dir>
#     IMAGE=1                    the repository for scripts/image/build-image, whose packages a stranger gets: IMAGE_CORE below.
#                                Mesa and the audio packages come from Aurora's release there, all of one version. The default
#                                where the maintainer's own package wallace-lab is not in the tree. wallace-xnu lies in it for
#                                who asks for it, if the tree has it; the image does not install it.
#     TEST_KEY=<file>            IMAGE=1 only: a throwaway public key for wallace-keyring. Without it the real one must be in
#                                keys/ (scripts/wallace-keys.sh create), or the script stops.
#     EXTRA_DIRS="<dir> ..."     finished packages from elsewhere (linux-wallace, libfprint-aurora, ...): every
#                                *.pkg.tar.* in each directory, checked against its SHA256SUMS
#     EXTRA_OVERRIDE="<name> ..." names from EXTRA_DIRS that Arch Linux ARM has too and that shall hide theirs
#     XNU_FILES=<dir>            release.py's folder of wallace-xnu, as long as its release xnu-<n> is not on GitHub
#     DEV=1                      allow uncommitted changes and take the present time as the version: tests only
#     BASE=<image>               container to start from, made by scripts/containers/alarm-build.sh
#   IMAGE=0 only, the repository of the maintainer's own machine:
#     USB_MODULES=<object stage dir>/usb-modules     the right USB port's module sets for wallace-usb (required)
#     EXTRA_INSTALL="<name> ..." which packages from EXTRA_DIRS the root builder installs; the rest only lie ready
#
# What goes in:
#   1. CORE: Wallace's own packages (scripts/pkg/wallace-*/). One that does not build stops the script.
#   2. EXTRA_DIRS.
#   3. IMAGE=0: wallace-lab, which holds what only the maintainer's machine has (wallace-release depends on it there, so that
#      updating an older root brings it along); every other scripts/pkg/wallace-*/ that has a PKGBUILD; and Aurora's Mesa and
#      audio packages as already built, by hash (wallace-repo.sha256). One of the others that does not build is left out:
#      "SKIPPED <name>" on stderr. Files from outside its directory go in "extra-files", one path per line relative to the
#      repo's root; they are copied in beside its PKGBUILD.
# What comes out: the packages, wallace.db and wallace.files, SHA256SUMS over all of them, and OPTIONAL: the names of 3's others
# (without wallace-xnu) and of EXTRA_INSTALL, which the root builder may go on without. Exit 0: repository complete (perhaps
# with SKIPPED lines).
#
# The version of a Wallace package is the time of the last commit that touched its files (YYYYMMDD.HHMM, UTC), so an
# update is an upgrade and the same commit gives the same bytes; uncommitted changes are refused without DEV=1.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/../.." && pwd)
OUT=${1:?usage: wallace-repo.sh <empty out-dir>}
[ -d "$HERE/wallace-lab" ] && IMAGE=${IMAGE:-0} || IMAGE=1
[ "$IMAGE" = 1 ] || USB_MODULES=${USB_MODULES:?USB_MODULES=<object stage dir>/usb-modules}
# finished binary packages, laid out as wallace-repo.sha256 says
PKGDIR=${PKGDIR:-$HOME/wallace-build/pkg}
TAG=${TAG:-localhost/wallace-alarm-build:repo20261222}
BASE=${BASE:-localhost/wallace-alarm-build:av20261221}   #
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
[ -z "$(ls -A "$OUT")" ] || { echo "refusing: $OUT is not empty" >&2; exit 1; }

if ! podman image exists "$TAG"; then
    podman rm -f wallace-repo-prep >/dev/null 2>&1 || true
    podman run --name wallace-repo-prep "$BASE" bash -c 'pacman -Syu --noconfirm --needed imagemagick librsvg chafa niri zstd adwaita-icon-theme >/dev/null && pacman -Scc --noconfirm >/dev/null'
    podman commit wallace-repo-prep "$TAG" >/dev/null; podman rm wallace-repo-prep >/dev/null
fi

# <package> <files outside its directory that go in beside its PKGBUILD>
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
stage() {
    local p=$1 epoch f; shift
    mkdir -p "$W/$p"; cp -R "$HERE/$p/." "$W/$p/"
    for f in "$@"; do cp -R "$f" "$W/$p/"; done
    set -- "$HERE/$p" "$@"; local tracked=()
    for f in "$@"; do case $f in "$ROOT"/*) tracked+=("$f") ;; esac; done
    if [ "${DEV:-0}" = 1 ]; then epoch=$(date +%s)
    else
        [ -z "$(git -C "$ROOT" status --porcelain -- "${tracked[@]}")" ] || { echo "$p: uncommitted changes" >&2; exit 1; }
        epoch=$(git -C "$ROOT" log -1 --format=%ct -- "${tracked[@]}")
    fi
    echo "$epoch" > "$W/$p/.epoch"
}
S=$ROOT/scripts
# Packages that Arch Linux ARM has as well and that ours replace on purpose.
OVERRIDE="mesa llvm-libs pipewire libpipewire alsa-card-profiles pipewire-alsa pipewire-audio pipewire-jack pipewire-pulse ${EXTRA_OVERRIDE:-}"
CORE="wallace-branding wallace-release wallace-lab wallace-j614s wallace-usb wallace-desktop"
IMAGE_CORE="wallace-branding wallace-release wallace-j614s wallace-desktop wallace-media wallace-sleep wallace-keyring"
stage wallace-branding "$ROOT/branding"
stage wallace-release "$ROOT/distro/VERSION"
stage wallace-j614s
usb=("$S/arch-desktop/wallace-usb" "$HERE/wallace-ports/wallace-usb-left-ports.patch")
stage wallace-desktop "$ROOT/branding/themes"
OPT=
if [ "$IMAGE" = 1 ]; then
    CORE=$IMAGE_CORE
    key=${TEST_KEY:-$ROOT/keys/wallace.gpg}
    [ -s "$key" ] || { echo "STOP: no release key at $key. scripts/wallace-keys.sh create makes it; for a test image set TEST_KEY=<throwaway public key>" >&2; exit 1; }
    stage wallace-media; stage wallace-sleep; stage wallace-keyring
    [ ! -d "$HERE/wallace-xnu" ] || { stage wallace-xnu; CORE="$CORE wallace-xnu"; }
    cp "$key" "$W/wallace-keyring/wallace.gpg"
else
stage wallace-lab "$S/t6040-m1n1-log.start" "$S/t6040-crash-kernel.start" "$S/t6040-boot-install.py" "$S/t6040-boot-install.service"
[ -d "$USB_MODULES" ] && [ "$(basename "$USB_MODULES")" = usb-modules ] || { echo "USB_MODULES must be a directory named usb-modules" >&2; exit 1; }
stage wallace-usb "${usb[@]}" "$USB_MODULES"
for d in "$HERE"/wallace-*/; do
    p=$(basename "$d"); case " $CORE " in *" $p "*) continue ;; esac
    [ -f "$d/PKGBUILD" ] || continue
    files=(); [ ! -f "$d/extra-files" ] || while read -r f; do [ -z "$f" ] || files+=("$ROOT/$f"); done < "$d/extra-files"
    if (stage "$p" ${files[@]+"${files[@]}"}); then OPT="$OPT $p"; else echo "SKIPPED $p: its files are not ready" >&2; rm -rf "${W:?}/$p"; fi
done

# The pinned binaries, by hash. llvm-libs is ALARM's own package, kept here because our Mesa needs this very soname
# and does not say so in its dependencies: from this repository it moves only together with a new Mesa.
while read -r sha f dir; do
    case $sha in ''|\#*) continue ;; esac
    [ "$(shasum -a 256 "$PKGDIR/$dir/$f" | cut -d' ' -f1)" = "$sha" ] || { echo "sha256 mismatch: $PKGDIR/$dir/$f" >&2; exit 1; }
    cp "$PKGDIR/$dir/$f" "$OUT/"
done < "$HERE/wallace-repo.sha256"
fi
[ -z "${XNU_FILES:-}" ] || cp "$XNU_FILES"/{fki,xnu}-src.tar.gz "$W/wallace-xnu/"   # makepkg takes these, and checks their hashes
for d in ${EXTRA_DIRS:-}; do
    (cd "$d" && grep '\.pkg\.tar\.' SHA256SUMS | shasum -a 256 -c - >/dev/null) || { echo "$d fails its SHA256SUMS" >&2; exit 1; }
    cp "$d"/*.pkg.tar.* "$OUT/"
done

podman run --rm -v "$W:/src:ro" -v "$OUT:/out" -e CORE="$CORE" -e OVERRIDE="$OVERRIDE" -e OPT="$OPT" -e EXTRA_INSTALL="${EXTRA_INSTALL:-}" -e LAB="$([ "$IMAGE" = 1 ] || echo 1)" "$TAG" bash -c '
set -euo pipefail
build() {
    local p=$1 e; e=$(cat "/src/$p/.epoch"); rm -rf "/build/$p"; mkdir -p /build; cp -R "/src/$p" "/build/$p"
    # git keeps only the x bit, and the host umask must not reach the package
    find "/build/$p" -type d -exec chmod 755 {} +; find "/build/$p" -type f -perm /111 -exec chmod 755 {} +; find "/build/$p" -type f ! -perm /111 -exec chmod 644 {} +
    chown -R build: "/build/$p"
    su -s /bin/bash build -c "cd /build/$p && PACKAGER=\"Wallace <wallace@t6040-kbuild>\" SOURCE_DATE_EPOCH=$e WALLACE_LAB=$LAB WALLACE_PKGVER=$(date -u -d @$e +%Y%m%d.%H%M) makepkg --noconfirm --nodeps" > "/tmp/$p.log" 2>&1 || { tail -15 "/tmp/$p.log" >&2; return 1; }
    # Only what makepkg made: a source of the package may be a package itself.
    (cd "/build/$p" && WALLACE_PKGVER=$(date -u -d @$e +%Y%m%d.%H%M) su -s /bin/bash build -w WALLACE_PKGVER -c "makepkg --packagelist") | while read -r f; do cp "$f" /out/; done
}
for p in $CORE; do build $p || { echo "$p does not build" >&2; exit 1; }; done
: > /out/OPTIONAL
for p in $OPT; do if build $p; then [ $p = wallace-xnu ] || echo $p >> /out/OPTIONAL; else echo "SKIPPED $p: does not build" >&2; fi; done
for p in $EXTRA_INSTALL; do echo $p >> /out/OPTIONAL; done
bsdtar -xf /out/wallace-desktop-*.pkg.tar.*[!g] -C / etc usr   # the configurations name their theme by its installed path
for t in dark light; do
    h=/tmp/home-$t; mkdir -p $h/.local/state/wallace; ln -s /usr/share/wallace/themes/$t $h/.local/state/wallace/theme
    HOME=$h niri validate -c /etc/niri/config.kdl 2>&1 | grep -v "optional include"
done
niri validate -c /usr/lib/wallace/greeter/niri.kdl
cd /out
# Two packages must not own one file, and a name that Arch Linux ARM has too must be meant: [wallace] comes first, so it
# would hide the other package.
names=$(for f in *.pkg.tar.*[!g]; do bsdtar -xOf "$f" .PKGINFO | sed -n "s/^pkgname = //p"; done)
for n in $names; do
    pacman -Si "$n" >/dev/null 2>&1 || continue
    case " $OVERRIDE " in *" $n "*) ;; *) echo "$n is in Arch Linux ARM too and not in OVERRIDE: it would hide theirs" >&2; exit 1 ;; esac
done
twice=$(for f in *.pkg.tar.*[!g]; do bsdtar -tf "$f" | grep -v "/$" | grep -v "^\."; done | sort | uniq -d)
[ -z "$twice" ] || { echo "owned by two packages:" $twice >&2; exit 1; }
repo-add -q wallace.db.tar.gz *.pkg.tar.*[!g]
# Real files, not links: the directory travels through tar and rsync.
for d in db files; do rm -f wallace.$d; mv wallace.$d.tar.gz wallace.$d; done
sha256sum *.pkg.tar.*[!g] wallace.db wallace.files OPTIONAL > SHA256SUMS'
cat "$OUT/SHA256SUMS"
