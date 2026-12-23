#!/usr/bin/env python3
"""leak-check.py: refuse a public Wallace image that carries personal data or Apple's files.

Usage:
  leak-check.py [--deny FILE] TARGET...
  leak-check.py --release-files DIR   scan packages, sources and metadata beside the separately checked image
  leak-check.py --self-check

TARGET is finalize-image's output directory (esp/, boot.img, root.img), a directory tree of a root, one raw ext4, btrfs or
FAT image, or any single file. No network; writes nothing. It needs Python 3.14 (zstd in the library).

Classes, reported by number:
  0  not checked     a file that could not be read or unpacked. Never skipped.
  1  ownership       a file outside /var that no package owns and no build step in GENERATED makes
  2  must be absent  keys, passwords, accounts, histories, saved networks, autologin, passwordless sudo, sshd on
  3  Apple           a known Apple file by SHA-256, name or format
  4  identity        a value from the private deny file, in a file, a file name or the raw image (deleted data counts)

The deny file (default private/leak-deny.txt) holds "<kind> <value>" lines; a rule's number is its line. Every kind in KINDS
must be there. Without the file, or without one of the kinds, nothing is checked and the exit status is 2. A value from it is
never printed: paths are redacted too.

Images need root on Linux to mount. Elsewhere the script starts itself in a container (Containerfile, next to this file);
LEAK_CHECK_PODMAN names another podman command, which must be a rootful one, or docker. The scan itself is the same code on any host.

Exit status: 0 nothing found, 1 something found or not checkable, 2 the check could not run.
What it cannot see: README.md, "Leak check".
"""
import argparse
import bz2
import concurrent.futures
import contextlib
import fnmatch
import hashlib
import io
import lzma
import os
from pathlib import Path
import re
import stat
import struct
import subprocess
import sys
import tarfile
import tempfile
import traceback
import unicodedata
import zipfile
import zlib

try:
    from compression import zstd
except ImportError:
    sys.exit('leak-check: needs Python 3.14 or newer (compression.zstd)')

HERE = Path(__file__).resolve().parent
DENY = HERE.parents[1] / 'private/leak-deny.txt'
APPLE_HASHES = HERE.parent / 't6040-apple-firmware.sha256'
IMAGE = 'localhost/wallace-image-builder:44'
CLASSES = {0: 'not checked', 1: 'ownership', 2: 'must be absent', 3: 'Apple', 4: 'identity'}
SEGMENT, OVERLAP = 32 << 20, 4096
MAX_DEPTH = 8
OUTPUT = '(output)'


class CannotRun(Exception):
    """The check itself is not possible: exit status 2."""


class Unreadable(Exception):
    """One file that could not be unpacked: class 0."""


# ---- Class 4 and private keys: byte patterns -------------------------------------------------------------------------
# A needle is (bytes, fold case, regex or None, class, text). bytes.find is ten times faster than one regex over all rules;
# the regex only confirms what find found.
KINDS = ('name', 'email', 'serial', 'mac', 'ssid', 'host', 'lan', 'uuid', 'path', 'login')
PEM = 'a private key'
SECRETS = [
    (b'PRIVATE KEY', rb'-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY(?: BLOCK)?-----(?:\\r|\\n|\s)+'
                     rb'(?:[A-Za-z-]+: [^\n]*\s+)*([A-Za-z0-9+/=]{32})', PEM),
    (b'private-key', rb'Key: \(private-key|\(11:private-key\(\d+:[a-z]+\(1:[a-z]\d{2,}:', 'a GnuPG private key'),
    (b'PuTTY-User-Key-File-', rb'PuTTY-User-Key-File-\d: ', 'a PuTTY private key'),
    (b'AGE-SECRET-KEY-1', rb'AGE-SECRET-KEY-1[0-9A-Z]{50}', 'an age private key'),
    (b'github_pat_', rb'github_pat_[A-Za-z0-9_]{60}', 'an access token'),
    (b'ghp_', rb'(?<![A-Za-z0-9])ghp_[A-Za-z0-9]{36}(?![A-Za-z0-9])', 'an access token'),
    (b'gho_', rb'(?<![A-Za-z0-9])gho_[A-Za-z0-9]{36}(?![A-Za-z0-9])', 'an access token'),
    (b'sk-ant-', rb'sk-ant-[A-Za-z0-9_-]{40}', 'an access token'),
]
# Test keys that are part of a public program, by key_id(). A hit names the id. Find out whose key it is before you add it.
PUBLIC_KEYS = {
    'bc8a1869c8895c5c',  # made up, leak_check_selftest.py
    # GnuTLS 3.8.14, libgnutls.so (its self-tests) and gnutls-cli
    '6d03bbf47115fad0', '6d416e2f6809f984', '8f642f0351e1761d', 'bbe1aa11658d78c0', 'bc0216ffe02c1af6', 'bf552d2ff30b20f0',
    'cadf1e62661d5d21', 'ff9b66d5e4a259b5', '018cf229766ddc02', '47382ff9d653f755', 'b1789b65fd0f8458', 'e98ebca4e90c9791',
    # mbed TLS 3.6.8, tests/include/test/test_certs.h: in every demo program of Arch's mbedtls3 (ffmpeg needs it through librist)
    '461817dbc11373fa', '873e68d0dcbb6c97', 'ce9559f798f3fd91', 'c337c3611af3183c', '2c96ba3b1b28e57f', 'bc11e24611219090',
}
# "/Users/" also stands in files of Linux packages: their developers' own Macs. A drive letter before it is Windows.
# Look at the hit before you add a name.
UPSTREAM_USERS = (
    'akim', 'kane',  # bison, perl
    'gitlab', 'calum', 'milo', 'nalexander',  # graphviz's changelog, an icon (totem.svg), GTK's Italian texts, Firefox
    'jeremy', 'tjedlicka', 'user', 'Shared',  # Apple's XNU and bootstrap_cmds
    'bob', 'Alice', 'jdoe', 'foo', 'moz',  # made-up names in the manuals of SDL, zoxide and Neovim, and in Firefox
)


def key_id(data, start):
    """A short SHA-256 of the armoured key whose body begins at start. 160 characters reach past what all keys of one kind share."""
    body = data[start:start + 1024].partition(b'-----END')[0].replace(b'\\n', b'').replace(b'\\r', b'')
    return hashlib.sha256(b''.join(body.split())[:160]).hexdigest()[:16]


