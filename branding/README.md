# Wallace branding, as the distro uses it

Five files from `branding/wallace-v0.4` in the public repository (MIT, see `LICENSE`). Only what the system needs is here;
the full set is there.

| File | From | Used for |
|---|---|---|
| `wallace-mark-dark-keyline.png` | `marks/` | the bird, with the ivory outline that keeps it visible on dark |
| `wallace-mark-light-1024.png` | `marks/` | the bird without the outline, for the light wallpaper |
| `wallace-wordmark-dark.svg` | `wordmarks/` | the word "Wallace" for dark backgrounds (outlines, no font needed) |
| `wallace-favicon-w-512.png` | `icons/` | icons below 32 px, where the bird is unreadable |
| `palette.json` | | the brand's colours, for the images |

**Themes:** `themes/dark.sh` and `themes/light.sh` hold every colour of the desktop, one `name=#rrggbb` per line. The package
`wallace-desktop` renders its templates with them; `scripts/test-wallace-themes.py` checks the contrast.

**Light and dark:** only the wallpaper has a light version. The login screen, the lock screen and the boot logo are dark in
both themes. Do not put the `*-dark` files on a light background: the ivory text disappears. For a light surface take the
`*-light` files from the full set.

**Regenerate:** `branding/derive.sh <empty dir>` makes the wallpapers, dark and light (3024x1890 for the panel, 3440x1440 for a
wide monitor), the login and lock background, the icons, the terminal logo, a kernel boot logo and the boot loader's logo (`boot.logo`). Nothing derived is in git:
the package `wallace-branding` runs the script when it is built. The same tool versions give the same bytes.

**Kernel boot logo:** `logo_wallace_clut224.ppm` (200x260, 223 colours) from the script goes to `drivers/video/logo/`, with
`CONFIG_LOGO_LINUX_CLUT224_FILE="drivers/video/logo/logo_wallace_clut224.ppm"`.
