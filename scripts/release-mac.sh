#!/bin/bash
# Builds the Mac host for direct download: archive, Developer ID export with
# notarization through the Xcode account (cloud signing), stapled app, DMG.
#   BUILD_NUMBER  CFBundleVersion (default: timestamp, always increasing)
set -euo pipefail
cd "$(dirname "$0")/.."
# Xcode's export breaks with a non-system rsync (e.g. MacPorts) earlier on PATH.
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

BUILD_NUMBER=${BUILD_NUMBER:-$(date +%Y%m%d%H%M)}
OUT=build/release/mac
ARCHIVE=$OUT/MacHost.xcarchive

rm -rf "$OUT"
mkdir -p "$OUT"
xcodegen generate

xcodebuild -project MacRemote.xcodeproj -scheme MacHost -configuration Release \
  -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" -allowProvisioningUpdates archive

# destination=upload: Xcode signs with Developer ID and submits for notarization.
xcodebuild -exportArchive -archivePath "$ARCHIVE" \
  -exportOptionsPlist scripts/ExportOptions-DeveloperID.plist \
  -exportPath "$OUT/upload" -allowProvisioningUpdates

# Poll until Apple has notarized it, then fetch the stapled app.
for attempt in $(seq 1 60); do
  if xcodebuild -exportNotarizedApp -archivePath "$ARCHIVE" -exportPath "$OUT/export" >"$OUT/notarized.log" 2>&1; then
    break
  fi
  if (( attempt == 60 )); then
    cat "$OUT/notarized.log" >&2
    echo "Notarization not finished after 30 min." >&2
    exit 1
  fi
  sleep 30
done

APP="$OUT/export/MacRemote Host.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
codesign --verify --deep --strict "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose "$APP"

DMG="$OUT/MacRemote-Host-$VERSION-$BUILD_NUMBER.dmg"
STAGING="$OUT/dmg"
mkdir -p "$STAGING"
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
hdiutil create -volname "MacRemote Host" -srcfolder "$STAGING" -ov -format UDZO "$DMG"
echo "Done: $DMG"