def rule_needles(kind, value):
    """Every spelling of one denied value: (bytes, fold case, confirming regex or None)."""

    def bounded(spelling, before=rb'0-9A-Za-z', after=rb'0-9A-Za-z'):
        return (spelling.lower(), True, re.compile(
            rb'(?<![' + before + rb'])' + re.escape(spelling) + rb'(?![' + after + rb'])', re.I))
    if kind == 'mac':
        digits = re.sub('[:-]', '', value).lower()
        if not re.fullmatch('[0-9a-f]{12}', digits):
            raise ValueError
        pairs, packed = [digits[i:i + 2] for i in range(0, 12, 2)], bytes.fromhex(digits)
        return [(':'.join(pairs).encode(), True, None), ('-'.join(pairs).encode(), True, None),
                bounded(digits.encode()), (packed, False, None), (packed[::-1], False, None)]
    if kind == 'uuid':
        digits = value.replace('-', '').lower()
        if re.fullmatch('[0-9a-f]{8}', digits):  # a FAT or exFAT volume serial, or the start of a UUID
            return [bounded(digits.encode()), bounded(f'{digits[:4]}-{digits[4:]}'.encode())]
        if not re.fullmatch('[0-9a-f]{32}', digits):
            raise ValueError
        packed = bytes.fromhex(digits)
        dashed = '-'.join((digits[:8], digits[8:12], digits[12:16], digits[16:20], digits[20:]))
        return [(dashed.encode(), True, None), (digits.encode(), True, None), (packed, False, None),
                (packed[3::-1] + packed[5:3:-1] + packed[7:5:-1] + packed[8:], False, None)]  # GPT byte order
    if value == '/Users/':
        return [(b'/Users/', False, re.compile(rb'(?<![A-Za-z]:)/Users/(?!(?:' + '|'.join(UPSTREAM_USERS).encode() + rb')/)(?=[0-9A-Za-z\x80-\xff])'))]  # zsh has /Users/$usr
    if len(value) < 5:
        raise ValueError  # it would match everywhere
    if kind == 'lan':
        needle, fold, _ = bounded(value.encode())
        # avahi-daemon.conf has example addresses in a comment. Not "^#": in btrfs's compressed copy the line break is not beside it.
        return [(needle, fold, re.compile(rb'(?<![0-9.])(?<!#publish-dns-servers=)' + re.escape(needle) + rb'(?![0-9])'))]
    # bytes.lower() folds only ASCII, and macOS splits letters such as å in file names.
    spellings = set()
    for text in (value.lower(), value.upper()):
        spellings |= {unicodedata.normalize(form, text).encode().lower() for form in ('NFC', 'NFD')}
        with contextlib.suppress(UnicodeEncodeError):
            spellings.add(unicodedata.normalize('NFC', text).encode('latin-1').lower())
    return [bounded(text) if kind in ('ssid', 'host') else (text, True, None) for text in sorted(spellings)]


def load_deny(path):
    """The needles of the deny file. Errors name a line, never its text."""
    try:
        lines = Path(path).read_text().splitlines()
    except (OSError, UnicodeDecodeError):
        raise CannotRun(f'the private deny file {path} is missing or unreadable; a public image is never passed without it') from None
    needles, seen = [], set()
    for number, line in enumerate(lines, 1):
        if not line.strip() or line.lstrip().startswith('#'):
            continue
        kind, _, value = line.strip().partition(' ')
        try:
            if kind not in KINDS:
                raise ValueError
            needles += [(*n, 4, f'deny rule {number} ({kind})') for n in rule_needles(kind, value.strip())]
        except ValueError:
            raise CannotRun(f'{path} line {number} is not a valid rule') from None
        seen.add(kind)
    if missing := [kind for kind in KINDS if kind not in seen]:
        raise CannotRun(f'{path} has no rule of kind: {", ".join(missing)}')
    return needles + [(b, False, re.compile(r), 2, what) for b, r, what in SECRETS]


def matches(data, needles):
    """{(class, text): offset} of the needles in data."""
    found, lowered = {}, None
    for needle, fold, regex, cls, what in needles:
        if (cls, what) in found:
            continue
        if fold and lowered is None:
            lowered = data.lower()
        at = -1
        while (at := (lowered if fold else data).find(needle, at + 1)) >= 0:
            match = regex and regex.search(data, max(0, at - 64), at + 1024)
            if regex and not match:
                continue
            if what == PEM:
                key = key_id(data, match.start(1))
                if key not in PUBLIC_KEYS:
                    found.setdefault((cls, f'{what} (id {key})'), at)
                continue
            found[cls, what] = at
            break
    return found


def redact(text, needles):
    data = text.encode(errors='surrogateescape')
    for needle, fold, _, cls, what in needles:
        if cls == 4:
            data = re.sub(re.escape(needle), b'<' + what.encode() + b'>', data, flags=re.I if fold else 0)
    return ''.join(c if c.isprintable() else '?' for c in data.decode(errors='replace'))


# ---- Unpacking -------------------------------------------------------------------------------------------------------
CODECS = [
    (b'\x28\xb5\x2f\xfd', zstd.ZstdDecompressor),
    (b'\x1f\x8b\x08', lambda: zlib.decompressobj(31)),
    (b'\xfd7zXZ\0', lzma.LZMADecompressor),
    (b'BZh', bz2.BZ2Decompressor),
]
CODEC_ERRORS = (zstd.ZstdError, zlib.error, lzma.LZMAError, OSError, EOFError, ValueError)
CLOSED = {b'\x04\x22\x4d\x18': 'lz4', b'\x02\x21\x4c\x18': 'lz4', b'\x89LZO': 'lzop', b'hsqs': 'squashfs',
          b'7z\xbc\xaf\x27\x1c': '7z', b'Rar!': 'rar', b'QFI\xfb': 'qcow2', b'LUKS\xba\xbe': 'LUKS'}


def codec(head):
    for magic, make in CODECS:
        if head.startswith(magic) and (magic != b'BZh' or head[4:10] == b'1AY&SY') and (magic[0] != 0x1f or head[3:4] < b'\x20'):
            return make
    return None


