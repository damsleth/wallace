# mesa-aurora-edge: edge Mesa for the edge kernel (aurora-wip 39a87856)

`mesa` + `vulkan-aurora` from `aurora-silicon/mesa` `39a87856c31f…` (2026-12-17), which pairs with the kernel tag
`aurora-edge-20261217-1238`. `PKGBUILD` is `../mesa-aurora/PKGBUILD` with only the pin and the upstream rename
(`src/asahi` -> `src/aurora`, meson driver `aurora`, `libvulkan_aurora.so`, `aurora_icd.json`). Do not edit it
without rebuilding: each package's `.BUILDINFO` records the PKGBUILD's sha256.

- Build (arm64 host, podman): `scripts/pkg/mesa-aurora-edge/build.sh <empty-out-dir>`; inputs and pins in the script.
- Root: `MESA=aurora-edge scripts/t6040-build-root.sh arch` (packages from `~/code/linux-build-out/pkg/mesa-aurora-edge/`).
- Toolchain caveat: the packages were built against LLVM 23.1.7 and run on the root lock's LLVM 23.1.4 (same soname and
  symbol version; the root build checks `ldd`).
- The PKGBUILD's comments were edited for this repository, so a rebuild gets other package hashes than the ones pinned in
  `scripts/t6040-build-root.arch.guest.sh`. Update those pins with your own.
