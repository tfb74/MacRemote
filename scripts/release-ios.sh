#!/bin/bash
# Archives the iOS/iPadOS client and uploads it to App Store Connect (TestFlight).
# Needs once: the app record in App Store Connect and the Apple account signed in
# to Xcode (Settings › Accounts) – see docs/RELEASE.md.
#   BUILD_NUMBER  CFBundleVersion (default: timestamp, always increasing)
#   EXPORT_ONLY=1 write the .ipa to build/release/ios/export instead of uploading
set -euo pipefail
cd "$(dirname "$0")/.."
# Xcode's export breaks with a non-system rsync (e.g. MacPorts) earlier on PATH.
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

BUILD_NUMBER=${BUILD_NUMBER:-$(date +%Y%m%d%H%M)}
OUT=build/release/ios
ARCHIVE=$OUT/RemoteClient.xcarchive

rm -rf "$OUT"
mkdir -p "$OUT"
xcodegen generate

xcodebuild -project MacRemote.xcodeproj -scheme RemoteClient -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" -allowProvisioningUpdates archive

OPTIONS=scripts/ExportOptions-AppStore.plist
if [[ "${EXPORT_ONLY:-0}" == 1 ]]; then
  OPTIONS=$OUT/ExportOptions.plist
  cp scripts/ExportOptions-AppStore.plist "$OPTIONS"
  /usr/libexec/PlistBuddy -c "Set :destination export" "$OPTIONS"
fi

xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$OPTIONS" \
  -exportPath "$OUT/export" -allowProvisioningUpdates
echo "Done (build $BUILD_NUMBER)"
