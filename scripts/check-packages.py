#!/usr/bin/env python3
"""check-packages.py: programs in Arch packages that cannot start on a Mac with Wallace, found without starting them.

Usage: check-packages.py <directory>...        the four repositories of a snapshot, together; 2.4 GB take half a minute
       check-packages.py --self-check

  FAIL  a program or library whose parts lie closer together than 16 KiB, the size of a memory page on Apple silicon: the kernel
        or ld.so refuses it
  FAIL  a program in /usr/bin that needs, itself or through its libraries, one which no package here has. Arch Linux ARM rebuilds
        programs late: on 2026-12-23 its darktable still asked for an older OpenEXR and JPEG XL
What it cannot see: a program that has 4096 written in its own code, and one that starts and then fails. Exit 1 when something FAILs.
"""
import concurrent.futures
from pathlib import Path
import struct
import sys
import tarfile

PAGE = 16384
# Small programs that their package brings although it does not ask for what they need.
OPTIONAL = {'arpd', 'btpclient', 'gxditview', 'otfview', 'pinentry-qt', 'qv4l2', 'sensord', 'ZXingQtCamReader'}


def read(data):
    """(the alignment if it is too small, the libraries it needs) of one ELF file for AArch64; data is the whole file."""
    if data[:6] != b'\x7fELF\x02\x01' or struct.unpack_from('<HH', data, 16) not in ((2, 183), (3, 183)):
        return None, []
    offset, = struct.unpack_from('<Q', data, 32)
    size, count = struct.unpack_from('<HH', data, 54)
    parts = [struct.unpack_from('<IIQQQQQQ', data, offset + i * size) for i in range(count)]
    loads = [p for p in parts if p[0] == 1]
    small = next((p[7] for p in loads if p[7] < PAGE or (p[3] - p[2]) % PAGE), None)
    entries = [e for p in parts if p[0] == 2 for e in struct.iter_unpack('<QQ', data[p[2]:p[2] + p[5] // 16 * 16])]
    names = next((v - p[3] + p[2] for t, v in entries if t == 5 for p in loads if p[3] <= v < p[3] + p[5]), 0)
    return small, [data[names + v:data.index(b'\0', names + v)].decode() for t, v in entries if t == 1]


def check(package):
    """(complaints, {program or library: what it needs}, names of the programs, {link: its target}) of one package."""
    found, needs, programs, links = [], {}, [], {}
    with tarfile.open(package, 'r|*') as archive:
        for member in archive:
            path = Path(member.name)
            if member.issym():
                links[path.name] = Path(member.linkname).name
            elif '.so' in path.name:
                needs.setdefault(path.name, [])
            if member.isfile() and member.size > 64 and path.suffix not in ('.o', '.a', '.ko'):
                stream = archive.extractfile(member)
                head = stream.read(4)
                if head == b'\x7fELF':
                    small, libraries = read(head + stream.read())
                    if small is not None:
                        found.append(f'FAIL  {package.name}: {path} is aligned to {small} bytes')
                    needs[path.name] = [Path(name).name for name in libraries]
                    if str(path.parent) == 'usr/bin':
                        programs.append(path.name)
    return found, needs, programs, links


def missing(program, needs, links):
    """The libraries that no package has, as ld.so would look for them: from the program on, through each library."""
    seen, todo, gone = set(), [program], set()
    while todo:
        name = todo.pop()
        for _ in range(4):  # a link to a link
            name = name if name in needs else links.get(name, name)
        if name not in needs:
            gone.add(name)
        elif name not in seen:
            seen.add(name)
            todo += needs[name]
    return gone


def self_check():
    def elf(align, address, needs=b''):
        text = b'\0' + needs + b'\0'
        head = b'\x7fELF\x02\x01'.ljust(16, b'\0') + struct.pack('<HHIQQQIHHHHHH', 3, 183, 1, 0, 64, 0, 0, 64, 56, 2, 0, 0, 0)
        dynamic = struct.pack('<QQQQQQ', 5, address + 224, 1, 1, 0, 0)
        return (head + struct.pack('<IIQQQQQQ', 1, 5, 0, address, address, 224 + len(text), 0, align)
                + struct.pack('<IIQQQQQQ', 2, 6, 176, 0, 0, 48, 0, 8) + dynamic + text)
    assert read(elf(65536, 65536, b'libfoo.so.1')) == (None, ['libfoo.so.1']) and read(b'text') == (None, [])
    assert read(elf(4096, 0))[0] == 4096 and read(elf(65536, 4096))[0] == 65536
    needs = {'a': ['liba.so.1'], 'liba.so.1.2': ['libb.so.3', 'liba.so.1'], 'b': []}
    assert missing('a', needs, {'liba.so.1': 'liba.so', 'liba.so': 'liba.so.1.2'}) == {'libb.so.3'} and not missing('b', needs, {})
    print('check-packages: self-check passed')


if __name__ == '__main__':
    if sys.argv[1:] == ['--self-check']:
        sys.exit(self_check())
    files = [f for a in sys.argv[1:] for f in sorted(Path(a).glob('*.pkg.tar.*')) if f.suffix not in ('.sig', '.part')]
    if not files:
        sys.exit(__doc__)
    with concurrent.futures.ProcessPoolExecutor() as pool:
        results = list(pool.map(check, files))
    needs, links = ({k: v for r in results for k, v in r[i].items()} for i in (1, 3))
    lines = [line for r in results for line in r[0]]
    lines += [f'FAIL  {f.name}: {p} needs {" ".join(sorted(gone))}, which no package here has' for f, r in zip(files, results)
              for p in r[2] if p not in OPTIONAL and (gone := missing(p, needs, links))]
    print(*lines, f'{len(files)} packages, {len(lines)} problems', sep='\n')
    sys.exit(bool(lines))
