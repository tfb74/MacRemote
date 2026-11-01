#!/bin/bash
# Builds the install DMG: app + Applications link, background with arrow, volume icon, fixed Finder layout.
# Usage: scripts/make-dmg.sh <path/to/MacRemote Host.app> <output.dmg>
# The Finder layout step asks once for permission to control Finder (Automation).
set -euo pipefail

APP="$1"
DMG="$2"
VOLNAME="MacRemote Host"
SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"
trap 'hdiutil detach "$MOUNT" -quiet 2>/dev/null || true; rm -rf "$WORK"' EXIT
MOUNT="/Volumes/$VOLNAME"

# Staging folder
STAGING="$WORK/staging"
mkdir -p "$STAGING/.background"
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
swift "$SCRIPTS/make-dmg-background.swift" "$WORK/bg.png" 1
swift "$SCRIPTS/make-dmg-background.swift" "$WORK/bg@2x.png" 2
tiffutil -cathidpicheck "$WORK/bg.png" "$WORK/bg@2x.png" -out "$STAGING/.background/background.tiff" 2>/dev/null

# Writable image, lay it out in Finder, then compress
hdiutil detach "$MOUNT" -quiet 2>/dev/null || true
hdiutil create -volname "$VOLNAME" -srcfolder "$STAGING" -fs HFS+ -format UDRW -ov "$WORK/rw.dmg" >/dev/null
hdiutil attach "$WORK/rw.dmg" -mountpoint "$MOUNT" -nobrowse -noautoopen -quiet
APP_NAME="$(basename "$APP")"
osascript <<EOF
tell application "Finder"
  tell disk "$VOLNAME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 840, 548}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 128
    set text size of opts to 13
    set background picture of opts to file ".background:background.tiff"
    set position of item "$APP_NAME" of container window to {170, 190}
    set position of item "Applications" of container window to {470, 190}
    update without registering applications
    delay 1
    close
  end tell
end tell
EOF
# Volume icon after the layout: Finder drops .VolumeIcon.icns while it writes .DS_Store
cp "$APP/Contents/Resources/AppIcon.icns" "$MOUNT/.VolumeIcon.icns"
xcrun SetFile -a C "$MOUNT"
sync
hdiutil detach "$MOUNT" -quiet
rm -f "$DMG"
hdiutil convert "$WORK/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
echo "DMG: $DMG"
