# mesa-aurora: G16S Mesa for the Wallace Arch root (ticket 5049)

Stock Mesa (ALARM `mesa 26.2.6`) has no Apple G16S (M4 / T6040) support. This builds `aurora-silicon/mesa`
`aurora-wip` at a pinned commit as the ALARM packages `mesa` and `vulkan-asahi` (epoch 1, version
`26.3.0_devel.<date>.g<sha>`, newer than stock, so it replaces it).

- Container: `scripts/containers/alarm-build.sh` (official ALARM rootfs, sha256 pinned to the Arch root lock).
- Build: `scripts/pkg/mesa-aurora/build.sh /mnt/work/pkgbuild/outN` (fixed `/build/mesa` tree and
  `SOURCE_DATE_EPOCH` = the commit time, for repeatable output).
- Drivers: Gallium asahi + llvmpipe + softpipe (GL, GLES2/3, EGL, GBM, GLX); Vulkan asahi. No video codecs, no
  rusticl, no Vulkan layers, no lavapipe.

## Why this commit

The Mesa side must speak the drm/asahi UAPI of the Wallace 7.3 kernel (Aurora `ce759008` + carries).
Checked by compiling both `asahi_drm.h` copies and printing every constant, struct size
and field offset (C):

- every constant both define has the same value, and every shared struct field has the same offset;
- the only size differences are `drm_asahi_cmd_compute` (kernel 200, Mesa 128) and `drm_asahi_cmd_render` (kernel 448,
  Mesa 320): the kernel reads commands with `read_up_to`/`read_supported` and zero-fills the tail (C:
  `drivers/gpu/drm/asahi/queue/mod.rs`), so a shorter, prefix-identical userspace struct is accepted;
- `drm_asahi_vm_create.flags` (kernel) is `pad` in Mesa: G16 requires 0 (C: `file.rs` vm_create), which Mesa sends;
- the Mesa-only flags (`RENDER_STAGE_PREFIXES`, `WHOLE_ATTACHMENTS`, `SHADER_WRITES`, `COMPUTE_NO_QUERY_ACCESS`, ...)
  are set only when the kernel advertises the matching feature bit, or only on M5 (C: `src/asahi/vulkan/hk_queue.c`,
  `hk_native_write_class.h`).

`aurora-wip` is the repository's default branch. `m4/pr-mesa-bringup` and `main` are older (I: header line counts and
branch dates). Updating the pin means re-running that UAPI comparison.
