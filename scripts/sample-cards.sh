#!/bin/bash
# Makes pretend cards with generated clips, for tests and screenshots: sample-cards.sh <folder> [clips per card]
#   <folder>/sony      as a ZV-E10 leaves it, with thumbnails
#   <folder>/pocket3   as a Pocket 3 leaves it, half of it with an external microphone, some of it vertical, without thumbnails
#   <folder>/other     a folder with a clip already small, one already compressed by Steady's marker, and a broken one
set -euo pipefail
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
out="$1"; count="${2:-12}"
ff() { ffmpeg -y -nostdin -v error "$@"; }
sony="$out/sony/PRIVATE/M4ROOT"; dji="$out/pocket3/DCIM/DJI_001"; other="$out/other"
mkdir -p "$sony/CLIP" "$sony/THMBNL" "$dji" "$other"
# Pictures that differ and move, with a camera's grain so that their sizes are like a camera's.
colours=(0x0b3954:0xbfd7ea:0xff6663 0x2d6a4f:0xd8f3dc:0x95d5b2 0xf4a261:0xe76f51:0x264653 0x5a189a:0xff9e00:0x10002b
  0x003049:0xfcbf49:0xd62828 0x8ecae6:0x219ebc:0xfb8500 0x606c38:0xfefae0:0xbc6c25 0x355070:0xb56576:0xeaac8b
  0x001219:0x94d2bd:0xee9b00 0x3a0ca3:0x4cc9f0:0xf72585 0x582f0e:0xc2c5aa:0x414833)
types=(linear radial circular spiral)
picture() { # number, size, seconds
  local c; IFS=: read -ra c <<< "${colours[$(($1 % 11))]}"
  # Drawn small and enlarged, which is many times faster.
  echo "gradients=s=$((${2%x*} / 4))x$((${2#*x} / 4)):r=30:d=$3:c0=${c[0]}:c1=${c[1]}:c2=${c[2]}:n=3:seed=$(($1 * 7)):speed=0.02:type=${types[$(($1 % 4))]},scale=${2/x/:},noise=alls=6:allf=t"
}
# The motion data track of a ZV-E10, in name only: Steady offers to stabilize the clip, and Gyroflow finds nothing in it.
motion() { perl -0777 -pi -e 's/(stsd.{12})tmcd/$1rtmd/s; s/(hdlr.{8})tmcd/$1meta/s' "$1"; }
lengths=(6 3 8 5 2 7 4 5)
make() { # one clip of each card
  local i=$1 s name minute sound own size
  s=${lengths[$((i % 8))]}; name=$(printf 'C%04d' "$i"); minute=$(printf '%02d:%02d' $((9 + i / 60)) $((i % 60)))
  ff -f lavfi -i "$(picture "$i" 1920x1080 "$s")" -f lavfi -i "sine=f=$((200 + i * 20)):d=$s" -c:v libx264 -preset ultrafast -crf 27 \
    -pix_fmt yuv420p -c:a aac -colorspace bt709 -color_trc bt709 -color_primaries bt709 -color_range tv \
    -timecode 00:00:00:00 -write_tmcd 1 -shortest "$sony/CLIP/$name.MP4"
  motion "$sony/CLIP/$name.MP4"
  cat > "$sony/CLIP/${name}M01.XML" <<XML
<NonRealTimeMeta><Duration value="$((s * 30))"/><CreationDate value="2026-05-04T$minute:00-03:00"/>
<VideoFrame captureFps="30p" formatFps="30p"/><VideoLayout pixel="1920" numOfVerticalLine="1080"/>
<Device manufacturer="Sony" modelName="ZV-E10" serialNo="0"/><AcquisitionRecord><ChangeTable name="Gyroscope"/></AcquisitionRecord></NonRealTimeMeta>
XML
  ff -ss 1 -i "$sony/CLIP/$name.MP4" -frames:v 1 -vf scale=1280:-2 "$sony/THMBNL/${name}T01.JPG"

  name=$(printf 'DJI_20260504%02d%02d00_%04d_D' $((9 + i / 60)) $((i % 60)) "$i")
  sound="sine=f=$((200 + i * 20)):d=$s"; [ $((i % 2)) = 0 ] || sound="$sound,aformat=channel_layouts=stereo"
  own="anoisesrc=d=$s:a=0.1:seed=$i,aformat=channel_layouts=stereo"; [ $((i % 2)) = 0 ] || own="$sound"
  size=2688x1512; [ $((i % 6)) != 4 ] || size=1512x2688
  ff -f lavfi -i "$(picture $((i + 3)) "$size" "$s")" -f lavfi -i "$sound" -c:v libx264 -preset ultrafast -crf 27 \
    -pix_fmt yuv420p -c:a aac -metadata comment="DJI OsmoPocket3" -shortest -movflags +faststart "$dji/$name.MP4"
  ff -f lavfi -i "$own" -ar 48000 "$dji/$name.WAV"
  # Turned by a mark instead of stored upright.
  if [ $((i % 9)) = 8 ]; then
    ff -display_rotation 90 -i "$dji/$name.MP4" -c copy -metadata comment="DJI OsmoPocket3" -movflags +faststart "$dji/turned$i.tmp.mp4"
    mv "$dji/turned$i.tmp.mp4" "$dji/$name.MP4"
  fi
}
# Four at a time.
for ((i = 1; i <= count; i++)); do
  make "$i" &
  if [ $((i % 4)) = 0 ]; then wait; fi
done
wait
ff -f lavfi -i "$(picture 5 1920x1080 6)" -c:v hevc_videotoolbox -q:v 30 -tag:v hvc1 "$other/small.mp4"
ff -f lavfi -i "$(picture 8 1920x1080 5)" -c:v libx264 -preset ultrafast -crf 27 -pix_fmt yuv420p \
  -movflags use_metadata_tags -metadata dev.hfps.hoard.compressed=v1 "$other/compressed.mp4"
ff -f lavfi -i "$(picture 9 1080x1920 5)" -c:v libx264 -preset ultrafast -crf 27 -pix_fmt yuv420p "$other/portrait.mp4"
echo 'not a video' > "$other/broken.mp4"