def expand(data):
    """The compressed frames data starts with: (plain bytes, what follows them)."""
    out = []
    while make := codec(bytes(data[:10])):
        stream = make()
        try:
            out.append(stream.decompress(data))
        except CODEC_ERRORS as error:
            raise Unreadable(f'damaged compressed data ({type(error).__name__})') from None
        if not stream.eof:
            raise Unreadable('compressed data ends early')
        data = stream.unused_data
        while re.match(rb'[\x50-\x5f]\x2a\x4d\x18', data):  # zstd's skippable frames
            data = data[8 + int.from_bytes(data[4:8], 'little'):]
    return b''.join(out), data


def cpio(data):
    """(name, mode, bytes) of every member of an initramfs: cpio archives and compressed ones, one after another."""
    at = 0
    while True:
        while data[at:at + 1] == b'\0':
            at = len(data) - len(data[at:].lstrip(b'\0'))
        if at >= len(data):
            return
        if codec(data[at:at + 10]):
            plain, rest = expand(data[at:])
            yield from cpio(plain)
            data, at = rest, 0
            continue
        if data[at:at + 6] not in (b'070701', b'070702'):
            raise Unreadable('unknown data in an initramfs')
        while True:
            try:
                field = [int(data[at + 6 + 8 * i:at + 14 + 8 * i], 16) for i in range(13)]
            except ValueError:
                raise Unreadable('damaged cpio header') from None
            mode, size, length = field[1], field[6], field[11]
            name = data[at + 110:at + 109 + length]
            start = (at + 110 + length + 3) & ~3
            if start + size > len(data) or data[at:at + 5] != b'07070':
                raise Unreadable('cpio archive ends early')
            at = (start + size + 3) & ~3
            if name == b'TRAILER!!!':
                break
            yield os.fsdecode(name).removeprefix('./').lstrip('/'), mode, data[start:start + size]


def pe_sections(data):
    """{name: bytes} of a PE file's sections, or {}."""
    if data[:2] != b'MZ' or len(data) < 64:
        return {}
    pe, = struct.unpack_from('<I', data, 60)
    if data[pe:pe + 4] != b'PE\0\0':
        return {}
    try:
        count, optional = struct.unpack_from('<H', data, pe + 6)[0], struct.unpack_from('<H', data, pe + 20)[0]
        result = {}
        for i in range(count):
            name, size, _, raw, start = struct.unpack_from('<8sIIII', data, pe + 24 + optional + 40 * i)
            if start + min(size, raw) > len(data):
                raise Unreadable('a PE section ends outside the file')
            result.setdefault(name.rstrip(b'\0').decode('latin-1'), data[start:start + min(size, raw)])
        return result
    except struct.error:
        raise Unreadable('damaged PE header') from None


def frames(data, read_on=lambda at: b''):
    """Plain chunks of every compressed frame anywhere in data, as deleted btrfs extents and embedded files are. Best effort:
    most hits of a magic number are chance, so an error only ends that frame."""
    for magic, _ in CODECS:
        at = -1
        while (at := data.find(magic, at + 1)) >= 0:
            if not (make := codec(data[at:at + 10])):
                continue
            stream, feed, used, tail = make(), data[at:at + (1 << 20)], 0, b''
            with contextlib.suppress(*CODEC_ERRORS):
                while feed:
                    plain = tail + stream.decompress(feed)
                    yield at, plain
                    if stream.eof:
                        break
                    tail, used = plain[-OVERLAP:], used + len(feed)
                    feed = data[at + used:at + used + (1 << 20)] or read_on(at + used)


