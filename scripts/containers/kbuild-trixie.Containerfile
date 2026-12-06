# Wallace kernel build image for the Aurora 7.3 base (BUILDHOST, 2026-11-02): localhost/wallace-kbuild:trixie.
# debian:trixie with the kbuild deps plus Debian's own Rust-for-Linux toolchain, which meets Aurora 7.3's
# minimums (rustc >= 1.85, bindgen >= 0.71.1, libclang >= 17): rustc/rust-src 1.85, bindgen 0.71, clang/lld/llvm 19.
# Builds use LLVM=1 like Aurora. cargo + patch build Aurora's pinned, layout-corrected bindgen 0.73.2
# (tools/aurora-bindgen/build.py): Debian's bindgen 0.71.1 miscomputes some alignments (sched_statistics).
# Build: podman build -t localhost/wallace-kbuild:trixie -f kbuild-trixie.Containerfile .
FROM docker.io/library/debian:trixie
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends \
        build-essential bc bison flex libssl-dev libelf-dev python3 cpio kmod git xz-utils zstd \
        rustc rust-src bindgen rustfmt rust-clippy cargo patch \
        clang-19 lld-19 llvm-19 libclang-19-dev ca-certificates && \
    rm -rf /var/lib/apt/lists/* && \
    for t in clang ld.lld llvm-ar llvm-nm llvm-objcopy llvm-objdump llvm-readelf llvm-strip llvm-ar; do \
        ln -sf /usr/bin/$t-19 /usr/local/bin/$t; done && \
    rustc --version && bindgen --version && clang --version | head -1
