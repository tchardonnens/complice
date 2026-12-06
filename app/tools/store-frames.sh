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
/* An iPhone 16 Pro Max at 1000 px of screen (2.27 px a point): titanium edge, bezel, Dynamic Island, buttons. */
.phone{position:absolute;top:530px;left:124px;width:1000px;padding:26px;border-radius:150px;background:#000;
  box-shadow:0 0 0 11px #9a9792,0 0 0 13px #6e6b67,0 50px 120px 20px rgba(0,0,0,.45)}
.phone img{display:block;width:1000px;border-radius:124px}
.island{position:absolute;top:51px;left:50%;width:286px;height:84px;margin-left:-143px;border-radius:42px;background:#000}
.btn{position:absolute;width:12px;border-radius:6px;background:linear-gradient(90deg,#6e6b67,#a9a6a1)}
</style></head><body><h1>$2</h1><p>$3</p><div class="phone"><img src="../$1.png"><div class="island"></div>
<div class="btn" style="left:-25px;top:390px;height:80px"></div><div class="btn" style="left:-25px;top:540px;height:150px"></div>
<div class="btn" style="left:-25px;top:720px;height:150px"></div><div class="btn" style="right:-25px;top:560px;height:240px"></div>
<div class="btn" style="right:-25px;top:1150px;height:190px"></div></div></body></html>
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