# ---- Classes 1 to 3: names and contents ------------------------------------------------------------------------------
# Files no package owns, each with the build step that makes it. "l" allows only a symbolic link there. A file here is still
# searched for everything else.
GENERATED = [
    # (what fnmatch accepts, kinds, build step)
    ('etc/systemd/*/*.wants/*', 'l', 'systemctl enable'),
    ('etc/systemd/*/*.requires/*', 'l', 'systemctl enable'),
    ('etc/systemd/*/*.service', 'l', 'systemctl enable or mask'),
    ('etc/systemd/*/*.target', 'l', 'systemctl enable or mask'),
    ('etc/systemd/*/*.timer', 'l', 'systemctl enable or mask'),
    ('etc/systemd/*/*.socket', 'l', 'systemctl enable or mask'),
    ('etc/systemd/*/*.path', 'l', 'systemctl enable or mask'),
    ('etc/machine-id', 'f', 'build-image'), ('etc/hostname', 'f', 'build-image'),
    ('etc/locale.conf', 'f', 'build-image'), ('etc/vconsole.conf', 'f', 'build-image'),
    ('etc/default/grub', 'f', 'build-image'), ('etc/os-release', 'l', 'systemd-tmpfiles'), ('etc/*.pacnew', 'f', 'pacman'),
    ('etc/systemd/network/en.network', 'f', 'the ALARM base root'), ('etc/systemd/network/eth.network', 'f', 'the ALARM base root'),
    ('etc/fstab', 'f', 'build-image'), ('etc/resolv.conf', 'l', 'build-image'), ('etc/localtime', 'l', 'build-image'),
    ('etc/NetworkManager/conf.d/20-aurora-dns.conf', 'f', 'build-image'),
    ('etc/mkinitcpio.conf.d/91-aurora-compression.conf', 'f', 'build-image'),
    ('etc/mkinitcpio.conf.d/95-aurora-plymouth.conf', 'f', 'build-image'),
    ('etc/initcpio/install/wallace-image', 'f', 'build-image'), ('etc/pacman.d/wallace-mirrorlist', 'f', 'build-image'),
    ('etc/wallace/TEST-KEY', 'f', 'build-image, only with a throwaway update key'),
    ('etc/plymouth/plymouthd.conf', 'f', 'plymouth-set-default-theme'),
    ('etc/pam.d/polkit-1', 'f', "aurora-sep's pacman hook: Touch ID"),
    ('etc/mkinitcpio.d/*.preset', 'f', "the kernel package's hook"),
    ('etc/aurora/image-layout', 'f', 'finalize-image'), ('usr/lib/aurora/image-format', 'f', 'finalize-image'),
    ('etc/passwd', 'f', 'systemd-sysusers'), ('etc/shadow', 'f', 'systemd-sysusers'),
    ('etc/group', 'f', 'systemd-sysusers'), ('etc/gshadow', 'f', 'systemd-sysusers'),
    ('etc/subuid', 'f', 'useradd'), ('etc/subgid', 'f', 'useradd'),
    ('etc/.pwd.lock', 'f', 'systemd-sysusers'), ('etc/.updated', 'f', 'systemd'), ('etc/shells', 'f', "a shell's install script"),
    ('etc/ld.so.cache', 'f', 'ldconfig'), ('etc/udev/hwdb.bin', 'f', 'systemd-hwdb'), ('usr/lib/udev/hwdb.bin', 'f', 'systemd-hwdb'),
    ('etc/ssl/certs/*', 'fl', 'update-ca-trust'), ('etc/ca-certificates/extracted/*', 'fl', 'update-ca-trust'),
    ('etc/xml/catalog', 'f', 'xmlcatalog'), ('etc/fonts/conf.d/*', 'l', 'fontconfig'),
    ('usr/lib/locale/locale-archive', 'f', 'locale-gen'), ('usr/lib/locale/*/LC_*', 'f', 'locale-gen'),
    ('usr/lib/modules/*/modules.*', 'f', 'depmod'),
    ('usr/lib/gio/modules/giomodule.cache', 'f', 'gio-querymodules'),
    ('usr/lib/gdk-pixbuf-2.0/*/loaders.cache', 'f', 'gdk-pixbuf-query-loaders'),
    ('usr/lib/gtk-*/*/immodules.cache', 'f', 'gtk-query-immodules'),
    ('usr/lib/python*/__pycache__/*.pyc', 'f', 'python'), ('usr/share/*/__pycache__/*.pyc', 'f', 'python'),
    ('usr/libexec/aurora/__pycache__/*.pyc', 'f', 'python, run by update-m1n1'),
    ('usr/share/icons/*/icon-theme.cache', 'f', 'gtk-update-icon-cache'),
    ('usr/share/applications/mimeinfo.cache', 'f', 'update-desktop-database'),
    ('usr/share/applications/intent.cache', 'f', 'update-desktop-database'),
    ('usr/lib/graphviz/config*', 'f', 'dot -c'), ('usr/lib/libvsscript.so', 'l', "ldconfig: VapourSynth's own name for the library"),
    ('usr/share/glib-2.0/schemas/gschemas.compiled', 'f', 'glib-compile-schemas'),
    ('usr/share/info/dir', 'f', 'install-info'), ('usr/share/mime/*', 'f', 'update-mime-database'),
    ('usr/share/vim/vimfiles/doc/tags', 'f', 'vim'), ('usr/share/fonts/*/fonts.*', 'f', 'mkfontscale'),
    ('boot/vmlinuz-*', 'f', "the kernel package's hook"), ('boot/initramfs-*.img', 'f', 'mkinitcpio'),
    ('boot/efi/limine.conf', 'f', 'aurora-limine-update'), ('boot/efi/Aurora/limine/*', 'f', 'aurora-limine-update'),
    ('boot/efi/EFI/BOOT/BOOTAA64.EFI', 'f', 'aurora-limine-update'),
    ('boot/efi/m1n1/*', 'f', 'update-m1n1 and prepare-stage2'), ('boot/efi/aurora/stage1*', 'f', 'finalize-image'),
    # What finalize-image writes beside the images; OUTPUT marks that directory.
    *((f'{OUTPUT}/{name}', 'f', 'finalize-image') for name in (
        'image.json', 'image-layout', 'fstab', 'packages.txt', 'stage2.json', 'initramfs-inventory.txt')),
]
# Written into the initramfs by mkinitcpio itself. Everything else there is a package's file, by path or by content.
INITRAMFS_GENERATED = ['early_cpio', 'init', 'buildconfig', 'config', 'VERSION', 'hooks/*', 'dev/*', 'etc/passwd', 'etc/group', 'etc/shadow',
                       'etc/gshadow', 'etc/fstab', 'etc/initrd-release', 'etc/ld.so.cache', 'etc/ld.so.conf', 'etc/machine-id',
                       'etc/hostname', 'etc/vconsole.conf', 'etc/aurora/image-layout', 'usr/lib/modules/*/modules.*',
                       'usr/lib/udev/hwdb.bin', 'kernel/*',
                       # by the hooks "systemd" and "aurora-kbd-light"
                       'etc/modules-load.d/MODULES.conf', 'usr/lib/udev/rules.d/90-aurora-kbd-light-unlock.rules',
                       # aurora-firstboot's, with the name that build-image changes in it
                       'usr/lib/systemd/system/aurora-initrd-root.service']
# systemd's polkit rules that answer YES: to its own network service, and to people who got the "empower" group from
# "run0 --empower", which asks for a password. Three packages answer YES to one narrow thing: networkmanager-aurora (a wheel
# user at the machine may change its networks), bolt (the same user may allow a Thunderbolt device), upower-aurora (root may
# power off). Read a file before you add it.
POLKIT_ALLOWED = ['usr/share/polkit-1/rules.d/' + name for name in (
    'systemd-networkd.rules', 'empower.rules', 'org.freedesktop.NetworkManager.rules', 'org.freedesktop.bolt.rules',
    'org.freedesktop.upower.rules',
    'org.gtk.vfs.file-operations.rules')]  # gvfs: only starts the helper; each file operation then asks for the password
SUBVOLUMES = {'root': '', 'home': 'home/', 'snapshots': '.snapshots/', 'log': 'var/log/', 'pkg': 'var/cache/pacman/pkg/'}

