#!/usr/bin/env python3
"""Wallace's logo in the Stage 1 of the Mac this runs on. Root, on the installed Wallace, with stage1-logo.py beside it.

It reads the Stage 1 that Recovery enrolled from Wallace's own Recovery volume, changes nothing there, and writes to the EFI partition
  wallace-logo/new   the same files with the other logo, and the manifest with their hashes
  wallace-logo/old   the files as they are now, the way back
  wallace-logo/go    the step for Recovery: puts new (or, with the word back, old) in place and opens the Recovery app, which enrols it
"""
import hashlib
import importlib.util
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

LOGO, ESP = Path('/usr/lib/aurora-boot/wallace.logo'), Path('/boot/efi')
PAYLOADS, RECEIPT = '/Aurora/Recovery/InstallData/AuraPayloads/', '/Aurora/Recovery/State/installation.json'
ENROLLED, RAW, SECURE = 'macho/aura-boot.macho', 'raw/aura-raw.bin', 'macho/aura-secure-boot.macho'
CONFIG = b'AURORA-S1-CFG01\0'

spec = importlib.util.spec_from_file_location('stage1_logo', Path(__file__).with_name('stage1-logo.py'))
stage1_logo = importlib.util.module_from_spec(spec)
spec.loader.exec_module(stage1_logo)

GO = r'''#!/bin/sh
# Recovery > Terminal: sh go puts the Stage 1 with Wallace's logo in place, sh go back the one from before.
# Then the Recovery app opens, and its "Update startup software" enrols it. Nothing is enrolled here.
set -eu
umask 077
here=$(cd "$(dirname "$0")" && pwd)
case ${1:-} in '') to=new ;; back) to=old ;; *) echo "go, or go back"; exit 2 ;; esac
same() { a=$(cksum < "$1") && [ "$a" = "$(cksum < "$2")" ]; }   # Recovery has no cmp
files=$(cd "$here/old" && find . -type f)
found=
root=$(cd "$here/../.." && pwd)
for at in "$root"/*/Aurora/Recovery/InstallData/AuraPayloads; do
    [ -d "$at" ] && [ ! -h "${at%/Aurora/Recovery/InstallData/AuraPayloads}" ] || continue
    for f in $files; do
        same "$at/$f" "$here/old/$f" || same "$at/$f" "$here/new/$f" || continue 2
    done
    [ -z "$found" ] || { echo "STOP: two volumes have this Stage 1. Nothing was changed."; exit 1; }
    found=$at
done
[ -n "$found" ] || { echo "STOP: no volume has the Stage 1 this was made from. Nothing was changed."; exit 1; }
volume=${found%/Aurora/Recovery/InstallData/AuraPayloads}
mount -u -w "$volume"
for f in $files; do
    cat "$here/$to/$f" > "$found/$f.next"
    same "$found/$f.next" "$here/$to/$f" || { echo "STOP: $f was not written whole. Stage 1 is as before."; exit 1; }
done
for f in $files; do mv -f "$found/$f.next" "$found/$f"; done
sync
echo "$volume: the $to Stage 1 is ready to enrol"
exec "$volume/aura"
'''


def only_logo(old, new):
    """The two are the same once the logos are taken out of both."""
    def rest(image):
        left = bytearray(image)
        for places in stage1_logo.streams(image).values():
            for at, length in places:
                left[at:at + length] = bytes(length)
        return left
    return len(old) == len(new) and rest(old) == rest(new)


