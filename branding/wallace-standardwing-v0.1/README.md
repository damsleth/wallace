# Project Wallace — Standardwing identity pack (v0.1)

Current **concept iteration**, based on the latest A1.1-style identity sheet. This is a checkpoint for integration and future refinement, **not a finalized brand release**.

## Contents

- `source/`: complete original design board, untouched. This is the visual source of truth.
- `artwork/`: separate crops for the perched mascot, simplified bird and frontal display pose.
- `reference/`: 360° turnaround, expression strip, and the previously preferred clean-feather reference.
- `icons/`: concept icon crops from the current board. Text captions or cream backgrounds may still be present in these raster crops; check before shipping.
- `artwork/*-transparent-provisional.png`: automatically isolated transparency versions. These are rough production aids: inspect feather edges, cream plumes, and the branch before use.
- `docs/palette.json`: approximate art-direction palette, **not** sampled brand specifications.

## Creative direction

Wallace is a friendly, curious cartoon male Wallace's standardwing (*Semioptera wallacii*). The style evokes late-1990s/early-2000s open-source mascots, with dark clean outlines, a warm brown head, emerald/teal body, slim slightly downcurved beak, dark throat, and **simplified ivory ornamental plumes emerging from the wings**. The clean broad-feather version is preferred over over-detailed layered feathers.

We intentionally abandoned the W-shaped feathers, the flying-frog identity, and the impossible trident for now.

## Known limitations and to-dos

1. The image generation is raster-only. **There are no authentic editable SVG/vector sources in this pack.** Vectorization needs deliberate manual reconstruction.
2. Some auto-isolated transparency may retain background halos or miss fine white plumes. Use original source board to correct by hand.
3. The 360° turnaround is an exploratory reference. Anatomy/plume placement is not fully consistent between views.
4. The 'Wink' expression is **incorrect** in the current artwork: both eyes appear closed. Do not treat it as an approved wink reference.
5. Icon suitability at 16–32 px still needs actual visual testing and possible redraw.
6. Individual image crops may retain panel backgrounds or captions; use the provisional alpha extracts for design mockups or manually clean them before release.

## Suggested integration

Keep these assets under an experimental directory (e.g. `branding/concepts/wallace-standardwing-v0.1/`). Reference the original design board in design discussions, and only promote individual assets to production paths after a manual image-quality pass. Preserve this version as a checkpoint so later mascot revisions can be compared cleanly.

## Rights and provenance

These are AI-generated concept graphics developed in a user-directed design conversation, using supplied Hexley artwork and bird reference images for visual inspiration. This pack **does not include** Hexley artwork, supplied wildlife photographs, or other third-party reference materials. Verify applicable rights and branding clearance before public release.
