#!/usr/bin/env bash
# Every Wallace image the distro ships, from the sources beside this script. Same tool versions, same bytes.
#   branding/derive.sh <empty out-dir>       needs ImageMagick 7, librsvg (rsvg-convert) and chafa
# The wallace-branding package (scripts/pkg/wallace-branding) runs this in its build(); nothing derived is in git.
set -euo pipefail
export LC_ALL=C
D=$(cd "$(dirname "$0")" && pwd)
OUT=${1:?usage: derive.sh <empty out-dir>}
mkdir -p "$OUT/icons"; OUT=$(cd "$OUT" && pwd)
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
col() { sed -n "s/.*\"$1\": \"\(#[0-9A-Fa-f]*\)\".*/\1/p" "$D/palette.json"; }
TEAL=$(col teal); DEEP=$(col deep_teal); CHAR=$(col charcoal); IVORY=$(col ivory); BROWN=$(col brown)
PAPER=$(sed -n 's/^bg=//p' "$D/themes/light.sh")

# --- the dark lockup without PROJECT: bird left, wordmark right (v0.4's proportions, beak above the W) ---
rsvg-convert -w 1884 "$D/wallace-wordmark-dark.svg" -o "$W/word.png"
magick -size 2496x936 xc:none \( "$D/wallace-mark-dark-keyline.png" -resize 748x \) -geometry +18+0 -composite \
    "$W/word.png" -geometry +628+212 -composite -trim +repage -strip "PNG32:$W/lockup.png"

magick "$D/wallace-mark-dark-keyline.png" -trim +repage "$W/mark.png"
magick "$D/wallace-mark-light-1024.png" -trim +repage "$W/mark-light.png"

# --- backgrounds: charcoal, a deep-teal glow low on the right, three long plumes; with a little noise against banding ---
plumes() { # <width> <height> <colour> <opacity> of the two outer ones, <colour> <opacity> of the inner one
    cat <<S
<svg xmlns="http://www.w3.org/2000/svg" width="$1" height="$2" viewBox="0 0 3024 1890" preserveAspectRatio="xMaxYMax slice">
<defs><linearGradient id="t" x1="1" y1="0" x2=".2" y2="1"><stop offset="0" stop-color="$3" stop-opacity="$4"/><stop offset="1" stop-color="$3" stop-opacity="0"/></linearGradient>
<linearGradient id="i" x1="1" y1="0" x2=".2" y2="1"><stop offset="0" stop-color="$5" stop-opacity="$6"/><stop offset="1" stop-color="$5" stop-opacity="0"/></linearGradient></defs>
<path d="M3100 560C2560 760 2160 1180 1900 1990C2230 1330 2620 960 3100 800Z" fill="url(#t)"/>
<path d="M3100 860C2680 1010 2370 1330 2160 1990C2430 1470 2730 1180 3100 1040Z" fill="url(#t)"/>
<path d="M3100 1090C2790 1210 2560 1460 2400 1990C2600 1560 2830 1330 3100 1190Z" fill="url(#i)"/>
</svg>
S
}
background() { # <width> <height> <out.png>
    plumes "$1" "$2" "$TEAL" .30 "$IVORY" .22 | rsvg-convert -o "$W/plumes.png"
    magick -seed 14 -size "$1x$2" -define gradient:center="$(($1 * 86 / 100)),$(($2 * 98 / 100))" \
        -define gradient:radii="$(($1 * 62 / 100)),$(($2 * 88 / 100))" radial-gradient:"$DEEP"-black -evaluate multiply .30 \
        \( -size "$1x$2" "xc:$CHAR" -fill black -colorize 40 \) -compose screen -composite \
        "$W/plumes.png" -compose over -composite \
        -attenuate .035 +noise Gaussian -depth 8 "$3"
}
paper() { # <width> <height> <out.png>: the light theme's ground, the same plumes in teal and brown
    plumes "$1" "$2" "$TEAL" .26 "$BROWN" .24 | rsvg-convert -o "$W/plumes.png"
    magick -seed 14 -size "$1x$2" "xc:$PAPER" "$W/plumes.png" -compose over -composite -attenuate .02 +noise Gaussian -depth 8 "$3"
}
jpg() { magick "$1" -strip -sampling-factor 4:4:4 -quality 93 "$2"; }

