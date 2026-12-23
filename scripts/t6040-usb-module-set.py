#!/usr/bin/env python3
"""Pack the right USB-C port's modules for wallace-usb: <out>/<uname -r>/{*.ko,SHA256SUMS,kernel-notes.sha256}.

  t6040-usb-module-set.py --image Image --system-map System.map --modules modules-<suffix>/ <out>

kernel-notes.sha256 is the hash of the kernel's .notes section (what /sys/kernel/notes shows, build ID included), cut
from the uncompressed Image with System.map: it tells two builds with the same uname -r apart. Host only.
Refuses an existing set and a module whose vermagic is not the Image's release.
"""
import argparse
import hashlib
import re
import shutil
from pathlib import Path

MODULES = ("tps6598x-core.ko", "dwc3-apple.ko", "sn201202x.ko")

ap = argparse.ArgumentParser()
ap.add_argument("--image", type=Path, required=True)
ap.add_argument("--system-map", type=Path, required=True)
ap.add_argument("--modules", type=Path, required=True)
ap.add_argument("out", type=Path)
a = ap.parse_args()

image = a.image.read_bytes()
sym = {m[2]: int(m[1], 16) for m in re.finditer(r"^([0-9a-f]+) \w (_text|__start_notes|__stop_notes)$", a.system_map.read_text(), re.M)}
notes = image[sym["__start_notes"] - sym["_text"]:sym["__stop_notes"] - sym["_text"]]
assert notes[12:16] == b"GNU\0" or b"GNU\0" in notes, "no GNU build ID where System.map says .notes is"
release = re.search(rb"Linux version (\S+) ", image)[1].decode()

dst = a.out / release
dst.mkdir(parents=True)
sums = []
for name in MODULES:
    data = (a.modules / name).read_bytes()
    assert f"vermagic={release} ".encode() in data, f"{name}: vermagic is not {release}"
    shutil.copyfile(a.modules / name, dst / name)
    sums.append(f"{hashlib.sha256(data).hexdigest()}  {name}\n")
(dst / "SHA256SUMS").write_text("".join(sums))
(dst / "kernel-notes.sha256").write_text(f"{hashlib.sha256(notes).hexdigest()}  /sys/kernel/notes\n")
print(dst, notes.hex())
