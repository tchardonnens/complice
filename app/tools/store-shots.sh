#!/bin/sh
# App Store screenshots and the raw preview recording, from the real app on a 6.9" Simulator: a
# local server, a demo partner playing Emma, and CompliceUITests/StoreShots typing as Tom.
# Usage: tools/store-shots.sh [output dir]   (default: build/store)
set -e
cd "$(dirname "$0")/.."
OUT="$(cd "$(dirname "${1:-build/store}")" && pwd)/$(basename "${1:-build/store}")"
DEVICE="${DEVICE:-iPhone 16 Pro Max}"
WORK=$(mktemp -d)
rm -rf "$OUT" && mkdir -p "$OUT"

(cd ../server && cargo build -q)
# The server is down while $OUT/.offline exists, so StoreShots can go offline and back with the app open.
(
  while :; do
    if [ ! -f "$OUT/.offline" ]; then
      BIND=127.0.0.1:8098 METRICS_BIND=127.0.0.1:9198 DATA="$WORK/store.json" PHOTOS="$WORK/photos" ../server/target/debug/complice-server >>"$WORK/server.log" 2>&1 &
      pid=$!
      while [ ! -f "$OUT/.offline" ]; do sleep 0.3; done
      kill $pid; wait $pid || true
    fi
    sleep 0.3
  done
) &
SERVER=$!
CODE="shots-$(openssl rand -hex 8)"
COMPLICE_DEMO_DIR="$WORK/emma" COMPLICE_DEMO_CODE="$CODE" COMPLICE_SERVER=http://127.0.0.1:8098 \
  COMPLICE_DEMO_NAME=Emma COMPLICE_DEMO_GREETING="Morning ☀️ slept well?" \
  COMPLICE_DEMO_REPLIES="Missed you 🥰|Yes! Let's do our place at 8 🕯️|Only for you 😘|❤️|🥰" \
  tools/demo-partner.sh >"$WORK/emma.log" 2>&1 &
EMMA=$!
trap 'touch "$OUT/.offline"; sleep 1; rm -f "$OUT/.offline"; kill $SERVER $EMMA 2>/dev/null; pkill -f CompliceDemoPartner 2>/dev/null; true' EXIT
until grep -q "demo partner" "$WORK/emma.log" 2>/dev/null; do sleep 1; done

UDID=$(xcrun simctl list devices available | grep "$DEVICE (" | head -1 | grep -oE '[0-9A-F-]{36}')
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl uninstall "$UDID" com.tchardonnens.complice 2>/dev/null || true
xcrun simctl status_bar "$UDID" override --time 9:41 --dataNetwork wifi --wifiBars 3 --cellularBars 4 --batteryState charged --batteryLevel 100
xcodegen generate -q
xcodebuild build-for-testing -project Complice.xcodeproj -scheme Complice -destination "id=$UDID" CODE_SIGNING_ALLOWED=NO -quiet

xcrun simctl io "$UDID" recordVideo --codec h264 --force "$OUT/preview-raw.mp4" &
RECORD=$!
sleep 1
TEST_RUNNER_COMPLICE_SHOTS_DIR="$OUT" TEST_RUNNER_COMPLICE_SHOTS_CODE="$CODE" TEST_RUNNER_COMPLICE_SHOTS_SERVER=http://127.0.0.1:8098 \
  xcodebuild test-without-building -project Complice.xcodeproj -scheme Complice -destination "id=$UDID" \
  -only-testing:CompliceUITests/StoreShots CODE_SIGNING_ALLOWED=NO -quiet || { kill -INT $RECORD; exit 1; }
kill -INT $RECORD; wait $RECORD 2>/dev/null || true
xcrun simctl status_bar "$UDID" clear
ls -1 "$OUT"
