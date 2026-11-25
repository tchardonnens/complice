#!/bin/sh
# Archives Complice and uploads it to TestFlight, signed and uploaded with the Apple account in Xcode.
# Usage: tools/testflight.sh
set -e
cd "$(dirname "$0")/.."
BUILD=$(date +%y%m%d%H%M) # every upload needs a higher build number
xcodegen generate -q
rm -rf build/Complice.xcarchive build/export
xcodebuild -project Complice.xcodeproj -scheme Complice -configuration Release -destination 'generic/platform=iOS' \
  -archivePath build/Complice.xcarchive -allowProvisioningUpdates CURRENT_PROJECT_VERSION="$BUILD" -quiet archive
xcodebuild -exportArchive -archivePath build/Complice.xcarchive -exportOptionsPlist tools/ExportOptions.plist \
  -exportPath build/export -allowProvisioningUpdates
echo "Uploaded build $BUILD; it shows up in TestFlight after Apple finishes processing (a few minutes)."
