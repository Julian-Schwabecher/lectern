#!/bin/zsh
# Render the icon drawings into Lectern.icns (the app icon), lectern-1024.png and
# docs/images/icon-256.png (the README and the landing page).
# lectern.svg is the mark. lectern-32.svg is the same mark without rims and shadows,
# drawn on the 32 px grid, for the one size where they would blur.
# Needs rsvg-convert (brew install librsvg). The outputs are committed, so
# app/build.sh does not need this; rerun it only after editing an SVG.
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
echo "Wrote $HERE/Lectern.icns"
