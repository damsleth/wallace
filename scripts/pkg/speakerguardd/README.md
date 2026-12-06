# speakerguardd v2 package (ticket 5056, CJ option B)

The speaker protection engine for the J614s on the Wallace 7.3 kernel, packaged for the Arch Linux ARM root.
**Recipe only: it is not in the root build's PKGS, and it enables nothing.**

- **Source:** `aurora-silicon/speakerguardd` branch `v2`, commit `ee37e5cfbedabb994f745fb0c7f504aa588ff8e7`
  (2026-11-08, PR #110 merge), as the GitHub archive tarball. sha256
  `5172a3ef5fcaac341f59abcb1e227084789b2951bcea861dfc286b71b0024e32`. MIT. Upstream calls it "1.0.0-alpha, under
  development … Not for use yet".
- **Why v2:** our 67a6fea7 macaudio gates the speakers on the v2 "Speaker Protection" lease and keeps every speaker
  volume write-denied, so protection has to attenuate in the signal path.
  - v2's supervisor holds the lease. Its LV2 plugin runs macOS's spp3 unit with V/I sense inside the PipeWire
    filter-chain.
  - A ported speakersafetyd could only gate.
  - Aurora's own shipping distribution still runs the legacy daemons, on a kernel patched back to the old interlock
    (`alarm-aurora` `packages/linux-aurora/0001-restore-legacy-speaker-protection.patch`). Our kernel keeps the v2
    interface, so v2 is the engine that fits it.

## Build (BUILDHOST, ALARM container)

```sh
scripts/pkg/speakerguardd/build.sh /mnt/work/pkgbuild/sgd-out1
scripts/pkg/speakerguardd/build.sh /mnt/work/pkgbuild/sgd-out2
cmp /mnt/work/pkgbuild/sgd-out1/speakerguardd-*.pkg.tar.* /mnt/work/pkgbuild/sgd-out2/speakerguardd-*.pkg.tar.*
```

- `check()` runs upstream's CI tests: `cargo test --workspace --release`, `gen.py --check` and the three session
  test scripts. A failure fails the build.
- The release profile is the workspace's: `codegen-units = 1`, thin LTO, `panic = "abort"`. The build is native
  glibc, not upstream's static musl target.
- Two identical packages, plus the sha256, are what a root pin needs later (the `MESA=aurora` pattern). If the two
  builds differ, record what differs: Rust LTO and debuginfo paths are the usual suspects, and
  `SOURCE_DATE_EPOCH`/`CARGO_HOME` are fixed by `build.sh`.

## What it installs

| Path | What |
|---|---|
| `/usr/bin/speakerguardd` | the supervisor: the "Speaker Protection" owner, path integrity, faults |
| `/usr/bin/aurora-speaker-tuning` | reads, validates and compiles the Mac's tuning bundle into `params.bin` |
| `/usr/lib/lv2/sgv2.lv2/` | the protection plugin (`libsgv2_lv2.so`, `manifest.ttl`, `sgv2.ttl`), hosted by PipeWire's filter-chain (needs `lilv`) |
| `/usr/libexec/speakerguardd/` | `speakerguardd-{gate,provision,selfcheck,session}` with `gen.py`, `wiring.py`, `fixtures/` |
| `/usr/share/speakerguardd/gate.json` | the fleet gate's build policy (`units_at_parity`, deny/override) |
| `/usr/lib/systemd/system/` | `speakerguardd`, `-provision`, `-selfcheck`, `-switchtest`, `-sleep`, `-seat` (`.service`, plus `-seat.path`) |
| `/usr/lib/systemd/user/` | `speakerguardd-graph`, `speakerguardd-session` |

**Not installed on purpose:**
- SELinux policy;
- `legacy-gate.conf` (no legacy daemon in our root);
- upstream's `install-dev.sh`;
- any preset or enable symlink.

## What it does NOT contain, and what has to happen before it can run

1. **The tuning bundle (Apple data).** macOS's `AID34` folder plus the per-unit speaker calibration, collected on
   this Mac's own macOS with the Aurora installer's tool (`tools/speaker-tuning/collect-macos.sh`, then
   `install-linux.sh`).
   - It stays on the machine, read-only in macOS, and is **never committed**.
   - `speakerguardd-provision` looks for it in the vendor-firmware tree, or in the ESP's `vendorfw/firmware.tar`;
     `/etc/speakerguardd/provision.conf` can point elsewhere.
2. **Kernel and DT (option C):** macaudio's J614 entry has `enable_speakers = false`, and `t6040-j614s.dts` disables
   `&sound` and the six amps. Both flip only in a C trial object.
3. **The self-check is option C.** It runs after provisioning, under its own grant. It plays a zero-sample stream
   (silent, but the amps are powered) and toggles each amp's VSENSE/ISENSE through ALSA. Our kernel allows the lease
   owner to do that (`macaudio_sense_owner_check`), so it can pass on our kernel. But it is an amp write and needs CJ.
4. **The fleet gate qualifies the board automatically.** It needs the spp3 unit at parity in `gate.json`, a silent
   self-check record for this board, blob and kernel, and an installer extraction from this Mac's own macOS. Until
   then every unit's `ExecCondition` refuses, and the speakers stay at the kernel floor.

## Cross-checks for whoever runs it first

- **V/I in use:** v2's LV2 plugin takes the sense channels as inputs (`sgv2-lv2/src/lib.rs` port layout), so the spp3
  closed loop (CL: IMONScale 3.75, VMONScale 14, Reb range 3–5.5 Ω, a 43.07 Hz pilot) should be active on the J614s,
  not only the open-loop thermal model. Confirm it in the self-check record or the plugin's state.
- **Nothing compiled is committed:** `params.bin` and the bundle are Apple-derived, so they stay on the machine.

## Built (wallace-buildhost, BUILDHOST, 2026-11-09)
Two runs of `build.sh` (`/mnt/work/pkgbuild/sgd-out1`, `sgd-out2`) in `localhost/wallace-alarm-build:20260805`, run at CJ's
request. Both passed `check()` (makepkg stops on a failing test; the session-script tests ran 53, OK) and gave the same
package, byte for byte:

    21b453bc0c766d2db286a9828c5342bc8966a9df3851c629681bf857f4f5e9e0  speakerguardd-1.0.0alpha1.r20261108.gee37e5cf-1-aarch64.pkg.tar.xz

Kept at `~/code/linux-build-out/pkg/speakerguardd/` on BUILDHOST. Not in any root, not enabled (5056 option B).
