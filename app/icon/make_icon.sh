#!/bin/zsh
# Render lectern.svg into Lectern.icns (the app icon) and lectern-1024.png.
# Needs rsvg-convert (brew install librsvg). The .icns is committed, so
# app/build.sh does not need this; rerun it only after editing the SVG.
set -euo pipefail
HERE="${0:A:h}"
SET="$(mktemp -d)/Lectern.iconset"; mkdir -p "$SET"
for s in 16 32 128 256 512; do
  rsvg-convert -w $s -h $s "$HERE/lectern.svg" -o "$SET/icon_${s}x${s}.png"
  rsvg-convert -w $((s*2)) -h $((s*2)) "$HERE/lectern.svg" -o "$SET/icon_${s}x${s}@2x.png"
done
iconutil -c icns "$SET" -o "$HERE/Lectern.icns"
rsvg-convert -w 1024 -h 1024 "$HERE/lectern.svg" -o "$HERE/lectern-1024.png"
echo "Wrote $HERE/Lectern.icns"
