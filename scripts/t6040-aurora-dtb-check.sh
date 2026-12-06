#!/usr/bin/env bash
# Builds the overlay DTB in /mnt/work/kbuild/aurora73.
# Compile Wallace's Aurora-base J614s DT (no Rust needed): copies dts/aurora/*.dts into the Aurora build tree.
set -euo pipefail
unset DOCKER_CONFIG
podman run --rm -e "REF=${REF:?set REF to the source branch or commit}" -v /home/user/code/linux:/home/user/code/linux:ro -v /mnt/work/kbuild:/build -v /home/user/code/wallace/dts/aurora:/wdts:ro \
  localhost/wallace-kbuild:trixie bash -c '
set -euo pipefail
cd /build/aurora73
git -c advice.detachedHead=false checkout -q -f "$(git -C /home/user/code/linux rev-parse "$REF")" 2>/dev/null || { git fetch -q /home/user/code/linux "$REF" && git checkout -q -f FETCH_HEAD; }
git log --oneline -1
cp /wdts/*.dts* arch/arm64/boot/dts/apple/
[ -f .config ] || make -s ARCH=arm64 LLVM=1 defconfig
make ARCH=arm64 LLVM=1 apple/t6040-j614s-wallace.dtb apple/t6040-j614s-wallace-p2.dtb apple/t6040-j614s-wallace-p3.dtb 2>&1 | tail -40
sha256sum arch/arm64/boot/dts/apple/t6040-j614s-wallace*.dtb
'
