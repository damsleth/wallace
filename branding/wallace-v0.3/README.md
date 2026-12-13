# Project Wallace · Standardwing identity assets v0.3

This is a **concept-stage, repo-ready raster export** of the currently preferred Wallace's standardwing identity, designed for the 14-inch M4 Pro MacBook Pro Linux bring-up project (Mac16,8 / J614s / T6040). It includes a friendly perched mascot and a simplified bird logo, with separate light/dark versions intended for transparent GitHub README assets.

## Quick start

1. Copy this folder to `branding/wallace-v0.3/` in the repository.
2. Paste `github/README-snippet.html` into your root `README.md` above the project title, and adjust paths if you chose another location.
3. Use **`lockups/wallace-lockup-light.png`** and **`lockups/wallace-lockup-dark.png`** together through the GitHub `<picture>` element. Both PNGs have transparent backgrounds.
4. For a large README banner, substitute the corresponding `wallace-hero-*` images; for a compact GitHub icon, use `marks/wallace-mark-*.png`.

## Contents

- `source/`: The 2 transparent image-generation originals for the currently approved *perched mascot* and the newly generated standalone bird mark, preserved without edits.
- `mascot/`: Transparent full-size perched mascot and a pale-ivory keylined dark-mode variant.
- `marks/`: Transparent color bird logo, dark-mode keyline, size variants (64–1024px), and **experimental** auto-traced monochrome silhouette SVGs.
- `wordmarks/`: True **vector-path** SVG wordmarks, plus rendered PNG exports. Text reads `Wallace`; the wordmark paths were outlined from Inter Display Bold (font file is not included).
- `lockups/`: Transparent GitHub-ready logotype+bird and longer mascot+logotype banners, each in light/dark versions.
- `icons/`: Bird icons and a tiny-size W tile fallback at 16, 32, 64, 128, 256, 512px.
- `reference/`: Last approved image-generation design boards plus clean-feather reference. These are reference sheets, not production-quality turnaround character models.
- `github/`: Copy/paste HTML snippet for theme detection.
- `preview-light-dark.png`: A side-by-side mock showing approximate GitHub light and dark background appearances.
- `manifest.json`, `palette.json`: Metadata and colors.

## Art direction preserved

- Friendly late-1990s/early-2000s open-source mascot personality, informed by classic Hexley-era cartoon linework.
- Brown head, oversized but approachable eyes, narrow pointed/downturned beak, dark throat, emerald/teal body, orange feet.
- **Simplified feathers**: broad teal wing with 2–3 clean marks; flowing ivory ornamental plumes. Avoid intricate feather textures.
- Keep the mascot **without** the previously explored frog, impossible trident, or stylized W-plume lettering.
- Future refinement: decrease head by roughly 10%; visually connect the long ivory display plumes to the wings; further reduce small feather lines.
- Avoid treating a generated wink as final. Previous expression sheets contain inconsistent winks.

## Light/dark strategy

All deployable lockups have transparent backgrounds. `*-light` uses dark text and native dark outlines. `*-dark` uses ivory text and a narrow **ivory keyline** around the mascot/mark so the charcoal throat and beak don't disappear against GitHub's dark theme. The bird colors otherwise stay the same. Do **not** place the light header unchanged on a dark README.

For icons smaller than 32px, the detail-heavy bird is inherently difficult to read; `icons/wallace-favicon-w-16.png` is provided as a pragmatic tiny-size placeholder. It is a utility fallback, not a selected replacement for the bird mark.

## Production readiness and provenance

- The bird art is **raster image-generation output**. Its exported PNGs contain real alpha transparency. There are **no native editable vector sources** for the colored mascot or bird.
- The `marks/*silhouette*svg` files are single-color **automatic contour traces** of the raster mark. They are true SVG paths, but the paths and aesthetics haven't been manually redrawn or validated for production.
- The `wordmarks/*.svg` files are **real SVG vector paths**, not raster images disguised as SVGs. The letters are based on Inter Display Bold outlines.
- The original full-size mascot and separate mark are related but were generated independently, so exact character construction details may differ. The icon should be treated as a concept-stage companion to the mascot until a final unified vector master exists.
- Current reference turnarounds are concept drawings and are not mechanically consistent model sheets. The bright-white shape on the beak and eye may need manual retouching.
- The Hexley references and third-party wildlife photographs used to discuss visual directions are not included in the pack.
- **Licensing:** This pack does not assign a new redistribution license to the artwork. Review licensing and provenance as part of the project's public asset policy before wider reuse; do not assume the repository's MIT license automatically covers each asset.

### Palette

| Name | Value |
| --- | --- |
| Teal | `#00A88F` |
| Deep teal | `#006B5F` |
| Charcoal | `#1F1A17` |
| Warm brown | `#B56A40` |
| Plume ivory | `#F7E8D1` |
| Coral accent | `#FF7A7A` |

Design checkpoint: **v0.3, 2026-12-07**. Earlier v0.1 remains a separate archive.
