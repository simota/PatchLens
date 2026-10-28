#!/bin/sh
# Full rebuild: score → Remotion render → mastered MP4 (yuv420p/BT.709, AAC, -14 LUFS / -1.5 dBTP),
# encoded for size: x264 veryslow + tune animation, CRF 30 (visually checked against CRF 26), AAC 96k.
# Usage: ./build.sh vN   -> out/vN.mp4 (raw render) and out/vN-master.mp4
set -e
TAG=${1:-final}
python3 audio/make_score.py
npx remotion render src/index.ts PatchLensPromo out/$TAG.mp4 --codec h264 --crf 14 --concurrency 6 --image-format png
# two-pass loudnorm: measure, then apply linear gain to hit -14 LUFS / -1.5 dBTP
M=$(ffmpeg -hide_banner -i out/$TAG.mp4 -af loudnorm=I=-14:TP=-1.5:LRA=11:print_format=json -vn -f null - 2>&1 | sed -n '/^{/,/^}/p')
mi=$(echo "$M" | python3 -c "import json,sys;d=json.load(sys.stdin);print(f\"measured_I={d['input_i']}:measured_TP={d['input_tp']}:measured_LRA={d['input_lra']}:measured_thresh={d['input_thresh']}:offset={d['target_offset']}\")")
ffmpeg -v error -y -i out/$TAG.mp4 \
  -c:v libx264 -preset veryslow -tune animation -crf 30 -pix_fmt yuv420p -colorspace bt709 -color_primaries bt709 -color_trc bt709 -color_range tv \
  -vf "scale=in_range=full:out_range=tv" -movflags +faststart \
  -af "loudnorm=I=-14:TP=-1.5:LRA=11:$mi:linear=true" -ar 48000 -c:a aac -b:a 96k out/$TAG-master.mp4
echo "built out/$TAG-master.mp4"
