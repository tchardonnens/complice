#!/bin/sh
# Runs the App Review demo partner ("Alex") until stopped. The review phone joins with the code below.
# Usage: tools/demo-partner.sh [server]   (default: the production server)
# Its encryption state and the review code stay in ~/.complice-demo.
set -e
cd "$(dirname "$0")/.."
export COMPLICE_DEMO_DIR="${COMPLICE_DEMO_DIR:-$HOME/.complice-demo}"
mkdir -p "$COMPLICE_DEMO_DIR"
# The code goes in the App Review notes; it is made once and kept out of the (public) repo.
if [ -z "$COMPLICE_DEMO_CODE" ]; then
  # In the app's own format (Shared.swift: CoupleCode), which the app reads whatever the case or spacing.
  [ -f "$COMPLICE_DEMO_DIR/code" ] || LC_ALL=C tr -dc 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789' </dev/urandom | head -c 16 | sed 's/..../&-/g; s/-$//' > "$COMPLICE_DEMO_DIR/code"
  export COMPLICE_DEMO_CODE="$(cat "$COMPLICE_DEMO_DIR/code")"
fi
echo "Review code: $COMPLICE_DEMO_CODE"
[ -n "$1" ] && export COMPLICE_SERVER="$1"
BIN=build/demo/Build/Products/Release/CompliceDemoPartner
if [ ! -x "$BIN" ]; then
  xcodegen generate -q
  xcodebuild -project Complice.xcodeproj -scheme CompliceDemoPartner -configuration Release -derivedDataPath build/demo -quiet build
fi
# Its settings go to ~/Library/Preferences/group.com.tchardonnens.complice.plist; the sandboxed Mac
# app keeps its own in its group container, so the two never meet. Run one demo partner at a time.
exec "$BIN"
