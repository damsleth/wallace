# Re-pair Linux to macOS 26.6.2 (25G83), then re-enroll

**Deferred.** Do not run this plan until CJ reopens it. The listed objects and
post-move checks are historical; revalidate the firmware pairing, exact hashes,
allowlist, rollback and current ticket before any 1TR step.

The separate copy on `/Volumes/linux` is the 1TR copy. Update it before CJ
uses the plan.

For CJ, on the M4 (J614s). Written 2026-11-02. This partition is `/Volumes/linux` in macOS
and `/mnt/linux` in Linux.

**Why it works:** the Linux stub is the macOS install on the `m1n1` APFS volume (made on 2026-07-09). Its macOS version
decides the paired firmware Linux boots with, which is 26.5.2 today. Reinstalling 26.6.2 onto that volume re-pairs it. Every
write stays in the `m1n1` volume group and its boot policy. The partition table and this `linux` partition are not touched.

**Never:** point the installer, Disk Utility First Aid or Erase at the internal disk as a whole or at `linux`. Never install
anything other than exactly 26.6.2: Software Update would offer 26.7.x or 27.x.

## 1. Main macOS (Macintosh HD)

Download exactly 26.6.2:

```sh
softwareupdate --fetch-full-installer --full-installer-version 26.6.2
```

Check that `/Applications/Install macOS Tahoe.app` says 26.6.2 (25G83).

**Downloading on another Mac (e.g. the M1) instead:** the app is self-contained (about 16-17 GB) and not tied to the Mac
that fetched it. Package it with `ditto -c -k --sequesterRsrc --keepParent "/Applications/Install macOS Tahoe.app"
~/Tahoe-26.6.2.zip`, move it over the network or an APFS drive (not exFAT), and unpack it on the M4 with `ditto -x -k
Tahoe-26.6.2.zip /Applications/`. Check it with `codesign --verify --deep --strict "/Applications/Install macOS Tahoe.app"`.
The M4 still needs internet during the install (Apple personalizes the OS for this Mac), and 26.6.2 must still be signed then.

## 2. Run the installer and choose the `m1n1` volume

- Use "Show All Disks…" if it only offers Macintosh HD. Choose **`m1n1`**, never Macintosh HD.
- Have the admin password of the macOS user on `m1n1` ready (the one copied there on 07-09).
- It reboots and finishes. Expected (not verified): it comes up in the `m1n1` volume's macOS, now 26.6.2.
  Check with `sw_vers` there.

## 3. 1TR

Shut down, hold power until "Loading startup options", then Options → Utilities → Terminal:

```sh
csrutil disable                  # choose the m1n1 volume if asked
bputil -n -v /Volumes/m1n1       # Permissive for m1n1 only; main macOS stays Full Security
bputil -d -v /Volumes/m1n1       # read-only: confirm it took
```

## 4. Re-enroll the Linux object (still in 1TR)

The reinstall removes the custom boot object. If `/Volumes/linux` is not mounted, mount it in Disk Utility (mount only,
no First Aid). Check the hash, then enroll **bundle-1 first** (single CPU, proven):

```sh
shasum -a 256 /Volumes/linux/wallace-bundle-1/wallace-bundle-1.build1.bin
# 8166205b1e506713dc84b5250d189e27fc8027a175309672e4338c56a58ebcca
kmutil configure-boot -c /Volumes/linux/wallace-bundle-1/wallace-bundle-1.build1.bin \
    --raw --entry-point 2048 --lowest-virtual-address 0 -v /Volumes/m1n1
```

Reboot into Linux. Once that is fine, enroll the 14-CPU daily the same way:

```sh
shasum -a 256 /Volumes/linux/wallace-bundle-1-smp-wfe/wallace-bundle-1-smp-wfe.build1.bin
# 71421ae0d730d023d998c47d4e5ec2fd3fee8e405e8ebefc3142b5ec68b3c7e6
kmutil configure-boot -c /Volumes/linux/wallace-bundle-1-smp-wfe/wallace-bundle-1-smp-wfe.build1.bin \
    --raw --entry-point 2048 --lowest-virtual-address 0 -v /Volumes/m1n1
```

## 5. Back in Linux: tell an agent

The agent runs the read-only post-move checks:
- the m1n1 log (`/dev/mtd0`) shows OS FW `mBoot-18000.161.10`;
- an ADT re-dump and diff;
- the TrustCache memory reservation;
- the GPU nub UUID `5ADD620F-…`;
- the NVMe Flush re-check;
- WiFi and trackpad;
- power at idle.

## If something goes wrong

- **The installer fails, or the `m1n1` volume won't boot:** the main macOS and `linux` are untouched; boot Macintosh HD from 1TR or Startup Disk.
  The `m1n1` volume can be recreated as on 07-09.
- **Linux won't boot on the new stub:** in 1TR enroll the DebugUSB rollback m1n1 the same way and debug from the M1:
  `/Volumes/linux/rollback-m1n1-1394c345.bin`
  (`1394c34504345fff1403340070029a5feedf744b032af02cd22c936026a7e61b`).
- **Back to 26.5.2:** same route with `--full-installer-version 26.5.2` (Apple still signed it on 2026-11-02), then steps 3-4.