ABSENT = [(re.compile(pattern), what) for pattern, what in [
    (r'(^|/)authorized_keys2?$|(^|/)\.ssh/.', 'SSH login keys or settings'),
    (r'(^|/)ssh_host_[a-z0-9]+_key', 'an SSH host key'),
    (r'^etc/pacman\.d/gnupg/.|(^|/)\.gnupg/.', 'a GnuPG directory'),
    (r'NetworkManager/system-connections/.|^var/lib/(NetworkManager|iwd|bluetooth|connman)/.', 'saved networks or pairings'),
    (r'^boot/omarchy/|(^|/)luks-key$|^var/lib/aurora/firstboot/(?!pending$)', 'disk encryption state'),
    (r'(^|/)vendorfw/.|(^|/)firmware/vendor/.', "firmware from an owner's Mac"),
    (r'(^|/)\.wallace(/|$)', 'a .wallace working directory'),
    (r'(^|/)(\.(bash|zsh|python|sqlite|psql|node_repl|mysql|ash)_?history|fish_history|\.histfile|\.lesshst|\.viminfo|\.wget-hsts)$', 'a history file'),
    (r'(^|/)(\.netrc|\.git-credentials|\.claude\.json|\.claude/.*|\.config/gh/.*)$', 'a credential store'),
    (r'^(var|run)/log/journal/.|\.journal~?$', 'a systemd journal'),
    (r'^home/.|^\.snapshots/.', 'a file in /home or a snapshot'),
    (r'^(?!usr/lib/tmpfiles\.d/provision\.conf$)(.*/)?provision\.conf$|^var/lib/(speakerguardd|aurora-speaker-upgrade)/.', "one Mac's speaker calibration"),
    (r'(^|/)(brlapi\.key|random-seed|credential\.secret|secret_key)$', 'a per-machine secret'),
    (r'systemd/(system|user)/[^/]+\.(wants|requires|upholds)/(sshd?|dropbear|debug-shell)(@[^/]*)?\.(service|socket)$', 'an enabled remote or root shell'),
]]
APPLE_NAMES = re.compile(r'(^|/)brcm/[^/]*apple|(^|/)apple/isp_|(^|/)tpmtfw|\.(dmg|ipsw|im4p|img4)(\.(zst|xz|gz))?$', re.I)
# Aura's own, and XNU as wallace-xnu builds it from Apple's published source: not Apple's
STAGE1 = re.compile(r'^boot/efi/aurora/stage1(-secure)?\.macho$|^usr/share/aura/stage1/[^/]*\.macho$|^xnu/xnu-\d+/kc-free\.bin\.xz$', re.I)
TRACKPAD = 'a1f4131d0cb7caf6fa15b19f47725458a6d7b0e3a34f15169339d5541663d9e2'
AUTOLOGIN = re.compile(rb'(?ms)^\s*ExecStart\s*=[^\n]*(?:--autologin|agetty\s[^\n]*-a\s)|^\s*AutomaticLoginEnable\s*=\s*true'
                       rb'|^\s*\[initial_session\]|^\s*autologin-user\s*=\s*\S|^\[Autologin\][^\[]*^User\s*=\s*\S')
PSK = re.compile(rb'(?m)^[ \t]*(?:psk|sae_password|wep[_-]key\d)[ \t]*=[ \t]*[^\s#]')


def account_problems(name, data):
    for line in data.decode(errors='replace').splitlines():
        field = line.split(':')
        if len(field) < 2:
            continue
        if not field[1]:
            if name.rstrip('-') != 'gshadow':  # there it only means that the group has no password
                yield 'an empty password'
        elif not re.fullmatch(r'[!*x]+', field[1]):
            yield 'a password hash'
        if name.startswith('passwd') and len(field) > 2 and field[2].isdigit() and 1000 <= int(field[2]) < 60000:
            yield 'a user account'


def content_problems(path, data, owned):
    """Class 2 by content, for one file."""
    if match := re.search(r'(?:^|/)etc/((?:passwd|shadow|gshadow)-?)$', path):
        yield from set(account_problems(match[1], data))
    if path.endswith('etc/machine-id') or path == 'var/lib/dbus/machine-id':
        if path == 'etc/machine-id' and data != b'uninitialized\n' or re.match(rb'[0-9a-f]{32}', data):
            yield 'a machine-id that is not "uninitialized"'
    if len(data) > 1 << 20 or b'\0' in data[:4096]:
        return
    if re.search(r'^etc/(sudoers(\.d/|$)|doas\.conf$)', path):
        if re.search(rb'(?m)^[^#\n]*(NOPASSWD|!authenticate|\bnopass\b)', data):
            yield 'passwordless sudo'
    if '/polkit-1/rules.d/' in path and path.endswith('.rules') and path not in POLKIT_ALLOWED:
        if re.search(rb'(?m)^(?!\s*(?://|\*)).*(Result\.YES|return\s*["\']yes)', data):
            yield 'a polkit rule that answers YES'
    if re.search(r'(^|/)systemd/|(^|/)(greetd|gdm3?|lightdm|sddm[^/]*|plasmalogin[^/]*)(/|$)', path) and AUTOLOGIN.search(data):
        yield 'automatic login'
    if '-preset/' in path and re.search(rb'(?m)^\s*enable\s+(sshd?|dropbear|debug-shell)\b', data):
        yield 'a preset that enables a remote or root shell'
    if not (owned and re.match(r'usr/share/(doc|man|info|gtk-doc|help)/', path)) and PSK.search(data):
        yield 'a saved Wi-Fi password'


