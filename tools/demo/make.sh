#!/bin/zsh -f
# make.sh [folder]: films every take and cuts the videos. Put what you like into docs/images by hand.
#   APP=…/Lectern.app   another build than app/build/Lectern.app
set -euo pipefail
HERE="${0:A:h}"; mkdir -p "${1:-$HERE/../../app/build/demo}"; OUT="$(cd "${1:-$HERE/../../app/build/demo}" && pwd)"
swiftc -O "$HERE/compose.swift" -o "$OUT/compose"
"$HERE/film.sh" "$OUT/takes" record study
CUTS=()
for edit in tour short-record short-search readme; do "$OUT/compose" "$HERE/$edit.json" "$OUT/takes" "$OUT/$edit.mp4" & CUTS+=($!); done
for cut in $CUTS; do wait $cut; done
# The README's picture has to move without a player.
ffmpeg -nostdin -v error -y -i "$OUT/readme.mp4" -filter_complex \
  "split[a][b];[a]palettegen=max_colors=200:stats_mode=diff[p];[b][p]paletteuse=dither=none:diff_mode=rectangle" "$OUT/readme.gif"
ffmpeg -nostdin -v error -y -ss 7.6 -i "$OUT/tour.mp4" -frames:v 1 -q:v 3 "$OUT/tour-poster.jpg"
ls -la "$OUT"
