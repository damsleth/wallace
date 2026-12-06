#!/usr/bin/env python3
"""Derive J614 wiring from a recorded DTB, with synthetic J616 tuning only.

Usage: test-j614-wiring.py SPEAKERGUARDD_SOURCE J614_DTB
Only reads the supplied files. It does not open ALSA or any audio hardware.
"""
import json
import sys
import tempfile
from pathlib import Path


if len(sys.argv) != 3:
    raise SystemExit(__doc__)
source, dtb = map(Path, sys.argv[1:])
sys.path.insert(0, str(source / "packaging/session"))
import wiring  # from pinned speakerguardd source

fixture = json.loads((source / "packaging/session/fixtures/j616.json").read_text())
with tempfile.TemporaryDirectory() as d:
    root = Path(d)
    wiring._fdt_to_dir(dtb.read_bytes(), str(root))
    phandles = wiring._phandles(str(root))
    cards = [p for p in root.iterdir() if (p / "compatible").is_file()
             and b"apple,j614-macaudio\0" in (p / "compatible").read_bytes()]
    assert len(cards) == 1
    card = cards[0]
    assert wiring._str((card / "status").read_bytes()) == "disabled"
    hw = {"board": "j614s", "compatible": ["apple,j614s"], "sound": card.name,
          "sound_compatible": wiring._strs((card / "compatible").read_bytes()),
          "model": wiring._str((card / "model").read_bytes()),
          "links": wiring._links(str(card), str(root), phandles, str(root / "no-sysfs"))}
    amps = wiring.hardware(hw)
    assert amps == wiring.hardware(fixture["hw"])
    assert [a["prefix"] for a in amps] == ["Left Woofer 1", "Right Woofer 1", "Left Woofer 2",
                                              "Right Woofer 2", "Left Tweeter", "Right Tweeter"]
    assert [(a["i_ch"], a["v_ch"]) for a in amps] == [(0, 1), (2, 3), (4, 5), (6, 7), (8, 9), (10, 11)]
    result = wiring.derive(hw, fixture["tuning"])
    assert result["unit_channels"] == [0, 1, 2, 3, 4, 5]
    assert result["sense_ports"] == [1, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10]
print("PASS: disabled J614 DT wiring and synthetic tuning map; no hardware")
