#!/usr/bin/env python3
"""The Wallace themes (branding/themes/*.sh): same names in each, enough contrast, and no colour written anywhere else.

  python3 scripts/test-wallace-themes.py      (any host; reads only)
"""
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parent.parent
THEMES = {p.stem: dict(re.findall(r"^(\w+)=(#[0-9a-f]{6})$", p.read_text(), re.M))
          for p in sorted((ROOT / "branding/themes").glob("*.sh"))}
TEXT, RING = 4.5, 3.0   # WCAG 2: text, and a mark that is not text
PAIRS = [(fg, bg, TEXT) for fg, bgs in {
    "fg": "bg surface raised", "fg_soft": "surface", "muted": "bg surface", "accent": "bg surface",
    "warn": "bg surface", "urgent": "bg surface", "sel_fg": "sel_bg", "sel_match": "sel_bg",
    "on_accent": "accent_fill accent_hover danger_hover", **{f"color{i}": "bg" for i in range(1, 16)},
}.items() for bg in bgs.split()] + [("ring", "bg", RING), ("ring", "ring_off", RING)]
# A colour in a file of a package: #rrggbb, 38;2;r;g;b, rgb(r, and "=rrggbb" or "=rrggbbaa" as fuzzel and swaylock write it.
LITERAL = re.compile(r"#[0-9a-fA-F]{6}|[34]8;2;|rgba?\(\s*\d|\w=[0-9a-fA-F]{6}(?:[0-9a-fA-F]{2})?\s*$")
TOKEN = re.compile(r"@([a-z0-9_]+)(?::hex)?@")


def luminance(colour):
    c = [int(colour[i:i + 2], 16) / 255 for i in (1, 3, 5)]
    c = [x / 12.92 if x <= 0.04045 else ((x + 0.055) / 1.055) ** 2.4 for x in c]
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]


def ratio(a, b):
    hi, lo = sorted((luminance(a), luminance(b)), reverse=True)
    return (hi + 0.05) / (lo + 0.05)


bad = []
assert set(THEMES) == {"dark", "light"}, THEMES.keys()
for name in set(THEMES["dark"]) ^ set(THEMES["light"]):
    bad.append(f"{name} is in one theme only")
for theme, c in THEMES.items():
    lines = [l for l in (ROOT / f"branding/themes/{theme}.sh").read_text().splitlines() if l and l[0] != "#"]
    if len(lines) != len(c):
        bad.append(f"{theme}: a line is not name=#rrggbb, or a name is there twice")
    worst = {}
    for fg, bg, least in PAIRS:
        r = ratio(c[fg], c[bg])
        worst[least] = min(worst.get(least, (99,)), (r, f"{fg} on {bg}"))
        if r < least:
            bad.append(f"{theme}: {fg} on {bg} is {r:.2f}, needs {least}")
    print(f"{theme}: {len(c)} colours, {len(PAIRS)} pairs; lowest: " +
          ", ".join(f"{w} {r:.2f} (needs {least})" for least, (r, w) in worst.items()))

pkg = ROOT / "scripts/pkg"
files = [f for d in [*pkg.glob("wallace-*/root"), *pkg.glob("wallace-*/templates")] for f in sorted(d.rglob("*")) if f.is_file()]
for f in files:
    try:
        text = f.read_text()
    except UnicodeDecodeError:
        continue
    for n, line in enumerate(text.splitlines(), 1):
        if LITERAL.search(line):
            bad.append(f"{f.relative_to(ROOT)}:{n}: colour literal: {line.strip()}")
        bad += [f"{f.relative_to(ROOT)}:{n}: no theme has {t}" for t in TOKEN.findall(line) if t not in THEMES["dark"]]
# gum's own colours cannot be read in one theme or the other: each is set, to a terminal colour that PAIRS checks (1-15).
env = (pkg / "wallace-desktop/root/usr/lib/environment.d/50-wallace.conf").read_text()
bad += [f"50-wallace.conf: GUM_{part}_FOREGROUND is not a terminal colour from 1 to 15" for part in (
    "CHOOSE_CURSOR", "CHOOSE_SELECTED", "CHOOSE_HEADER", "INPUT_CURSOR", "INPUT_HEADER", "INPUT_PLACEHOLDER", "CONFIRM_PROMPT")
    if not re.search(rf"^GUM_{part}_FOREGROUND=([1-9]|1[0-5])$", env, re.M)]
if "\nNEWT_MONO=1\n" not in env:
    bad.append("50-wallace.conf: NEWT_MONO=1 is missing; nmtui cannot be read on the light theme")
print(f"{len(files)} package files scanned")
print("\n".join(bad) or "PASS")
raise SystemExit(bool(bad))
