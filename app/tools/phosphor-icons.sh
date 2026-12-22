#!/bin/sh
# Copies the Phosphor icons (MIT, phosphoricons.com) the app uses into its asset catalog as 24pt
# template vectors named ph.<icon>, e.g. Image("ph.heart"). Only these ship, not all 9,000.
# Usage: tools/phosphor-icons.sh   (add a name below, rerun, commit the assets)
set -e
cd "$(dirname "$0")/.."
ICONS="bell bell-slash camera check checks download-simple eye eye-slash gear-six hand heart heart-fill
hourglass image infinity infinity-bold paper-plane-tilt shield-check-fill shield-warning
shield-warning-fill wifi-slash x chat-circle copy checks-light eye-light eye-slash-light paper-plane-tilt-light
arrow-clockwise arrow-bend-up-left info trash warning-circle bluetooth smiley plus arrow-circle-up-fill key sticker gif magnifying-glass
map-pin broadcast navigation-arrow"
SRC=$(mktemp -d)
git -c advice.detachedHead=false clone -q --depth 1 --branch 2.1.0 https://github.com/phosphor-icons/swift "$SRC"
OUT=Complice/Assets.xcassets/Phosphor
rm -rf "$OUT" && mkdir -p "$OUT"
echo '{"info":{"author":"xcode","version":1}}' > "$OUT/Contents.json"
for icon in $ICONS; do
  set="$OUT/ph.$icon.imageset"
  mkdir "$set"
  # 24pt natural size, so the icon fits tab bars, menus and labels as is; vectors scale it up.
  sed 's/viewBox="0 0 256 256"/width="24" height="24" viewBox="0 0 256 256"/' \
    "$SRC/Sources/PhosphorSwift/Resources/Assets.xcassets/SVG/$icon.imageset/$icon.svg" > "$set/$icon.svg"
  printf '{"images":[{"filename":"%s.svg","idiom":"universal"}],"info":{"author":"xcode","version":1},"properties":{"preserves-vector-representation":true,"template-rendering-intent":"template"}}\n' "$icon" > "$set/Contents.json"
done
rm -rf "$SRC"
echo "Copied $(echo $ICONS | wc -w | tr -d ' ') icons into $OUT"