def prepare(read, esp_uuid, logo):
    """({name: bytes as they are}, {name: bytes with the logo}). read(path) gives a file of the Recovery volume, or None."""
    text, receipt = read(PAYLOADS + 'manifest.json'), json.loads(read(RECEIPT) or b'{}')
    files = json.loads(text)['files']
    if receipt.get('status') != 'installed' or receipt.get('stage1SHA256') != files[ENROLLED]['sha256']:
        raise ValueError('the Stage 1 in the files is not the enrolled one: an update waits in Recovery')
    old, new = {}, {}
    for name in (ENROLLED, RAW, SECURE):
        if name not in files:
            continue
        old[name] = image = read(PAYLOADS + name)
        digest = hashlib.sha256(image or b'').hexdigest()
        if digest != files[name]['sha256']:
            raise ValueError(f'{name} is not the one in the manifest')
        if name != SECURE and (image.count(CONFIG + b'\1\0\0\0') != 1 or esp_uuid.lower().encode() not in image):
            raise ValueError(f'{name} is not set up for this EFI partition')
        new[name] = stage1_logo.replace(image, logo)
        if not only_logo(image, new[name]):
            raise ValueError(f'{name} would differ in more than the logo')
        text = text.replace(digest.encode(), hashlib.sha256(new[name]).hexdigest().encode())
    old['manifest.json'], new['manifest.json'] = read(PAYLOADS + 'manifest.json'), text
    if any(json.loads(text)['files'][name]['sha256'] != hashlib.sha256(new[name]).hexdigest() for name in new if name in files):
        raise ValueError('the new manifest is wrong')
    return old, new


def write(target, old, new):
    part = target.with_name(target.name + '.part')
    shutil.rmtree(part, ignore_errors=True)
    files = {'go': GO.encode()} | {f'old/{n}': d for n, d in old.items()} | {f'new/{n}': d for n, d in new.items()}
    for name, data in files.items():
        (part / name).parent.mkdir(parents=True, exist_ok=True)
        with open(part / name, 'xb') as file:
            file.write(data)
            os.fsync(file.fileno())
        assert (part / name).read_bytes() == data
    part.rename(target)
    os.sync()


def reader(device, slot):
    def read(path):
        done = subprocess.run(['apfuse', 'cat', f'--volume={slot}', path, device], capture_output=True)
        return done.stdout if done.returncode == 0 else None
    return read


def volumes(devices):
    """Every volume with a Wallace or Aurora Recovery payload on these APFS partitions."""
    for device in devices:
        info = subprocess.run(['apfuse', 'info', device], capture_output=True, text=True).stdout
        for line in info.splitlines():
            if line.startswith('volume slot '):
                read = reader(device, line.split()[2].rstrip(':'))
                if read(PAYLOADS + 'manifest.json'):
                    yield read


def main():
    lines = json.loads(subprocess.run(['lsblk', '-Jpo', 'PATH,PARTN,PARTUUID,PARTTYPE,MOUNTPOINT,PKNAME'], check=True,
                                      capture_output=True, text=True).stdout)['blockdevices']
    parts = [p for d in lines for p in [d, *d.get('children', [])]]
    mine = [p for p in parts if p['mountpoint'] == str(ESP)]
    if len(mine) != 1:
        raise ValueError(f'{ESP} is not mounted')
    mine = mine[0]
    target = ESP / 'wallace-logo'
    steps = (f'In Recovery > Utilities > Terminal:\n\n    diskutil mount disk0s{mine["partn"]}; sh /Volumes/*/wallace-logo/go\n\n'
             'Then Update, your password, Restart. The way back is the same line with the word back at its end.')
    if target.exists():
        print(f'{target} is there already.\n{steps}')
        return
    apfs = [p['path'] for p in parts if p['pkname'] == mine['pkname'] and p['parttype'] == '7c3457ef-0000-11aa-aa11-00306543ecac']
    ours = [read for read in volumes(apfs) if mine['partuuid'].lower().encode() in (read(PAYLOADS + ENROLLED) or b'')]
    if len(ours) != 1:
        raise ValueError(f'{len(ours)} Recovery volumes start this Wallace')
    old, new = prepare(ours[0], mine['partuuid'], LOGO.read_bytes())
    if old == new:
        print("Stage 1 has Wallace's logo already.")
        return
    write(target, old, new)
    print(f'Stage 1 {hashlib.sha256(old[ENROLLED]).hexdigest()[:12]} -> {hashlib.sha256(new[ENROLLED]).hexdigest()[:12]}, '
          f'only the logo differs.\n{steps}')


if __name__ == '__main__':
    try:
        main()
    except (ValueError, KeyError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(f'stage1-logo-installed: STOP: {error}')
