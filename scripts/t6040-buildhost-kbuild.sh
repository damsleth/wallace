#!/usr/bin/env bash
# Run scripts/t6040-kbuild.sh on BUILDHOST (aarch64 Azure VM, 2 vCPU) in a rootless podman
# container from localhost/wallace-kbuild:bookworm (debian:bookworm + the kbuild deps,
# gcc 12.2.0-14+deb12u1, the same toolchain as the Mac container).
#
#   usage: t6040-buildhost-kbuild.sh <out-dir> <build-name> [VAR=value ...] [-- image]
#
# <out-dir> becomes /out: it must already hold t6040-kbuild.sh, the patches and the dts
# inputs (see docs/RUNBOOK.md "BUILDHOST build host"). <build-name> picks /build/<name> on the
# ephemeral NVMe (/mnt/work/kbuild), so trees survive between runs but not a VM deallocate.
# /src is SRC (default ~/code/linux-buildhost-src), a detached source worktree.
# ~/code/linux is also mounted at its own path so the worktree's .git link resolves. Flags go in as
# separate VAR=value words (never one unquoted string: zsh drops them). Default action "image".
set -euo pipefail
OUT=$(realpath "${1:?out-dir}"); NAME=${2:?build-name}; shift 2
envs=(-e "BUILD_DIR=/build/$NAME" -e "KBUILD_SKIP_DEPS=1")
action=image
while [ $# -gt 0 ]; do
    case "$1" in
        --) shift; action=${1:-image}; break ;;
        *=*) envs+=(-e "$1") ;;
        *) echo "not VAR=value: $1" >&2; exit 2 ;;
    esac
    shift
done
[ -f "$OUT/t6040-kbuild.sh" ] || { echo "$OUT has no t6040-kbuild.sh" >&2; exit 2; }
mkdir -p /mnt/work/kbuild
unset DOCKER_CONFIG  # the profile points it at a missing file; podman then refuses to start
SRC=$(realpath "${SRC:-$HOME/code/linux-buildhost-src}")
# Record the exact invocation at the top of the build log (the kbuild log itself does not).
echo "== buildhost-kbuild $(date -u +%FT%TZ) image=${KBUILD_IMAGE:-localhost/wallace-kbuild:bookworm} out=$OUT name=$NAME src=$SRC action=$action env: ${envs[*]}"
# podman 3.4.4's seccomp profile predates fchmodat2, which glibc 2.41 (trixie) tar uses on symlinks: allow it.
exec podman run --rm --name "kbuild-$NAME" \
    --security-opt seccomp="$(dirname "$(realpath "$0")")/containers/seccomp-podman344-fchmodat2.json" \
    -v "$SRC:/src:ro" -v "$HOME/code/linux:$HOME/code/linux:ro" \
    -v "$OUT:/out" -v /mnt/work/kbuild:/build \
    "${envs[@]}" "${KBUILD_IMAGE:-localhost/wallace-kbuild:bookworm}" \
    nice -n 10 bash /out/t6040-kbuild.sh "$action"
