#!/usr/bin/env python3
"""Put Wallace's logo in the place of Aurora's in a Stage 1, the loader that Recovery enrols.

  stage1-logo.py <wallace.logo> <stage1.bin | stage1.macho>...

aura carries its logo as gzip streams of 256x256 and 128x128 RGBA pixels. Each is replaced by one of exactly the same length, so
nothing else in the file changes or moves. A file where that is not possible stops the build, and no file is written.
"""
import gzip
import struct
import sys
import zlib
from pathlib import Path

MAGIC, SIZES = b'aura_logo_256128', (256 * 256 * 4, 128 * 128 * 4)


def streams(image):
    """{length of the pixels: [(offset, length of the stream)]}"""
    found, at = {}, image.find(b'\x1f\x8b\x08')
    while at >= 0:
        try:
            stream = zlib.decompressobj(31)
            pixels = stream.decompress(image[at:], max(SIZES) + 1)
            if stream.eof and len(pixels) in SIZES:
                found.setdefault(len(pixels), []).append((at, len(image) - at - len(stream.unused_data)))
        except zlib.error:
            pass
        at = image.find(b'\x1f\x8b\x08', at + 3)
    return found


def packed(pixels, length):
    """A gzip stream of exactly this length: an extra field (RFC 1952) takes what is left."""
    data = gzip.compress(pixels, 9, mtime=0)
    room = length - len(data) - 2
    if not 0 <= room < 1 << 16:
        raise ValueError(f'the logo needs {len(data) + 2} bytes and has {length}')
    return data[:3] + b'\x04' + data[4:10] + struct.pack('<H', room) + bytes(room) + data[10:]


def replace(image, logo):
    if not logo.startswith(MAGIC) or len(logo) != len(MAGIC) + sum(SIZES):
        raise ValueError('not a logo of aura\'s format')
    found, result, at = streams(image), bytearray(image), len(MAGIC)
    for size in SIZES:
        pixels, at = logo[at:at + size], at + size
        if len(found.get(size, [])) != 1:
            raise ValueError(f'{len(found.get(size, []))} logos of {size} bytes')
        (start, length), = found[size]
        result[start:start + length] = packed(pixels, length)
        assert gzip.decompress(result[start:start + length]) == pixels
    assert len(result) == len(image)
    return bytes(result)


if __name__ == '__main__':
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    logo, files = Path(sys.argv[1]).read_bytes(), [Path(name) for name in sys.argv[2:]]
    done = {}
    for file in files:
        try:
            done[file] = replace(file.read_bytes(), logo)
        except ValueError as error:
            sys.exit(f'stage1-logo: STOP: {file}: {error}')
    for file, image in done.items():
        file.write_bytes(image)
        print(f'stage1-logo: {file.name}: Wallace\'s logo, {len(image)} bytes as before')
