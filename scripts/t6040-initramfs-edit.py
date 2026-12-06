#!/usr/bin/env python3
"""Replace or add files in a Wallace initramfs.cpio.gz without extracting it (no root, no mknod).

Parses the newc archive, swaps in the given files, and re-emits it the way
scripts/reproducible-newc.py and the 5034 chain do: "." first, then paths sorted by bytes,
inodes numbered from 1, mtime/uid/gid 0, then zlib level 9 with the fixed gzip header
1f8b0800 00000000 0203. Run with no --put first: the output must equal the input, which
proves the round trip (5034's 895226c1 reproduces).

    t6040-initramfs-edit.py IN.cpio.gz OUT.cpio.gz [--put ARCHIVE_PATH=HOST_FILE[:MODE]] ...
e.g. --put init=scripts/t6040-nvmeroot-init:0755 --put etc/wallace-smptest=scripts/t6040-smptest:0755
"""
from __future__ import annotations

import argparse
import gzip
import io
import os
import struct
import sys
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import importlib.util  # noqa: E402

_spec = importlib.util.spec_from_file_location("newc", Path(__file__).resolve().parent / "reproducible-newc.py")
newc = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(newc)


def parse(raw: bytes):
    entries, off = [], 0
    while True:
        h = raw[off:off + 110]
        assert h[:6] == b"070701", f"bad magic at {off}"
        f = [int(h[6 + 8 * i:14 + 8 * i], 16) for i in range(13)]
        mode, nlink, size, rmaj, rmin, namesize = f[1], f[4], f[6], f[9], f[10], f[11]
        name = raw[off + 110:off + 110 + namesize - 1].decode()
        off += 110 + namesize
        off += (-off) & 3
        data = raw[off:off + size]
        off += size
        off += (-off) & 3
        if name == "TRAILER!!!":
            return entries
        entries.append({"name": name, "mode": mode, "nlink": nlink, "data": data,
                        "rdev": os.makedev(rmaj, rmin) if (rmaj or rmin) else 0})


def gz(data: bytes) -> bytes:
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    body = c.compress(data) + c.flush()
    return (bytes.fromhex("1f8b08000000000002" "03") + body
            + struct.pack("<II", zlib.crc32(data) & 0xffffffff, len(data) & 0xffffffff))


def emit(entries) -> bytes:
    def key(e):
        return b"" if e["name"] == "." else os.fsencode(e["name"][2:])
    out = io.BytesIO()
    inode = 1
    for e in sorted(entries, key=key):
        newc.write_entry(out, inode, e["name"], e["mode"], e["nlink"], e["data"], e["rdev"])
        inode += 1
    newc.write_entry(out, inode, "TRAILER!!!", 0, 1)
    return out.getvalue()


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("inp", type=Path)
    ap.add_argument("out", type=Path)
    ap.add_argument("--put", action="append", default=[])
    a = ap.parse_args()
    raw_in = a.inp.read_bytes()
    entries = parse(gzip.decompress(raw_in))
    by_name = {e["name"]: e for e in entries}
    for spec in a.put:
        arc, host = spec.split("=", 1)
        mode = 0o644
        if ":" in host:
            host, m = host.rsplit(":", 1)
            mode = int(m, 8)
        name = "./" + arc.lstrip("./")
        parent = name.rsplit("/", 1)[0]
        assert parent == "." or parent in by_name, f"parent directory {parent} not in archive"
        e = {"name": name, "mode": 0o100000 | mode, "nlink": 1, "data": Path(host).read_bytes(), "rdev": 0}
        print(f"{'replace' if name in by_name else 'add'} {name} ({len(e['data'])} B, {mode:o})", file=sys.stderr)
        if name in by_name:
            entries.remove(by_name[name])
        entries.append(e)
        by_name[name] = e
    out = gz(emit(entries))
    if not a.put:
        assert out == raw_in, "round trip differs: the archive was not made by the reproducible chain"
        print("round trip identical", file=sys.stderr)
    a.out.write_bytes(out)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
