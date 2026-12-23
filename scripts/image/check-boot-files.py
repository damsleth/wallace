#!/usr/bin/env python3
"""Do the boot files of a finished image carry OUR device tree and kernel?

  check-boot-files.py <installer directory> <kernel build's board.dtb> <Image> <.config>
  check-boot-files.py --self-test <the same four>      a bundle that passes; each planted fault must be found

Takes the J614s tree out of every Stage 2 on the EFI partition and compares it byte for byte, takes the kernel and its
arguments out of the UKI, and gives tree, config and arguments to scripts/wallace-kernel-defaults-check.py.
Host only, needs dtc.
"""
import runpy
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
STAGE2 = runpy.run_path(str(HERE / "prepare-ctxr-stage2.py"))
BOARD = "apple,j614s"
# What this Mac's Stage 1 may load: docs/stage2-dtbs.md in aura.
OURS = ("m1n1/boot.bin", "m1n1/boot-ctxr.bin", "m1n1/boot-j614s.bin", "m1n1/boot-ctxr-j614s.bin")


def trees(blob):
    """Every device tree of this board in a Stage 2. aura boots the last one, so there must be only one."""
    found, at = [], blob.find(STAGE2["DTB_MAGIC"])
    while at >= 0:
        try:
            if STAGE2["root_compatible"](blob[at:])[0] == BOARD:
                found.append(blob[at:at + struct.unpack_from(">I", blob, at + 4)[0]])
        except (ValueError, IndexError, struct.error):
            pass
        at = blob.find(STAGE2["DTB_MAGIC"], at + 1)
    return found


def sections(uki):
    """The sections of a PE file, as [(name, contents)]."""
    pe = struct.unpack_from("<I", uki, 0x3C)[0]
    if uki[:2] != b"MZ" or uki[pe:pe + 4] != b"PE\0\0":
        raise ValueError("not a PE file")
    count, optional = struct.unpack_from("<H", uki, pe + 6)[0], struct.unpack_from("<H", uki, pe + 20)[0]
    out = []
    for i in range(count):
        at = pe + 24 + optional + 40 * i
        size, _, raw_size, raw = struct.unpack_from("<4I", uki, at + 8)
        out.append((uki[at:at + 8].rstrip(b"\0").decode("ascii", "replace"), uki[raw:raw + min(size, raw_size)]))
    return out


def check(files, dtb, image, config):
    """files: {path on the EFI partition: contents}. Returns what is wrong."""
    bad = []
    bad += [f"{p}: a request to aura that no image may carry" for p in files if p.lower() in ("aura-proxy", "aura-try")]
    for path in OURS:
        if path not in files:
            bad.append(f"{path} is missing")
            continue
        found = trees(files[path])
        if len(found) != 1 or found[0] != dtb:
            bad.append(f"{path}: {len(found)} trees for this Mac" + ("" if len(found) != 1 else ", and it is not ours"))
    ukis = [p for p in files if p.endswith("/linux.efi")]
    if not ukis:
        bad.append("no UKI")
    for path in ukis:
        parts = sections(files[path])
        names = [n for n, _ in parts]
        if any(n.startswith(".dtb") for n in names):
            bad.append(f"{path}: has a device tree of its own, which replaces the one of Stage 2")
        if names.count(".linux") != 1 or names.count(".cmdline") != 1:
            bad.append(f"{path}: not one kernel and one line of arguments")
            continue
        parts = dict(parts)
        if parts[".linux"] != image:
            bad.append(f"{path}: another kernel")
        line = parts[".cmdline"].rstrip(b"\0\n ").decode()
        with tempfile.NamedTemporaryFile(suffix=".dtb") as tree:
            tree.write(dtb)
            tree.flush()
            run = subprocess.run([sys.executable, HERE.parent / "wallace-kernel-defaults-check.py", tree.name, config, line],
                                 capture_output=True, text=True)
        if run.returncode:
            bad.append(f"{path}: defaults check: {(run.stdout + run.stderr).strip()}")
    return bad


def fake_uki(parts):
    """A PE file with just enough in it for sections()."""
    head = b"MZ".ljust(0x3C, b"\0") + struct.pack("<I", 0x40) + b"PE\0\0" + struct.pack("<HHIIIHH", 0xAA64, len(parts), 0, 0, 0, 0, 0)
    at, table, body = len(head) + 40 * len(parts), b"", b""
    for name, data in parts:
        table += name.encode().ljust(8, b"\0") + struct.pack("<4I", len(data), 0, len(data), at + len(body)) + b"\0" * 16
        body += data
    return head + table + body


def self_test(dtb, image, config):
    line = b"root=UUID=0 rw quiet console=tty0 aurora.g15_plus_support=1 drm_aurora.g15_plus_support=0 nohibernate\0"
    stage2, uki = b"aura" + dtb + b"u-boot", "Aurora/limine/linux-aurora/linux.efi"
    good = {path: stage2 for path in OURS}
    good[uki] = fake_uki([(".cmdline", line), (".linux", image)])
    # Another tree of the same size: one letter of the model's name changed.
    other = dtb.replace(b"MacBook", b"MacBooj", 1)
    assert other != dtb
    faults = {
        "another tree": {"m1n1/boot-ctxr-j614s.bin": b"aura" + other},
        "a second tree": {"m1n1/boot.bin": stage2 + other},
        "no tree": {"m1n1/boot-ctxr.bin": b"aura"},
        "a tree in the UKI": {uki: fake_uki([(".cmdline", line), (".linux", image), (".dtbauto", dtb)])},
        "another kernel": {uki: fake_uki([(".cmdline", line), (".linux", image[:-1])])},
        "a request for aura's proxy": {"aura-proxy": b""},
        "no nohibernate": {uki: fake_uki([(".cmdline", line.replace(b" nohibernate", b"")), (".linux", image)])},
        "the wrong GPU driver": {uki: fake_uki([(".cmdline", b"root=UUID=0 rw\0"), (".linux", image)])},
    }
    problems = check(good, dtb, image, config)
    missed = [name for name, change in faults.items() if not check({**good, **change}, dtb, image, config)]
    missed += [] if check({k: v for k, v in good.items() if k != "m1n1/boot-ctxr-j614s.bin"}, dtb, image, config) else ["no confined Stage 2"]
    total = len(faults) + 1
    print(f"self-test: good bundle {'OK' if not problems else problems}, {total - len(missed)} of {total} faults found", *missed)
    return bool(problems or missed)


def main(argv):
    testing = argv[:1] == ["--self-test"]
    argv = argv[testing:]
    if len(argv) != 4:
        sys.exit(__doc__)
    esp, dtb, image, config = Path(argv[0], "esp"), Path(argv[1]).read_bytes(), Path(argv[2]).read_bytes(), argv[3]
    if testing:
        return self_test(dtb, image, config)
    bad = check({str(p.relative_to(esp)): p.read_bytes() for p in esp.rglob("*") if p.is_file()}, dtb, image, config)
    print(*(f"boot files: FAIL: {b}" for b in bad), sep="\n") if bad else print("boot files: OK")
    return bool(bad)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