class Scan:
    """The state every worker process has: rules, Apple hashes, and what the packages own."""

    def __init__(self, needles, apple, owned, contents=frozenset(), has_root=True):
        self.needles, self.apple, self.owned, self.contents = needles, apple, owned, contents
        self.has_root = has_root

    def generated(self, path, kind):
        if path.startswith('boot/efi/'):  # FAT ignores case: Aurora/ and aurora/ are one directory there
            return any(kind in kinds and fnmatch.fnmatchcase(path.lower(), pattern.lower()) for pattern, kinds, _ in GENERATED)
        return any(kind in kinds and fnmatch.fnmatchcase(path, pattern) for pattern, kinds, _ in GENERATED)

    def entry(self, path, kind, data, where, initramfs=False):
        """Judge one directory entry: (hits, SHA-256 of its contents). path has no leading slash; kind is f, l, d or o."""
        self.hits, self.digests = [], set()
        hit = lambda cls, what: self.hits.append((cls, where, what))
        name = os.fsencode(path) + (b'\n' + data if kind == 'l' else b'')
        for cls, what in matches(name, self.needles):
            hit(cls, what + ' in the name')
        if kind != 'd' or path.startswith(('home/', '.wallace', '.snapshots/')):
            for pattern, what in ABSENT:
                if pattern.search(path):
                    hit(2, what)
            if APPLE_NAMES.search(path):
                hit(3, "a name of one of Apple's files")
        if kind == 'd':
            return self.hits, self.digests
        if kind == 'f':
            for problem in content_problems(path, data, path in self.owned):
                hit(2, problem)
            self.blob(data, path, where)
        if initramfs:
            if self.has_root and kind == 'f' and not self.known_in_initramfs(path):
                hit(1, 'in the initramfs, but no package has it')
        elif not path.startswith('var/') and path not in self.owned and not self.generated(path, kind):
            hit(1, 'no package owns it and no build step makes it')
        return self.hits, self.digests

    def known_in_initramfs(self, path):
        real = re.sub(r'^(bin|sbin|usr/sbin)/', 'usr/bin/', re.sub(r'^(usr/)?lib64/', 'usr/lib/', re.sub(r'^lib/', 'usr/lib/', path)))
        return real in self.owned or bool(self.digests & self.contents) or any(fnmatch.fnmatchcase(path, p) for p in INITRAMFS_GENERATED)

    def blob(self, data, path, where, depth=0):
        """Search one file's bytes and everything packed inside it."""
        if depth and APPLE_NAMES.search(path):
            self.hits.append((3, where, "a name of one of Apple's files"))
        digest = hashlib.sha256(data).hexdigest()
        self.digests.add(digest)
        if digest in self.apple:
            self.hits.append((3, where, "one of Apple's files, by SHA-256"))
        found = matches(data, self.needles)
        if len(data) <= 4 << 20 and b'\0' in data:  # UTF-16 text, once its zero bytes are gone
            found |= matches(data.replace(b'\0', b''), self.needles)
        head = data[:512]
        if data[:8] in (b'\xcf\xfa\xed\xfe\x0c\0\0\x01', b'\xcf\xfa\xed\xfe\x07\0\0\x01') and not STAGE1.match(path):
            self.hits.append((3, where, 'a Mach-O program'))
        if head[:1] == b'0' and re.match(rb'0.{1,6}\x16\x04(IM4P|IMG4|IM4M)', head, re.S) or data[-512:-500] == b'koly\0\0\0\4\0\0\2\0':
            self.hits.append((3, where, "an Apple firmware or disk image"))
        try:
            if depth > MAX_DEPTH:
                raise Unreadable(f'packed more than {MAX_DEPTH} levels deep')
            for magic, name in CLOSED.items():
                if head.startswith(magic):
                    raise Unreadable(f'this check cannot open {name} data')
            if codec(head[:10]):
                plain, rest = expand(data)
                if plain[:6] in (b'070701', b'070702'):
                    self.initramfs(data, where)
                elif rest.strip(b'\0'):
                    raise Unreadable('unknown data after the compressed part')
                else:
                    self.blob(plain, path, where, depth + 1)
            elif head[:6] in (b'070701', b'070702'):
                self.initramfs(data, where)
            elif head[4:8] == b'zimg':
                start, size = struct.unpack_from('<II', data, 8)
                self.blob(data[start:start + size], path, where + '!kernel', depth + 1)
            elif head[:2] == b'MZ':
                sections = pe_sections(data)
                for name in ('.linux', '.initrd', '.cmdline', '.ucode', '.dtb'):
                    if name in sections:
                        self.blob(sections[name], path, f'{where}!{name}', depth + 1)
                if '.linux' not in sections:  # a kernel carries its configuration as a gzip in the middle
                    for _, plain in frames(data):
                        found |= matches(plain, self.needles)
            elif head[:4] == b'PK\x03\x04':
                with zipfile.ZipFile(io.BytesIO(data)) as archive:
                    for item in archive.infolist():
                        self.blob(archive.read(item), item.filename, f'{where}!{item.filename}', depth + 1)
            elif head[257:262] == b'ustar':
                with tarfile.open(fileobj=io.BytesIO(data)) as archive:
                    for item in archive:
                        if item.isfile():
                            self.blob(archive.extractfile(item).read(), item.name, f'{where}!{item.name}', depth + 1)
        except Unreadable as error:
            self.hits.append((0, where, str(error)))
        except (zipfile.BadZipFile, tarfile.TarError, struct.error, NotImplementedError, RuntimeError, *CODEC_ERRORS) as error:
            self.hits.append((0, where, f'cannot be unpacked ({type(error).__name__})'))
        self.hits += [(cls, where, what) for cls, what in found]

    def initramfs(self, data, where):
        for name, mode, content in cpio(data):
            kind = {stat.S_IFREG: 'f', stat.S_IFLNK: 'l', stat.S_IFDIR: 'd'}.get(stat.S_IFMT(mode), 'o')
            inner = Scan(self.needles, self.apple, self.owned, self.contents, self.has_root)
            hits, _ = inner.entry(name, kind, content, f'{where}!{name}', initramfs=True) if kind != 'o' else ([], None)
            self.hits += hits


# ---- Workers ---------------------------------------------------------------------------------------------------------
SCAN = None


def start_worker(*state):
    global SCAN
    SCAN = Scan(*state)


def check_files(batch):
    """Judge [(file, path in the installed system, name to report)]."""
    hits, digests = [], set()
    for file, path, where in batch:
        try:
            mode = os.lstat(file).st_mode
            kind = {stat.S_IFREG: 'f', stat.S_IFLNK: 'l', stat.S_IFDIR: 'd'}.get(stat.S_IFMT(mode), 'o')
            data = os.fsencode(os.readlink(file)) if kind == 'l' else Path(file).read_bytes() if kind == 'f' else b''
            found, sums = SCAN.entry(path, kind, data, where)
            hits += found
            if path in SCAN.owned:
                digests |= sums
            if hasattr(os, 'listxattr'):
                for name in os.listxattr(file, follow_symlinks=False):
                    value = os.getxattr(file, name, follow_symlinks=False)
                    hits += [(cls, where, what + ' in an attribute') for cls, what in matches(name.encode() + b'\0' + value, SCAN.needles)]
        except (OSError, MemoryError) as error:
            hits.append((0, where, f'cannot be read ({type(error).__name__})'))
    return hits, digests


