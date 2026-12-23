# Wallace sound packages: speakers (speakerguardd v2), headphones and microphones

**What works:** the J614s's internal speakers play music with these packages. `wallace-media` turns them on at the first start,
after its checks. Half an hour of music passed at −30 dB; at 0 dB, the level since kernel -9, music
is clean at higher volume on our Mac, and Aurora [played noise at full volume](https://github.com/aurora-silicon/speakerguardd/blob/main/packaging/session/gate.json) for five minutes on this model.
**The kernel side:** the J614 speaker interface is in patches 0005 and 0006 of
[linux-wallace-beta3.3](../../../patches/linux-wallace-beta3.3/README.md), the kernel of the image. Without these
patches the supervisor never grants playback and the speakers stay at the kernel's floor.

| Dir | From (alarm-aurora `a808e7ae` unless noted) | Wallace changes |
|---|---|---|
| `pipewire` | `packages/pipewire`: PipeWire 1.6.12 + patches 1000–1018, `pipewire-audio` provides `pipewire-speaker-graph=3` | source pinned to the tag's commit `d3069f76` (same b2sum). Wallace installs only these seven of its packages: `pipewire libpipewire alsa-card-profiles pipewire-alsa pipewire-audio pipewire-jack pipewire-pulse` |
| `speakerguardd-v2` | `packages/speakerguardd-v2`, speakerguardd `8fda6b07` | none; pkgrel 42.2 replaces our 42.1, which had a volume cap of its own |
| `aurora-speaker-upgrade` | `packages/aurora-speaker-upgrade`, same commit | tarball instead of git; **no preset and no install script** (`wallace-audio` runs it); `lzfse` a hard dependency |
| `aurora-audio` | `packages/aurora-audio`, asahi-audio `c60c367c` | no mkinitcpio fragment, alpm hook or install script; `make -j1` (the Makefile races under -j8); depends without `bankstown`, `triforce-lv2`, `lsp-plugins-lv2`, `rtkit`, `alsa-utils-aurora` (the J614 profiles use none of them). Only `aurora-audio` is shipped, not `-legacy-speakers` |
| `alsa-ucm-conf-aurora` | `packages/alsa-ucm-conf-aurora`, `f2be3f4c` | tarball instead of git |
| `lzfse` | `packages/lzfse`, lzfse 1.0 | none |
| `python-cryptography` | Arch's 51.0.1-1 recipe, PyPI sdist | linked against OpenSSL 3 (`openssl-3` headers): ALARM's links `libssl.so.4`, Wallace has openssl 3.6.5 |
| `repo` (not a dir) | ALARM's `python-cffi`, `python-pycparser`, `spandsp` 3.1.2 | none. `python-cryptography` needs the first two; pipewire-audio links `libspandsp.so.4`, which older snapshots do not have |

`aurora-speaker-upgrade` downloads Apple's restore image and reads this Mac's own speaker tuning from it. No Apple
tuning data or firmware is in this repository, and none may be added.

## Build (arm64 host, podman)

```sh
B=~/wallace-av
for p in pipewire speakerguardd-v2 aurora-speaker-upgrade aurora-audio alsa-ucm-conf-aurora lzfse python-cryptography repo; do
  scripts/pkg/av/build.sh $p $B/$p-out1; scripts/pkg/av/build.sh $p $B/$p-out2
done
```

- Container `localhost/wallace-alarm-build:av20261221`: the edge Mesa image plus one `pacman -Syu` (made on first
  use). Fixed `/build/<pkg>` and `SOURCE_DATE_EPOCH`; compare `out1` with `out2` by `cmp`.
- Every package gets a `.needed` file with the libraries it links to. The container has today's ALARM: check the list against the
  system you install on.

## Licences

The recipes, patches and helper files come from
[aurora-silicon/alarm-aurora](https://github.com/aurora-silicon/alarm-aurora) (MIT,
[LICENSE.alarm-aurora](LICENSE.alarm-aurora)). `pipewire/` is Arch Linux packaging
([pipewire/LICENSE](pipewire/LICENSE)) with patches to PipeWire (MIT) that keep their authors. Each package installs its
upstream's licence.
