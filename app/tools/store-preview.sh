#!/bin/sh
# Cuts the App Store preview (886x1920, 6.9" iPhone) from tools/store-shots.sh's recording, with
# captions. SEGMENTS are start-end seconds in that recording: check them against a new one (one
# frame a second: ffmpeg -i preview-raw.mp4 -vf "fps=1,scale=120:-1,tile=12x4" t.png).
# Usage: tools/store-preview.sh [dir]   (default: build/store)
set -e
cd "$(dirname "$0")/.."
DIR="${1:-build/store}"
SEGMENTS="${SEGMENTS:-8.0-10.0 14.0-30.8 31.0-33.5 36.0-38.0 41.0-43.3}"
# One caption per segment, the second split in two; | ends a line.
FONT=/System/Library/Fonts/SFNSRounded.ttf

filter="" ; i=0 ; concat="" ; starts="" ; t=0
for seg in $SEGMENTS; do
  a=${seg%-*}; b=${seg#*-}
  filter="$filter[0:v]trim=$a:$b,setpts=PTS-STARTPTS,scale=886:1925,crop=886:1920:0:2,fps=30[v$i];"
  concat="$concat[v$i]"
  starts="$starts $t"
  t=$(echo "$t + $b - $a" | bc)
  i=$((i+1))
done
total=$t
set -- $starts
s0=$1 s1=$2 s2=$3 s3=$4 s4=$5
mid=$(echo "$s1 + ($s2 - $s1) / 2" | bc -l)

fade() { echo "if(lt(t,$1),0,if(lt(t,$1+0.35),(t-$1)/0.35,if(lt(t,$2-0.35),1,if(lt(t,$2),($2-t)/0.35,0))))"; }
cap() { # text, from, to, y
  echo "drawtext=fontfile=$FONT:text='$1':fontsize=58:fontcolor=white:box=1:boxcolor=black@0.82:boxborderw=34:x=(w-text_w)/2:y=$4-14*(1-min(1\,max(0\,(t-$2)/0.35))):alpha='$(fade $2 $3)'"
}
captions="$(cap 'Just the two of you' 0.2 $s1 1180),drawtext=fontfile=$FONT:text='Complice':fontsize=120:fontcolor=white:x=(w-text_w)/2:y=600:alpha='$(fade 0.1 $s1)'"
captions="$captions,$(cap 'Messages only you two can read' $s1 $mid 360)"
captions="$captions,$(cap 'Encrypted end to end' $mid $s2 360)"
captions="$captions,$(cap 'Ask for a photo. View it once.' $s2 $s3 360)"
captions="$captions,$(cap 'Share how you feel' $s3 $s4 1450)"
captions="$captions,$(cap 'Check it is really them' $s4 $total 1450)"

ffmpeg -loglevel error -y -i "$DIR/preview-raw.mp4" -f lavfi -i anullsrc=channel_layout=stereo:sample_rate=44100 \
  -filter_complex "${filter}${concat}concat=n=$i:v=1:a=0,$captions[out]" \
  -map "[out]" -map 1:a -shortest -c:v libx264 -profile:v high -level 4.0 -pix_fmt yuv420p -b:v 10M -r 30 \
  -c:a aac -b:a 256k -movflags +faststart "$DIR/preview.mp4"
ffprobe -v error -show_entries stream=codec_name,width,height,r_frame_rate:format=duration -of compact "$DIR/preview.mp4"