def check_raw(image, start, where):
    """Search one segment of a raw image, in use or not, and every compressed extent that begins in it."""
    hits = {}
    try:
        with open(image, 'rb') as stream:
            stream.seek(start)
            data = stream.read(SEGMENT + OVERLAP)
            if data.count(0) == len(data):
                return []

            def read_on(at):
                stream.seek(start + at)
                return stream.read(1 << 20)
            for key, at in matches(data, SCAN.needles).items():
                hits[key] = start + at
            for at, plain in frames(data, read_on):
                for key in matches(plain, SCAN.needles):
                    hits.setdefault(key, start + at)
    except (OSError, MemoryError) as error:
        return [(0, where, f'cannot be read ({type(error).__name__})')]
    return [(cls, f'{where} raw bytes near {at:#x}', what) for (cls, what), at in hits.items()]


# ---- Volumes ---------------------------------------------------------------------------------------------------------
def filesystem(file):
    with open(file, 'rb') as stream:
        head = stream.read(0x10048)
    if head[0x10040:0x10048] == b'_BHRfS_M':
        return 'btrfs'
    if head[0x438:0x43a] == b'\x53\xef':
        return 'ext4'
    if head[0x1fe:0x200] == b'\x55\xaa' and (head[0x52:0x57] == b'FAT32' or head[0x36:0x39] == b'FAT'):
        return 'vfat'
    if b'EFI PART' in (head[0x200:0x208], head[0x1000:0x1008]):
        raise CannotRun(f'{file} is a partitioned disk; give the partitions or the finalized output')
    return None


@contextlib.contextmanager
def mounted(image, kind):
    """The image, mounted read-only without replaying a journal."""
    options = {'btrfs': 'ro,rescue=nologreplay,subvolid=5', 'ext4': 'ro,noload', 'vfat': 'ro'}[kind]
    run = lambda *command: subprocess.run(command, check=True, text=True, stdout=subprocess.PIPE).stdout.strip()
    with tempfile.TemporaryDirectory(prefix='leak-check.') as scratch:
        point = Path(scratch, 'mnt')
        point.mkdir()
        try:
            loop = run('losetup', '--find', '--show', '--read-only', str(image))
        except (OSError, subprocess.CalledProcessError):
            raise CannotRun(f'cannot attach {image} to a loop device') from None
        try:
            try:
                run('mount', '-t', kind, '-o', options, loop, str(point))
            except subprocess.CalledProcessError:
                raise CannotRun(f'cannot mount {image}') from None
            try:
                # The kernel answers a second btrfs with the same ID with the first one it has mounted.
                if run('findmnt', '-n', '-o', 'SOURCE', '--target', str(point)).split('[')[0] != loop:
                    raise CannotRun(f'another copy of {image} is mounted; unmount it first')
                yield point
            finally:
                run('umount', str(point))
        finally:
            run('losetup', '--detach', loop)


def tree_files(base, prefix, where, subvolumes=False):
    """[(file, path in the installed system, name to report)] of a tree, and what could not be listed."""
    files, hits = [], []

    def failed(error):
        hits.append((0, f'{where}:{os.path.relpath(error.filename, base)}', 'cannot be listed'))
    for directory, folders, names in os.walk(base, onerror=failed):
        for name in folders + names:
            file = os.path.join(directory, name)
            path = os.path.relpath(file, base)
            place = prefix + path
            if subvolumes:
                top, _, rest = path.partition('/')
                if top not in SUBVOLUMES:
                    hits.append((1, f'{where}:/{path}', 'outside every known subvolume'))
                elif not rest:
                    continue
                place = SUBVOLUMES.get(top, f'{top}/') + rest
            files.append((file, place, f'{where}:/{place}'))
    return files, hits


def package_files(files):
    """Every path pacman's database in this tree says a package owns, or None without a database."""
    owned = None
    for file, path, _ in files:
        if re.fullmatch(r'var/lib/pacman/local/[^/]+/files', path):
            text = Path(file).read_text(errors='surrogateescape')
            block = text.partition('%FILES%\n')[2].partition('\n\n')[0]
            owned = (owned or set()) | {line for line in block.splitlines() if not line.endswith('/')}
    return owned


def check(targets, needles):
    """All hits in the targets."""
    apple = {line.split()[0] for line in APPLE_HASHES.read_text().splitlines() if line.strip()} | {TRACKPAD}
    hits, files, images = [], [], []
    with contextlib.ExitStack() as mounts:
        def add_image(image, prefix=None):
            kind = filesystem(image)
            if kind is None:
                files.append((str(image), image.name, image.name))
                return
            images.append(image)
            base = mounts.enter_context(mounted(image, kind))
            if prefix is None:
                prefix = '' if kind == 'btrfs' or (base / 'etc').is_dir() else {'ext4': 'boot/', 'vfat': 'boot/efi/'}[kind]
            add_tree(base, prefix, image.name, subvolumes=kind == 'btrfs' and not (base / 'etc').is_dir())

        def add_tree(base, prefix, where, subvolumes=False):
            found, problems = tree_files(base, prefix, where, subvolumes)
            files.extend(found)
            hits.extend(problems)
        for target in map(Path, targets):
            if not target.is_dir():
                add_image(target)
            elif (target / 'root.img').exists() or (target / 'boot.img').exists():
                for part in ('root.img', 'boot.img'):
                    if filesystem(target / part) is None:
                        raise CannotRun(f'{target / part} is not a filesystem image')
                add_image(target / 'root.img', '')
                add_image(target / 'boot.img', 'boot/')
                add_tree(target / 'esp', 'boot/efi/', 'esp')
                files += [(str(p), f'{OUTPUT}/{p.name}', p.name) for p in sorted(target.iterdir()) if p.name not in ('root.img', 'boot.img', 'esp')]
            else:
                add_tree(target, '', target.name or '/')
        if not files:
            raise CannotRun('there is nothing to check')
        owned = package_files(files)
        if owned is None:
            hits.append((1, 'packages', 'no pacman database, so ownership cannot be checked'))
        paths = {path for _, path, _ in files}
        if owned is not None and 'etc/machine-id' not in paths:
            hits.append((2, 'etc/machine-id', 'is missing; it must read "uninitialized"'))
        # /boot last: an initramfs is judged by the contents of the packages' files.
        first = [f for f in files if not f[1].startswith('boot/')]
        last = [f for f in files if f[1].startswith('boot/')]
        contents = set()
        for part in (first, last):
            state = (needles, apple, owned or set(), contents, owned is not None)
            batches = [part[i:i + 200] for i in range(0, len(part), 200)]
            for found, digests in run_jobs(check_files, [(batch,) for batch in batches], state):
                hits += found
                contents |= digests
        segments = [(str(i), at, i.name) for i in images for at in range(0, i.stat().st_size, SEGMENT)]
        for found in run_jobs(check_raw, segments, (needles, apple, set())):
            hits += found
    return hits


