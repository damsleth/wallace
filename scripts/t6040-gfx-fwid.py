#!/usr/bin/env python3
"""Aurora GPU firmware identity of a raw TEXT dump, computed offline (mirrors Aurora drivers/gpu/drm/asahi/fwid.rs).

Identity = SHA-256 of the loaded TEXT with the 8 entropy bytes of the first GKTS and ECAP records zeroed (each record:
4-byte tag, u32 LE length 8, 8 bytes), plus TEXT/DATA sizes and the two record offsets. Aurora's driver refuses any
build whose identity is not in hw/t6040.rs, so this decides whether our 26.5.2 stub's GPU firmware needs a new Build row.

    t6040-gfx-fwid.py TEXT.bin [--data-size 0x138000]   # TEXT dumped read-only from 0x10000bd4000, 0x60000 bytes
    t6040-gfx-fwid.py --self-test

Prints a ready-to-paste Rust FirmwareBuild row and compares against the three 25G83 digests Aurora knows.
"""
import argparse
import hashlib
import struct
import sys

TAGS = (b"GKTS", b"ECAP")
KNOWN_25G83 = {
    "03df75484a7fdd6e4b477f956caa5b4406dfff4d191728627f5310e063876dcd": "25G83 (normalized loaded image)",
    "190cef1946a23dfbde1805926296 31c3b28d0509a17eb76108b7c9a52accd9ac".replace(" ", ""): "25G83 (alternate J616s fill)",
    "d725264d4831b95a5b8a375abf2fb5cdfbd6d7cbc7f1baa2cc8b37ee5d6e5e98": "25G83 (second alternate J616s fill)",
}


def find_entropy(image: bytes):
    offs = []
    for tag in TAGS:
        rec = tag + struct.pack("<I", 8)
        off = image.find(rec)
        if off < 0:
            return None
        offs.append(off)
    return offs


def digest_at(image: bytes, offs):
    buf = bytearray(image)
    for off, tag in zip(offs, TAGS):
        if buf[off:off + 4] != tag or buf[off + 4:off + 8] != struct.pack("<I", 8):
            return None
    for off in offs:
        buf[off + 8:off + 16] = b"\0" * 8
    return hashlib.sha256(bytes(buf)).hexdigest()


def rust_row(name, text_size, data_size, offs, digest):
    b = bytes.fromhex(digest)
    lines = [", ".join(f"0x{x:02x}" for x in b[i:i + 13]) for i in range(0, 32, 13)]
    body = ",\n                    ".join(lines)
    return f"""            crate::fwid::FirmwareBuild {{
                name: "{name}",
                text_size: {text_size:#x},
                data_size: {data_size:#x},
                entropy: [{offs[0]:#x}, {offs[1]:#x}],
                text_sha256: [
                    {body},
                ],
            }},"""


def self_test():
    # The Aurora kunit image: 64 bytes of 0x5a with GKTS at 0 and ECAP at 32.
    img = bytearray(b"\x5a" * 64)
    for off, tag in ((0, TAGS[0]), (32, TAGS[1])):
        img[off:off + 4] = tag
        img[off + 4:off + 8] = struct.pack("<I", 8)
    img2 = bytearray(img)
    img2[8:16] = b"\x11" * 8
    img2[40:48] = b"\x22" * 8
    offs = find_entropy(bytes(img))
    assert offs == [0, 32], offs
    d1, d2 = digest_at(bytes(img), offs), digest_at(bytes(img2), offs)
    assert d1 == d2, "entropy bytes must not change the identity"
    assert digest_at(bytes(img), [4, 32]) is None, "a record not at the offset must be refused"
    img3 = bytearray(img)
    img3[20] ^= 1
    assert digest_at(bytes(img3), offs) != d1, "a TEXT change must change the identity"
    print("self-test OK")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("text", nargs="?")
    ap.add_argument("--data-size", type=lambda v: int(v, 0), default=0x138000)
    ap.add_argument("--name", default="Apple GFX for T6040, macOS 26.5.2 stub (normalized loaded image, Wallace)")
    ap.add_argument("--self-test", action="store_true")
    a = ap.parse_args()
    if a.self_test:
        self_test()
        return 0
    if not a.text:
        ap.error("TEXT dump required")
    image = open(a.text, "rb").read()
    offs = find_entropy(image)
    if offs is None:
        print("no GKTS/ECAP entropy records: not a GFX TEXT image (Aurora would refuse it)")
        return 1
    d = digest_at(image, offs)
    print(f"TEXT {len(image):#x} DATA {a.data_size:#x} entropy {offs[0]:#x}/{offs[1]:#x} sha256 {d}")
    hit = KNOWN_25G83.get(d)
    print(f"Aurora knows this build: {hit}" if hit else "NOT a known 25G83 build: needs a new Build row (and an ABI check)")
    print(rust_row(a.name, len(image), a.data_size, offs, d))
    return 0


if __name__ == "__main__":
    sys.exit(main())
