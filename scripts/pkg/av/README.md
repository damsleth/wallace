# Wallace AV packages: speakers (speakerguardd v2) and camera userland, 2026-12-21

The packages an `AV=1` Arch root adds (`scripts/t6040-build-root.sh`, guest block `AV`). They replace the earlier
`scripts/pkg/speakerguardd`, which never switched the kernel's speaker interface and so could never play.

**What works:** the J614s's internal speakers played noise bursts at six levels with these packages, with the amps
capped at −30 dB. Music, speech, long playback and any level above the cap are untested, and nothing here enables the
speakers by default. The camera packages have not produced a picture. **The kernel side is not in this repository:**
the J614 speaker interface and its −30 dB ceiling are in a kernel branch that is not published here yet. Without it the
supervisor never grants playback and the speakers stay at the kernel's floor.

| Dir | From (alarm-aurora `a808e7ae` unless noted) | Wallace changes |
|---|---|---|
| `pipewire` | `packages/pipewire`: PipeWire 1.6.12 + patches 1000–1018, `pipewire-audio` provides `pipewire-speaker-graph=3` | source pinned to the tag's commit `d3069f76` (same b2sum). The root installs only the seven splits its lock has: `pipewire libpipewire alsa-card-profiles pipewire-alsa pipewire-audio pipewire-jack pipewire-pulse` |
| `speakerguardd-v2` | `packages/speakerguardd-v2`, speakerguardd `8fda6b07` | installed `gate.json` caps `j614s` at −30 dB (`operating_volume_cap_db`), pairing the kernel's J614 lease ceiling; pkgrel 42.1 |
| `aurora-speaker-upgrade` | `packages/aurora-speaker-upgrade`, same commit | tarball instead of git; **no preset and no install script** (never enabled; run by hand); `lzfse` a hard dependency |
| `aurora-audio` | `packages/aurora-audio`, asahi-audio `c60c367c` | no mkinitcpio fragment, alpm hook or install script; `make -j1` (the Makefile races under -j8); depends without `bankstown`, `triforce-lv2`, `lsp-plugins-lv2`, `rtkit`, `alsa-utils-aurora` (the J614 profiles use none of them). Only `aurora-audio` is shipped, not `-legacy-speakers` |
| `alsa-ucm-conf-aurora` | `packages/alsa-ucm-conf-aurora`, `f2be3f4c` | tarball instead of git |
| `lzfse` | `packages/lzfse`, lzfse 1.0 | none |
| `python-cryptography` | Arch's 51.0.1-1 recipe, PyPI sdist | linked against OpenSSL 3 (`openssl-3` headers): ALARM's links `libssl.so.4`, the root has openssl 3.6.5 |
| `repo` (not a dir) | ALARM's `python-cffi`, `python-pycparser`, `spandsp` 3.1.2 | none. cffi/pycparser are not in the lock; pipewire-audio links `libspandsp.so.4`, the lock's spandsp 0.0.6 has `.so.2`. Its other downloads (libtiff, libjpeg-turbo, …) are in the lock and not shipped |

`aurora-speaker-upgrade` downloads Apple's restore image and reads this Mac's own speaker tuning from it. No Apple
tuning data or firmware is in this repository, and none may be added. The camera setfile is Apple data too: an `AV=1`
build needs your own copy (`ISP_SETFILE`), and no script to extract it is published here.

## Build (arm64 host, podman)

```sh
B=~/code/linux-build-out/pkg/av
for p in pipewire speakerguardd-v2 aurora-speaker-upgrade aurora-audio alsa-ucm-conf-aurora lzfse python-cryptography repo; do
  scripts/pkg/av/build.sh $p $B/$p-out1; scripts/pkg/av/build.sh $p $B/$p-out2
done
```

- Container `localhost/wallace-alarm-build:av20261221`: the edge Mesa image plus one `pacman -Syu` (made on first
  use). Fixed `/build/<pkg>` and `SOURCE_DATE_EPOCH`; compare `out1` with `out2` by `cmp`.
- Every package gets `.needed` (ELF NEEDED sonames). The root runs the 2026-11-11 lock, the container today's
  ALARM: a soname the lock does not provide fails the guest's `ldd` gate.
- Then copy the shipped files (the list in the guest's `AV_PKGS`) into `$B/ship/` (the host's default `AV_DIR`).
- Some PKGBUILD comments were edited for this repository, and ALARM moves on, so your packages will not match the
  hashes in `AV_PKGS`. Update the pins with your own.

## Licences

The recipes, patches and helper files come from
[aurora-silicon/alarm-aurora](https://github.com/aurora-silicon/alarm-aurora) (MIT,
[LICENSE.alarm-aurora](LICENSE.alarm-aurora)). `pipewire/` is Arch Linux packaging
([pipewire/LICENSE](pipewire/LICENSE)) with patches to PipeWire (MIT) that keep their authors. Each package installs its
upstream's licence.
