#!/bin/sh
set -eu
cd "$(dirname "$0")"
export LC_ALL=C
for theme in light dark; do
    mark=transparent
    [ "$theme" = light ] || mark=dark-keyline
    # Both marks share a canvas. Preserve their registration and the dark outline.
    # The outlined SVG contains Wallace only. Recover the original PROJECT above it.
    # 3x export for a 416px README width (the bird retains its display size).
    # Move Wallace 96 export pixels left: the beak can sit above the W.
    # PROJECT aligns with the first a's left ink edge, derived from its SVG:
    # 314 + (189.406 + 64 * 0.0854492) * 942 / 673 = 586.76, rounded to 587.
    rsvg-convert -w 942 "wordmarks/wallace-wordmark-$theme.svg" |
        magick -size 1248x468 xc:none \
        \( "marks/wallace-mark-$mark.png" -resize 374x \) -geometry +9+9 -composite \
        \( png:- \) -geometry +314+88 -composite \
        \( "../wallace-v0.3/lockups/wallace-lockup-$theme.png" \
            -crop 190x40+360+43 +repage -trim +repage -resize 273x \) \
        -geometry +587+90 -composite -strip "PNG32:lockups/wallace-lockup-$theme.png"
done

magick \( lockups/wallace-lockup-light.png -background white -alpha remove \) \
       \( lockups/wallace-lockup-dark.png -background '#0d1117' -alpha remove \) \
       +append -resize 50% -strip preview-light-dark.png

python3 - <<'PY'
import hashlib
import json
from pathlib import Path

manifest = json.loads(Path('../wallace-v0.3/manifest.json').read_text())
manifest.update(package='wallace-v0.4', version='0.4.0', created='2026-12-17')
files = manifest['files']
files.append({'path': 'regenerate.sh', 'kind': 'script'})
for entry in files:
    data = Path(entry['path']).read_bytes()
    entry.update(bytes=len(data), sha256=hashlib.sha256(data).hexdigest())
manifest['counts']['total_files_in_manifest'] = len(files)
Path('manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
PY
