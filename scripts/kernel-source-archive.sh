#!/usr/bin/env bash
# The complete source of one released kernel, as the GPL asks: Linux with our patches applied, and in wallace/ the device
# trees, patches, configuration and scripts it was built with.
#   usage: kernel-source-archive.sh <linux repo> <base commit> <wallace repo> <wallace commit> <config> <out>.tar.zst
# For the public image set IMAGE_REF to the built Linux commit. CONFIG must sit beside the actual
# t6040-kbuild-aurora.sh and run.sh. BASE is then the Aurora commit before our patches.
# Writes only the archive. The linux repo needs the base commit; it is not changed and needs no checkout.
set -euo pipefail
LINUX=$1 BASE=$2 WALLACE=$3 REV=$4 CONFIG=$5 OUT=$6
name=$(basename "$OUT" .tar.zst)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
cp "$CONFIG" "$TMP/config"
date=$(git -C "$WALLACE" log -1 --format=%cI "$REV")
if [ -n "${IMAGE_REF:-}" ]; then
    git -C "$WALLACE" archive "$REV" -- dts/aurora scripts/pkg/linux-wallace/{PKGBUILD,build.sh,pins/image,dtb.sh} \
        scripts/t6040-usb-module-set.py scripts/containers/kbuild-trixie.Containerfile LICENSE | tar -x -C "$TMP"
    pins=$TMP/scripts/pkg/linux-wallace/pins/image
    ref=$(git -C "$LINUX" rev-parse --verify "$IMAGE_REF^{commit}")
    git -C "$LINUX" merge-base --is-ancestor "$BASE" "$ref"
    grep -q -- "-g${ref:0:12}$" "$pins" && grep -q "$(shasum -a 256 "$TMP/config" | cut -d' ' -f1)" "$pins" ||
        { echo "image pins disagree with the Linux commit or config" >&2; exit 1; }
    git -C "$LINUX" diff --binary "$BASE" "$ref" > "$TMP/image.patch"
    git -C "$LINUX" rev-parse "$BASE^{commit}" "$ref" > "$TMP/commits"
    for f in run.sh t6040-kbuild-aurora.sh; do
        sed 's|/home/[^/]*/code/linux|/src/linux|g' "$(dirname "$CONFIG")/$f" > "$TMP/$f"
    done
    tree=$(git -C "$LINUX" rev-parse "$ref^{tree}")
else
    git -C "$WALLACE" archive "$REV" -- dts/aurora patches/linux-wallace-7.3 scripts/t6040-kbuild-aurora.sh \
        scripts/containers/kbuild-trixie.Containerfile .github/workflows/kernel-7.3-daily.yml LICENSE | tar -x -C "$TMP"

    # apply the patches in an index and an object store of our own
    objects=$(cd "$LINUX" && cd "$(git rev-parse --git-path objects)" && pwd)
    mkdir "$TMP/.objects"
    export GIT_INDEX_FILE=$TMP/.index GIT_OBJECT_DIRECTORY=$TMP/.objects GIT_ALTERNATE_OBJECT_DIRECTORIES=$objects
    git -C "$LINUX" read-tree "$BASE"
    for p in "$TMP"/patches/linux-wallace-7.3/0*.patch; do git -C "$LINUX" apply --cached --whitespace=nowarn "$p"; done
    tree=$(git -C "$LINUX" write-tree)
fi
add=()
while IFS= read -r f; do
    d=$(dirname "$f"); [ "$d" = . ] && d= || d=$d/
    add+=("--prefix=$name/wallace/$d" "--add-file=$TMP/$f")
done < <(cd "$TMP" && find . -type f -not -path './.objects/*' -not -name .index | sed 's|^\./||' | sort)
git -C "$LINUX" archive --format=tar "--mtime=$date" "${add[@]}" "--prefix=$name/" "$tree" |
    zstd -q -f -T"${ZSTD_NBTHREADS:-0}" -12 -o "$OUT"
echo "$name: Linux ${BASE:0:12}, tree $tree"