def run_jobs(job, calls, state):
    if len(calls) < 4:
        start_worker(*state)
        return [job(*call) for call in calls]
    with concurrent.futures.ProcessPoolExecutor(os.process_cpu_count(), initializer=start_worker, initargs=state) as pool:
        return [future.result() for future in [pool.submit(job, *call) for call in calls]]


def report(hits, needles, limit=100):
    """Print the hits, redacted; the exit status."""
    lines = sorted({(cls, redact(where, needles), what) for cls, where, what in hits})
    for cls in CLASSES:
        mine = [line for line in lines if line[0] == cls]
        for _, where, what in mine[:limit]:
            print(f'FAIL class {cls} ({CLASSES[cls]}): {where}: {what}')
        if len(mine) > limit:
            print(f'FAIL class {cls} ({CLASSES[cls]}): {len(mine) - limit} more')
    print('leak-check: ' + ('FAILED: ' if lines else 'passed: ') +
          ', '.join(f'class {cls} {sum(line[0] == cls for line in lines)}' for cls in CLASSES))
    return 1 if lines else 0


# ---- Where to run ----------------------------------------------------------------------------------------------------
def can_mount():
    return sys.platform == 'linux' and os.geteuid() == 0


def in_container(arguments, deny=None, targets=()):
    """Run this script in a rootful container that may mount loop devices, and nothing more: no network, no other device."""
    podman = os.environ.get('LEAK_CHECK_PODMAN', 'podman --connection podman-machine-default-root'
                            if sys.platform == 'darwin' else 'sudo podman').split()
    if subprocess.run(podman + ['image', 'inspect', IMAGE], capture_output=True).returncode:
        raise CannotRun(f'no container image {IMAGE}: {" ".join(podman)} build -t {IMAGE} {HERE}')
    cpus = os.environ.get('LEAK_CHECK_CPUS', '2')
    command = podman + ['run', '--rm', '--name', f'wallace-leak-check-{os.getpid()}', '--network', 'none',
                        '--cpus', cpus, '--cap-add', 'SYS_ADMIN', '--cap-add', 'MKNOD',
                        '--security-opt', 'label=disable', '--security-opt', 'apparmor=unconfined', '--device', '/dev/loop-control', '--device-cgroup-rule', 'b 7:* rwm',
                        '-v', f'{HERE.parent}:/wallace/scripts:ro']
    if deny:
        command += ['-v', f'{Path(deny).resolve()}:/wallace/private/leak-deny.txt:ro']
    inside = []
    for number, target in enumerate(targets):
        target = Path(target).resolve(strict=True)
        inside.append(f'/in/{number}/{target.name}')
        command += ['-v', f'{target}:{inside[-1]}:ro']
    # The container's /dev has only the loop nodes that existed when it started.
    nodes = 'for i in $(seq 0 63); do [ -e /dev/loop$i ] || mknod /dev/loop$i b 7 $i; done; exec "$@"'
    return subprocess.run(command + [IMAGE, 'sh', '-c', nodes, 'sh', 'python3', '-I', '-X', f'cpu_count={cpus}', '/wallace/scripts/image/leak-check.py',
                                     *arguments, *inside]).returncode


def needs_mount(target):
    target = Path(target)
    return (target / 'root.img').exists() or (target / 'boot.img').exists() if target.is_dir() else filesystem(target) is not None


def release_files(root, needles):
    """Scan the staged files. A split source is one archive, even across src tags."""
    apple = {line.split()[0] for line in APPLE_HASHES.read_text().splitlines() if line.strip()} | {TRACKPAD}
    scan = Scan(needles, apple, set(), has_root=False)
    scan.hits, scan.digests = [], set()
    groups = {}
    for p in sorted(root.rglob('*')):
        rel = p.relative_to(root)
        if rel.parts[0] in ('image', 'installer') or p.is_dir():
            continue
        name = str(rel)
        scan.hits.extend((cls, name, what) for cls, what in matches(os.fsencode(name), needles))
        part = re.fullmatch(r'(.+)\.part(\d+)', p.name) if rel.parts[0] == 'source' else None
        key = part[1] if part else name
        groups.setdefault(key, []).append((int(part[2]) if part else 1, p))
    if not groups:
        raise CannotRun('no release files')
    for name, pieces in groups.items():
        pieces.sort()
        if [n for n, _ in pieces] != list(range(1, len(pieces) + 1)):
            raise CannotRun('missing or duplicate source part')
        scan.blob(b''.join(p.read_bytes() for _, p in pieces), name, name)
        scan.digests.clear()
    return scan.hits


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--release-files', type=Path)
    parser.add_argument('--deny', default=DENY, help='the private deny file')
    parser.add_argument('--self-check', action='store_true', help='plant one made-up item of each kind; every one must be found')
    parser.add_argument('target', nargs='*')
    args = parser.parse_args()
    try:
        if args.self_check:
            sys.path.insert(0, str(HERE))
            sys.dont_write_bytecode = True
            import leak_check_selftest
            status = leak_check_selftest.run(sys.modules[__name__])
            return status if can_mount() or status else in_container(['--self-check'])
        if args.release_files:
            needles = load_deny(args.deny)
            return report(release_files(args.release_files, needles), needles)
        if not args.target:
            parser.error('nothing to check')
        needles = load_deny(args.deny)
        for target in args.target:
            if not Path(target).exists():
                raise CannotRun(f'{target} does not exist')
        if any(map(needs_mount, args.target)) and not can_mount():
            return in_container([], args.deny, args.target)
        return report(check(args.target, needles), needles)
    except CannotRun as error:
        print(f'leak-check: NOT RUN: {error}', file=sys.stderr)
    except Exception as error:  # an unexpected message could hold a denied value: name only the kind and the place
        lines = ' < '.join(str(frame.lineno) for frame in reversed(traceback.extract_tb(error.__traceback__)))
        print(f'leak-check: NOT RUN: {type(error).__name__} at line {lines}', file=sys.stderr)
    return 2


if __name__ == '__main__':
    sys.exit(main())
