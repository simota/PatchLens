#!/bin/sh
# Usage: ./check.sh out/vN.mp4 vN  -> ../previews/vN/{contact.png, f_XXXX.png, probe.txt, blackdetect.txt, loudness.txt}
set -e
V=$1; TAG=$2; D=../previews/$TAG; mkdir -p $D
ffprobe -v error -show_entries stream=codec_name,width,height,r_frame_rate,pix_fmt,sample_rate,channels:format=duration,bit_rate -of default=nw=1 $V > $D/probe.txt
ffmpeg -v error -y -i $V -vf "fps=1,scale=480:-1,tile=5x8:padding=4" -frames:v 1 $D/contact.png
for f in ${FRAMES:-0 15 45 90 120 165 200 240 300 360 470 580 630 690 750 800 900 960 1030 1080 1150 1199}; do
  ffmpeg -v error -y -i $V -vf "select=eq(n\,$f)" -frames:v 1 $D/f_$(printf %04d $f).png
done
ffmpeg -v info -i $V -vf "blackdetect=d=0.1:pix_th=0.06" -an -f null - 2>&1 | grep blackdetect > $D/blackdetect.txt || true
ffmpeg -v info -i $V -af "ebur128=peak=true" -vn -f null - 2>&1 | grep -A12 "Summary" > $D/loudness.txt || true
ffmpeg -v info -i $V -af "astats=metadata=0" -vn -f null - 2>&1 | grep -E "Peak level dB|Number of samples clipped|Flat factor" | head -6 >> $D/loudness.txt || true
echo "== $TAG"; cat $D/probe.txt; cat $D/blackdetect.txt; cat $D/loudness.txt
