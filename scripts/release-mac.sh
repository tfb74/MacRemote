#!/bin/bash
# Builds the Mac host for direct download: archive, Developer ID export,
# notarize + staple the app, then a signed, notarized DMG.
#
# Needs once: a "Developer ID Application" certificate of team 87G432SJNY in the
# keychain and notary credentials (see docs/RELEASE.md).
#   NOTARY_PROFILE  keychain profile for notarytool (default: macremote-notary)
#   BUILD_NUMBER    CFBundleVersion (default: timestamp, always increasing)
#   SKIP_NOTARIZE=1 stop after the signed export (for checking the signature)
set -euo pipefail
cd "$(dirname "$0")/.."

TEAM=87G432SJNY
NOTARY_PROFILE=${NOTARY_PROFILE:-macremote-notary}
BUILD_NUMBER=${BUILD_NUMBER:-$(date +%Y%m%d%H%M)}
OUT=build/release/mac
ARCHIVE=$OUT/MacHost.xcarchive

IDENTITY=$(security find-identity -v -p codesigning | grep "Developer ID Application" | grep "($TEAM)" | head -1 | awk '{print $2}' || true)
if [[ -z "$IDENTITY" ]]; then
  echo "No 'Developer ID Application' certificate for team $TEAM in the keychain – see docs/RELEASE.md." >&2
  exit 1
fi

rm -rf "$OUT"
mkdir -p "$OUT"
xcodegen generate

xcodebuild -project MacRemote.xcodeproj -scheme MacHost -configuration Release \
  -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" -allowProvisioningUpdates archive

xcodebuild -exportArchive -archivePath "$ARCHIVE" \
  -exportOptionsPlist scripts/ExportOptions-DeveloperID.plist \
  -exportPath "$OUT/export" -allowProvisioningUpdates

APP="$OUT/export/MacRemote Host.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -d --entitlements - "$APP"

if [[ "${SKIP_NOTARIZE:-0}" == 1 ]]; then
  echo "Signed export: $APP (notarization skipped)"
  exit 0
fi

# Notarize and staple the app itself, so it also passes Gatekeeper offline once copied out of the DMG.
ditto -c -k --keepParent "$APP" "$OUT/MacRemoteHost.zip"
xcrun notarytool submit "$OUT/MacRemoteHost.zip" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$APP"

DMG="$OUT/MacRemote-Host-$VERSION-$BUILD_NUMBER.dmg"
STAGING="$OUT/dmg"
mkdir -p "$STAGING"
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
hdiutil create -volname "MacRemote Host" -srcfolder "$STAGING" -ov -format UDZO "$DMG"
codesign --sign "$IDENTITY" --timestamp "$DMG"
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG"

spctl --assess --type execute --verbose "$APP"
spctl --assess --type open --context context:primary-signature --verbose "$DMG"
echo "Done: $DMG"
