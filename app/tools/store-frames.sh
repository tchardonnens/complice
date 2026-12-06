#!/bin/sh
# Frames tools/store-shots.sh's screenshots for the App Store: a caption over the real screen, at
# 1320x2868 (6.9" iPhone), rendered by Chrome. Usage: tools/store-frames.sh [dir]  (default: build/store)
set -e
cd "$(dirname "$0")/.."
DIR="$(cd "${1:-build/store}" && pwd)"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
mkdir -p "$DIR/framed"
frame() { # shot, title, subtitle, background
  cat > "$DIR/framed/$1.html" <<HTML
<!DOCTYPE html><html><head><meta charset="utf-8"><style>
html,body{margin:0;width:1320px;height:2868px;overflow:hidden}
body{background:$4;font-family:-apple-system,"SF Pro Rounded",sans-serif;color:#fff;display:flex;flex-direction:column;align-items:center}
h1{font-size:112px;line-height:1.05;margin:190px 90px 0;text-align:center;letter-spacing:-2px;font-weight:800}
p{font-size:54px;margin:36px 110px 0;text-align:center;opacity:.85;font-weight:500}
img{position:absolute;top:540px;width:1040px;border-radius:84px;box-shadow:0 40px 120px rgba(0,0,0,.45);border:14px solid #111}
</style></head><body><h1>$2</h1><p>$3</p><img src="../$1.png"></body></html>
HTML
  "$CHROME" --headless --disable-gpu --hide-scrollbars --force-device-scale-factor=1 --window-size=1320,2868 \
    --screenshot="$DIR/framed/$1.png" "file://$DIR/framed/$1.html" 2>/dev/null
  rm "$DIR/framed/$1.html"
}
# The first three show in search results: who it's for, then the two things only Complice does.
frame 1-chat "Just the two of you" "A private messenger for couples." "linear-gradient(160deg,#ff6a88,#ff99ac 55%,#fcb69f)"
frame 2-play "Play Mood" "Agree together. Nothing vanishes until it ends." "linear-gradient(160deg,#c2185b,#e8457c 55%,#ff8fab)"
frame 3-nearby "No signal? Still talking" "Messages go phone to phone by Bluetooth." "linear-gradient(160deg,#0a5bd3,#3d8bfd 55%,#8fc1ff)"
frame 4-photo "View-once photos" "Gone once seen. Screenshots stay blank." "linear-gradient(160deg,#7f5af0,#a98bfa 55%,#f6a6c1)"
frame 5-mood "Share how you feel" "Your mood shows up on their home screen." "linear-gradient(160deg,#f7971e,#ffb347 55%,#ffd86f)"
frame 6-safety "Encrypted end to end" "Signal Protocol. Not even our server can read it." "linear-gradient(160deg,#1f1c2c,#3a3a5c 55%,#928dab)"
sips -g pixelWidth -g pixelHeight "$DIR"/framed/*.png | grep pixel | sort | uniq -c
