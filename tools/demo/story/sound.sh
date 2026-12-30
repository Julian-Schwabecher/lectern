#!/bin/zsh -f
# sound.sh <hear.mp4> <b.wav> <out.mp4>: puts the sentence under the website's last clip. ../options/sound.sh says how b.wav is made.
set -euo pipefail
ffmpeg -nostdin -v error -y -i "$1" -i "$2" -filter_complex "[1]atrim=start=0.26,asetpts=PTS-STARTPTS,atempo=0.86,highpass=f=110,lowpass=f=8000,aecho=0.85:0.5:26|43:0.14|0.08,aresample=48000,adelay=3050:all=1,loudnorm=I=-18:TP=-2,aresample=48000,apad[s]" \
  -map 0:v -map "[s]" -c:v copy -c:a aac -b:a 96k -shortest -movflags +faststart "$3"
