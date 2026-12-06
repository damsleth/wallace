# Wallace kernel build image with Rust (BUILDHOST, 2026-11-02): localhost/wallace-kbuild-rust:bookworm.
# Base: localhost/wallace-kbuild:bookworm (debian:bookworm + kbuild deps, gcc 12.2.0-14+deb12u1).
# Adds the Rust-for-Linux toolchain at the minimums of our 6d2e54a0d tree
# (scripts/min-tool-version.sh: rustc 1.85.0, bindgen 0.71.1), pinned exactly, plus libclang
# 16 for bindgen (our tree needs libclang >= 15.0.0, min-tool-version.sh llvm; Aurora 7.3 needs >= 17,
# which bookworm lacks: use a trixie image for that tree). Build: podman build -t localhost/wallace-kbuild-rust:bookworm -f kbuild-rust.Containerfile .
FROM localhost/wallace-kbuild:bookworm
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends \
        clang-16 libclang-16-dev llvm-16 lld-16 curl ca-certificates xz-utils && \
    rm -rf /var/lib/apt/lists/*
ENV RUSTUP_HOME=/opt/rust/rustup CARGO_HOME=/opt/rust/cargo PATH=/opt/rust/cargo/bin:$PATH \
    LIBCLANG_PATH=/usr/lib/llvm-16/lib
RUN curl -sSf https://sh.rustup.rs -o /tmp/rustup-init.sh && \
    sh /tmp/rustup-init.sh -y --no-modify-path --profile minimal --default-toolchain 1.85.0 && \
    rustup component add rust-src rustfmt clippy && \
    cargo install --locked --version 0.71.1 bindgen-cli && \
    rm -rf /opt/rust/cargo/registry /tmp/rustup-init.sh && \
    rustc --version && bindgen --version
