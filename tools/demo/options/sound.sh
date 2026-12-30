#!/bin/zsh -f
# sound.sh <sound.mp4> <a.wav> <b.wav> <out.mp4>: puts the professor's sentence under the film. Plays nothing.
# The voice is Kokoro-82M (Apache 2.0), "bm_george" at speed 0.9: a says "That is the most common mistake on the midterm.",
# b the same with ", so write it down." at the end. The times below fit those two recordings.
set -euo pipefail
room="highpass=f=110,lowpass=f=8000,aecho=0.85:0.5:26|43:0.14|0.08,aresample=48000"
# b starts when the word is clicked, and is slowed down to the pace at which the app marks the words.
ffmpeg -nostdin -v error -y -i "$1" -i "$2" -i "$3" -filter_complex \
 "[1]atrim=start=0.26,asetpts=PTS-STARTPTS,$room,adelay=250:all=1[a];[2]atrim=start=0.26,asetpts=PTS-STARTPTS,atempo=0.86,$room,adelay=11000:all=1[b];[a][b]amix=2:normalize=0,loudnorm=I=-18:TP=-2,aresample=48000,apad[s]" \
 -map 0:v -map "[s]" -c:v copy -c:a aac -b:a 128k -shortest -movflags +faststart "$4"