for s in 3024x1890 3440x1440; do
    w=${s%x*} h=${s#*x}
    background "$w" "$h" "$W/$s.png"
    # Wallpaper: the bird alone, small and dim, bottom left: brand without getting in the way of windows.
    magick "$W/$s.png" \( "$W/mark.png" -resize x190 -channel A -evaluate multiply .42 +channel \) \
        -gravity southwest -geometry +90+80 -composite "$W/wall.png"
    jpg "$W/wall.png" "$OUT/wallace-$s.jpg"
    paper "$w" "$h" "$W/light.png"
    magick "$W/light.png" \( "$W/mark-light.png" -resize x190 -channel A -evaluate multiply .55 +channel \) \
        -gravity southwest -geometry +90+80 -composite "$W/wall.png"
    jpg "$W/wall.png" "$OUT/wallace-light-$s.jpg"
done
# Login and lock: the full lockup above the form, once per shape (a 21:9 crop of the tall picture cuts the bird).
magick "$W/3024x1890.png" \( "$W/lockup.png" -resize 940x \) -gravity north -geometry +0+215 -composite "$W/login.png"
jpg "$W/login.png" "$OUT/login.jpg"
magick "$W/3440x1440.png" \( "$W/lockup.png" -resize 760x \) -gravity north -geometry +0+130 -composite "$W/login.png"
jpg "$W/login.png" "$OUT/login-wide.jpg"

# --- icons: the bird from 32 px up, the W tile where the bird turns to mush (v0.4 README) ---
for s in 16 24; do magick "$D/wallace-favicon-w-512.png" -resize ${s}x$s -strip "PNG32:$OUT/icons/$s.png"; done
for s in 32 48 64 128 256 512; do
    magick "$D/wallace-mark-dark-keyline.png" -trim +repage -resize "${s}x$s" -background none -gravity center -extent ${s}x$s -strip "PNG32:$OUT/icons/$s.png"
done
magick "$W/lockup.png" -resize 960x -strip "PNG32:$OUT/lockup.png"

# --- boot splash (wallace.plymouth in scripts/pkg/wallace-branding): the lockup, and what Plymouth's two-step draws a password prompt with ---
mkdir "$OUT/splash"
dark() { sed -n "s/^$1=//p" "$D/themes/dark.sh"; }
splash() { # <name> <width> <height> <svg elements>
    echo "<svg xmlns='http://www.w3.org/2000/svg' width='$2' height='$3' fill='none'>$4</svg>" | rsvg-convert -o "$OUT/splash/$1.png"
}
# The border keeps the last letter round when Plymouth enlarges the picture.
magick "$W/lockup.png" -resize 440x -bordercolor none -border 2 -strip "PNG32:$OUT/splash/watermark.png"
splash entry 320 40 "<rect x='1' y='1' width='318' height='38' rx='8' fill='$(dark surface)' stroke='$(dark ring)' stroke-width='2'/>"
splash bullet 12 12 "<circle cx='6' cy='6' r='4' fill='$(dark fg)'/>"
splash lock 34 40 "<path d='M4 18h16v13H4z' fill='$(dark fg_soft)'/><path d='M7 18v-4a5 5 0 0 1 10 0v4' stroke='$(dark fg_soft)' stroke-width='2.5'/>"
splash capslock 24 28 "<path d='M12 3l9 10h-5v6H8v-6H3zM8 22h8v3H8z' fill='$(dark warn)'/>"
for i in $(seq 24); do
    splash "$(printf 'throbber-%04d' "$i")" 32 32 "<circle cx='16' cy='16' r='12' stroke='$(dark raised)' stroke-width='3'/>
        <path d='M16 4a12 12 0 0 1 12 12' stroke='$(dark accent)' stroke-width='3' stroke-linecap='round' transform='rotate($((i * 15)) 16 16)'/>"
done

# --- the logo that aura shows before Linux starts: its record for another picture (aura's src/payload.c), 256 and 128 px RGBA on
# black. 200 colours, so that scripts/image/stage1-logo.py can pack it into the space Aurora's own picture has in Stage 1. ---
{
    printf aura_logo_256128
    for s in 256 128; do
        magick -size "${s}x$s" xc:black \( "$W/mark.png" -resize "$((s * 220 / 256))x$((s * 220 / 256))" \) -gravity center -composite \
            +dither -colors 200 -alpha set -depth 8 rgba:-
    done
} > "$OUT/boot.logo"

# --- terminal logo: half blocks, 24-bit colour, transparent ---
chafa -f symbols --symbols vhalf -c full --color-space din99d --size 30x20 --bg black -t .5 --polite on "$W/mark.png" > "$OUT/logo.ans"

# --- kernel boot logo (CONFIG_LOGO_LINUX_CLUT224_FILE), 223 colours, plain PPM as the kernel's pnmtologo wants ---
magick -size 200x260 xc:black \( "$W/mark.png" -resize 190x250 \) -gravity center -composite +dither -colors 223 -depth 8 -compress none "$OUT/logo_wallace_clut224.ppm"
