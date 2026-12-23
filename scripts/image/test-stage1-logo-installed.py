#!/usr/bin/env python3
"""stage1-logo-installed.py and its step for Recovery, with a made-up Stage 1. Seconds, no root."""
import gzip
import hashlib
import importlib.util
import json
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

spec = importlib.util.spec_from_file_location('it', Path(__file__).with_name('stage1-logo-installed.py'))
it = importlib.util.module_from_spec(spec)
spec.loader.exec_module(it)
UUID, SIZES = '01234567-89ab-cdef-0123-456789abcdef', it.stage1_logo.SIZES
logo = it.stage1_logo.MAGIC + b'\x55' * sum(SIZES)
body = it.CONFIG + b'\1\0\0\0' + bytes(4) + UUID.encode()
stage1 = b'head' + b''.join(gzip.compress(os.urandom(500) + bytes(n - 500)) + b'gap' for n in SIZES) + body + b'STACKBOT'


def volume(change=None, receipt=None):
    files = {it.ENROLLED: b'macho' + stage1, it.RAW: stage1, it.SECURE: b'secure' + stage1, 'raw/boot.bin': b'stage 2'}
    manifest = {'schema': 2, 'files': {n: {'sha256': hashlib.sha256(d).hexdigest(), 'bytes': len(d)} for n, d in files.items()}}
    sums = manifest['files']
    if change:
        files[change] += b'x'
    return {it.PAYLOADS + n: d for n, d in files.items()} | {
        it.PAYLOADS + 'manifest.json': json.dumps(manifest, sort_keys=True).encode(),
        it.RECEIPT: json.dumps({'status': 'installed', 'stage1SHA256': receipt or sums[it.ENROLLED]['sha256']}).encode()}


def refused(files, uuid=UUID):
    try:
        it.prepare(files.get, uuid, logo)
    except ValueError as error:
        return print('ok   refused:', error)
    raise SystemExit('FAIL: not refused')


refused(volume(change=it.ENROLLED))
refused(volume(receipt='0' * 64))
refused(volume(), uuid='f' * 8 + UUID[8:])
good = volume()
old, new = it.prepare(good.get, UUID, logo)
assert sorted(old) == sorted(new) and all(old[n] != new[n] and len(old[n]) == len(new[n]) for n in old)
assert all(it.only_logo(old[n], new[n]) for n in old if n != 'manifest.json') and not it.only_logo(b'a' + stage1, b'b' + stage1)
again = good | {it.PAYLOADS + n: d for n, d in new.items()}
again[it.RECEIPT] = json.dumps({'status': 'installed', 'stage1SHA256': hashlib.sha256(new[it.ENROLLED]).hexdigest()}).encode()
assert len(set(map(str, it.prepare(again.get, UUID, logo)))) == 1
print('ok   only the logo and its hashes change; a second time changes nothing')

with tempfile.TemporaryDirectory() as tmp:
    top = Path(tmp).resolve()
    esp, disk, tools = top / 'V/EFI - WALLA', top / 'V/My Wallace', top / 'bin'
    esp.mkdir(parents=True), tools.mkdir(), (top / 'V/Macintosh HD').symlink_to(disk)
    for path, data in good.items():
        (disk / path[1:]).parent.mkdir(parents=True, exist_ok=True), (disk / path[1:]).write_bytes(data)
    for path, text in {tools / 'mount': 'echo "mount $*"', disk / 'aura': 'echo "app opens"'}.items():
        path.write_text(f'#!/bin/sh\n{text}\n'), path.chmod(0o755)
    for tool in 'sh dirname find cat cksum mv sync'.split():   # all in macOS Recovery, seen in its image; cmp and shasum are not
        (tools / tool).symlink_to(shutil.which(tool))
    it.write(esp / 'wallace-logo', old, new)

    def go(word=''):
        done = subprocess.run(['sh', '-c', f'sh "{top}"/V/*/wallace-logo/go {word}'], capture_output=True, text=True,
                              env=os.environ | {'PATH': str(tools)})
        return done.returncode, done.stdout

    def holds(want):
        return all((disk / path[1:]).read_bytes() == want.get(path.removeprefix(it.PAYLOADS), data) for path, data in good.items())
    for word, want in (('', new), ('', new), ('back', old), ('', new)):
        code, said = go(word)
        assert code == 0 and said.endswith('app opens\n') and f'mount -u -w {disk}\n' in said and holds(want), said
    (disk / it.PAYLOADS[1:] / it.RAW).write_bytes(old[it.RAW])   # stopped half way: the next go finishes it
    assert go()[0] == 0 and holds(new) and not list(disk.rglob('*.next'))
    (disk / it.PAYLOADS[1:] / it.RAW).write_bytes(b'another')
    code, said = go()
    assert code == 1 and 'Nothing was changed' in said and (disk / it.PAYLOADS[1:] / it.RAW).read_bytes() == b'another'
print('ok   go and go back put the right files in place, and another Stage 1 is left alone')
