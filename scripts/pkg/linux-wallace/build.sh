#!/usr/bin/env bash
# Package a finished kernel build as linux-wallace and linux-wallace-headers, in podman. TAG names the Arch Linux ARM
# container, made by scripts/containers/alarm-build.sh. Compiles nothing. No network.
#   scripts/pkg/linux-wallace/build.sh <kbuild out-dir> <suffix> <empty out-dir>
#   KERNEL=linux-wallace-full   the other kernel line (default linux-wallace); its pins are in pins/$KERNEL
#   PINS=image                  the public image's linux-wallace: pins/image
#   PIN=1 ... writes the release and the input hashes into the pins first (for a new kernel; commit the result).
# Without PIN the inputs must have the pinned hashes. Same inputs, same packages, byte for byte.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
K=$(cd "${1:?kbuild out-dir}" && pwd); S=${2:?suffix}; OUT=${3:?out-dir}
TAG=${TAG:-localhost/wallace-alarm-build:av20261221}
podman image exists "$TAG" || { echo "no $TAG: scripts/containers/alarm-build.sh makes it" >&2; exit 1; }
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
[ -z "$(ls -A "$OUT")" ] || { echo "refusing: $OUT is not empty" >&2; exit 1; }
rel=$(cat "$K/kernel.release-$S")
KERNEL=${KERNEL:-linux-wallace}; PINS_NAME=${PINS:-$KERNEL}; PINS=$HERE/pins/$PINS_NAME
dtb=$(sed -n 's/^_dtb=//p' "$PINS")
export COPYFILE_DISABLE=1

mkdir "$OUT/src"
cp "$K/Image-$S" "$OUT/src/Image"; cp "$K/System.map-$S" "$OUT/src/System.map"; cp "$K/config-$S" "$OUT/src/config"
cp "$K/$dtb-$S.dtb" "$OUT/src/board.dtb"; cp "$K/modroot-$S.tar.zst" "$OUT/src/modroot.tar.zst"
grep -qa "Linux version $rel " "$OUT/src/Image" || { echo "Image is not $rel" >&2; exit 1; }
# The port's module set for wallace-usb, with the kernel's build ID.
python3 "$HERE/../../t6040-usb-module-set.py" --image "$OUT/src/Image" --system-map "$OUT/src/System.map" \
    --modules "$K/modules-$S" "$OUT/usb" >/dev/null
podman run --rm -v "$OUT:/o" "$TAG" tar -C /o/usb --sort=name --owner=0 --group=0 --mtime=@0 --mode=u=rwX,go=rX -cf /o/src/usb-modules.tar "$rel"

rm -rf "$OUT/usb"

if [ "${PIN:-0}" = 1 ]; then
    python3 - "$PINS" "$HERE/PKGBUILD" "$rel" "$OUT/src" <<'P'
import hashlib, re, sys
p, recipe, rel, d = sys.argv[1:]
s = open(p).read()
names = re.search(r"^source=\((.*?)\)", open(recipe).read(), re.S | re.M)[1].split()
sums = [hashlib.sha256(open(f"{d}/{n}", "rb").read()).hexdigest() for n in names]
s = re.sub(r"^_release=.*$", f"_release={rel}", s, flags=re.M)
s = re.sub(r"^sha256sums=\(.*?\)", "sha256sums=(" + "\n            ".join(f"'{x}'" for x in sums) + ")", s, flags=re.S | re.M)
open(p, "w").write(s)
P
fi
grep -qx "_release=$rel" "$PINS" || { echo "$PINS pins another release than $rel (PIN=1 for a new kernel)" >&2; exit 1; }
mkdir "$OUT/src/pins" "$OUT/common"; cp "$HERE/PKGBUILD" "$OUT/src/"; cp "$PINS" "$OUT/src/pins/"
cp "$HERE"/common/{PKGBUILD,check,linux-wallace-check.service,linux-wallace.conf} "$OUT/common/"
# The kernel's own build time, which its version line ends with.
sde=$(LC_ALL=C grep -aoE "Linux version $rel [^#]*#[0-9]+ SMP PREEMPT 20[0-9T:+-]+" "$OUT/src/Image" | head -1 | sed 's/.* //')
[ -n "$sde" ] || { echo "no build time in $K/Image-$S" >&2; exit 1; }
podman run --rm --network none -v "$OUT:/out" -e SDE="$sde" -e WALLACE_KERNEL="$KERNEL" -e WALLACE_PINS="$PINS_NAME" "$TAG" bash -c '
set -euo pipefail
export SOURCE_DATE_EPOCH=$(date -d "$SDE" +%s)
for d in src common; do
    cp -r "/out/$d" "/build-$d" && chown -R build: "/build-$d"
    su -s /bin/bash build -c "set -o pipefail; cd /build-$d && WALLACE_KERNEL=$WALLACE_KERNEL WALLACE_PINS=$WALLACE_PINS SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH PKGEXT=.pkg.tar.zst COMPRESSZST=\"zstd -c -T0 -10 -\" PACKAGER=\"Wallace <wallace@t6040-kbuild>\" makepkg --noconfirm --nodeps 2>&1 | tail -25"
    cp /build-$d/*.pkg.tar.zst /out/
done
cd /out && for p in *.pkg.tar.zst; do b=${p%.pkg.tar.zst}
    bsdtar -xOf "$p" .PKGINFO > "$b.PKGINFO"; bsdtar -tf "$p" | grep -v "^\." | LC_ALL=C sort > "$b.files"; done'
rm -rf "$OUT/src" "$OUT/common"
(cd "$OUT" && shasum -a 256 *.pkg.tar.zst | tee SHA256SUMS)
