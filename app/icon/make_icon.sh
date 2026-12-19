#!/bin/zsh
# Render the icon drawings into everything the app and the docs use:
#   Lectern.icns                the app icon (Amber on a light tile), and lectern-1024.png
#   ../../docs/images/icon-256.png   the README and the landing page
#   tiles/11, tiles/26          the other colours, for the picker in Settings: every colour in
#                               palettes.tsv, light and dark, on the tile of macOS 11 to 15 and on
#                               the rounder tile of macOS 26 and later
# lectern.svg is the mark. lectern-32.svg is the same mark without rims and shadows,
# drawn on the 32 px grid, for the one size where they would blur.
# Needs rsvg-convert (brew install librsvg). The outputs are committed, so
# app/build.sh does not need this; rerun it only after editing an SVG or palettes.tsv.
set -euo pipefail
HERE="${0:A:h}"
SET="$(mktemp -d)/Lectern.iconset"; mkdir -p "$SET"
render() {  # render <pixels> <out.png>
  local svg="$HERE/lectern.svg"
  [[ $1 -le 32 ]] && svg="$HERE/lectern-32.svg"
  rsvg-convert -w $1 -h $1 "$svg" -o "$2"
}
# No icon_16x16.png or icon_32x32.png on purpose. With them in the file, macOS 27 (measured
# on 27.2) shows the icon shrunk on a grey plate at 16 and 32 pt on a standard-resolution
# display. Without them it scales the 2x drawings down, on older macOS too.
render 32 "$SET/icon_16x16@2x.png"
render 64 "$SET/icon_32x32@2x.png"
for s in 128 256 512; do
  render $s "$SET/icon_${s}x${s}.png"
  render $((s*2)) "$SET/icon_${s}x${s}@2x.png"
done
iconutil -c icns "$SET" -o "$HERE/Lectern.icns"
render 1024 "$HERE/lectern-1024.png"
render 256 "$HERE/../../docs/images/icon-256.png"

# The picker's colours. palettes.py writes one drawing per colour, look and tile shape; 512 px is
# enough for the largest Dock on a Retina display.
VARIANTS="$(mktemp -d)"
/usr/bin/python3 "$HERE/palettes.py" "$HERE/lectern.svg" "$HERE/palettes.tsv" "$VARIANTS"
rm -rf "$HERE/tiles"
for shape in 11 26; do
  mkdir -p "$HERE/tiles/$shape"
  for svg in "$VARIANTS/$shape"/*.svg; do
    rsvg-convert -w 512 -h 512 "$svg" -o "$HERE/tiles/$shape/${svg:t:r}.png"
  done
done
echo "Wrote $HERE/Lectern.icns and $(ls "$HERE"/tiles/*/*.png | wc -l | tr -d ' ') tiles in $HERE/tiles"
