#!/usr/bin/env bash
# Build a Wallace 7.3 kernel (scripts/t6040-kbuild-aurora.sh) on the M1 host in podman: the default build host
# since 2026-12-17 (10 VM CPUs instead of BUILDHOST's 2). It only builds and never touches the M4.
#
#   usage: t6040-m1-kbuild-aurora.sh <out-dir> <suffix> [VAR=value ...]
#   e.g.:  t6040-m1-kbuild-aurora.sh ~/code/linux-build-out/new new1 REF=<sha> AURORA_PROFILE=daily-dcp \
#              KBUILD_BUILD_TIMESTAMP=2026-11-09T18:00:00+01:00
#
# Writes only into <out-dir> (/out: Image-<suffix>, System.map, config, DTBs, build.<suffix>.log) and the podman volume
# aurora73-build (/build, VM-local XFS: fast and case-sensitive; the tree is in BUILD_DIR, default /build/aurora-wallace,
# which the script git-cleans before every build). Use a fresh <out-dir> per build; never point it at $OUT.
# Inputs copied into <out-dir> only when absent (never replaced while a build may be reading them): the kbuild script
# and dts/aurora/ from this checkout, and Aurora's patched bindgen from ~/code/linux-build-out/aurora-bindgen (built by
# the kernel tree's tools/aurora-bindgen/build.py). Source: SRC (default ~/code/linux, the case-sensitive sparsebundle,
# must be attached) read-only at /home/user/code/linux, the same path as on BUILDHOST.
set -euo pipefail
OUT=${1:?out-dir}; SUF=${2:?suffix}; shift 2
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=$(realpath "${SRC:-$HOME/code/linux}")
git -C "$SRC" rev-parse -q --verify HEAD >/dev/null || { echo "no kernel tree at $SRC: attach the sparsebundle (docs/RUNBOOK.md §6)" >&2; exit 2; }
envs=(-e "ARTIFACT_SUFFIX=$SUF" -e BINDGEN=/out/aurora-bindgen/bin/bindgen)
for kv in "$@"; do case "$kv" in *=*) envs+=(-e "$kv") ;; *) echo "not VAR=value: $kv" >&2; exit 2 ;; esac; done

mkdir -p "$OUT"; OUT=$(realpath "$OUT")
[ -e "$OUT/t6040-kbuild-aurora.sh" ] || cp "$HERE/t6040-kbuild-aurora.sh" "$OUT/"
[ -e "$OUT/dts-aurora" ] || cp -R "$HERE/../dts/aurora" "$OUT/dts-aurora"
[ -e "$OUT/aurora-bindgen" ] || cp -R "$HOME/code/linux-build-out/aurora-bindgen" "$OUT/aurora-bindgen"
(cd "$OUT/aurora-bindgen" && shasum -a 256 -c -s SHA256SUMS) || { echo "aurora-bindgen fails its SHA256SUMS" >&2; exit 2; }

podman volume exists aurora73-build || podman volume create aurora73-build >/dev/null
echo "== m1-kbuild $(date -u +%FT%TZ) out=$OUT src=$SRC env: ${envs[*]}" | tee "$OUT/build.$SUF.log"
# Fixed name: one build at a time shares /build/aurora-wallace. podman 5.x's default seccomp has fchmodat2 (BUILDHOST's
# podman 3.4.4 needed containers/seccomp-podman344-fchmodat2.json).
podman run --rm --name kbuild-m1-aurora \
    -v "$SRC:/home/user/code/linux:ro" -v "$OUT:/out" -v aurora73-build:/build \
    "${envs[@]}" localhost/wallace-kbuild:trixie bash /out/t6040-kbuild-aurora.sh 2>&1 | tee -a "$OUT/build.$SUF.log"
