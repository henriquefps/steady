#!/bin/bash
# Passes grey bars with known levels through Gyroflow's exports and prints the levels before and after.
# A correct export keeps a limited-range source's values and converts nothing else. See docs/adr/0001-engine.md.
# Usage: scripts/levels-check.sh [path to the gyroflow binary]
set -u
G="${1:-/Applications/Gyroflow.app/Contents/MacOS/gyroflow}"
[ -x "$G" ] || { echo "gyroflow not found at $G" >&2; exit 2; }
L="$(mktemp -d)"; trap 'rm -rf "$L"' EXIT; cd "$L" || exit 2
bars() { ffmpeg -y -v error -f lavfi -i "smptebars=s=1920x1080:r=30000/1001:d=2" -vf "$1" -c:v libx264 -crf 8 -color_range "$2" -colorspace bt709 "$3" </dev/null; }
bars "hue=s=0,format=yuv420p" tv g_tv.mp4
bars "hue=s=0,scale=out_range=pc,format=yuvj420p" pc g_pc.mp4
# mean luma of the seven bars, as 8-bit values; $2 divides (4 for a 10-bit file)
levels() { for x in 60 340 620 900 1180 1460 1740; do ffmpeg -v error -ss 1 -i "$1" -frames:v 1 -vf "crop=100:100:$x:200,signalstats,metadata=print:file=-" -f null - 2>/dev/null </dev/null | grep -m1 YAVG | sed 's/.*=//' | awk -v d="$2" '{printf "%.0f ", $1/d}'; done; }
range() { ffprobe -v error -select_streams v:0 -show_entries stream=color_range -of csv=p=0 "$1" | head -1; }
run() { perl -e 'alarm 300; exec @ARGV' "$G" "$1" -f -p "$2" >/dev/null 2>&1; }
"$G" --version 2>&1 | grep -m1 -o -E 'Gyroflow v?[0-9][0-9.]*'
fail=0
for k in tv pc; do
  src=$(levels "g_$k.mp4" 1); echo "source ($k range)      : $src"
  run "$L/g_$k.mp4" "{ 'codec': 'H.265/HEVC', 'bitrate': 80, 'use_gpu': true, 'audio': false, 'output_path': '$L/${k}_hevc.mp4' }"
  out=$(levels "${k}_hevc.mp4" 1); echo "  HEVC export          : $out($(range "${k}_hevc.mp4"))"
  # the HEVC export is the one Steady uses: every bar within 2 of the source
  paste <(tr ' ' '\n' <<<"$src") <(tr ' ' '\n' <<<"$out") | awk 'NF==2 && ($1-$2>2 || $2-$1>2){bad=1} END{exit bad}' || { echo "  HEVC export changed the levels"; fail=1; }
  run "$L/g_$k.mp4" "{ 'codec': 'ProRes', 'use_gpu': true, 'audio': false, 'output_path': '$L/${k}_prores.mov' }"
  echo "  ProRes, hardware     : $(levels "${k}_prores.mov" 4)($(range "${k}_prores.mov"))"
done
exit $fail
