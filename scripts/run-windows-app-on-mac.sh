#!/bin/bash
# Development only: builds the Windows app for this Mac and starts it, e.g. to try the Windows
# host's pairing with the Mac client. Picture capture works only on Windows.
#
# The app is signed with the same Apple Development certificate as the Mac apps (team from
# project.yml). macOS ties firewall and privacy approvals to that signature, so they are given
# once and survive rebuilds; an ad-hoc signature changes with every build.
#   MACREMOTE_SIGN_IDENTITY  certificate name or SHA-1 (default: first "Apple Development"
#                            certificate of the project's team)
# Data: ~/Library/Application Support/MacRemote (host.bin, state.bin; the Mac apps use other
# files there). Portable mode is left out: its marker file next to the program breaks the seal.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$(brew --prefix rustup)/bin:$HOME/.cargo/bin:$PATH"

TEAM=$(awk '/DEVELOPMENT_TEAM:/ {print $2; exit}' project.yml)
IDENTITY=${MACREMOTE_SIGN_IDENTITY:-}
if [ -z "$IDENTITY" ]; then
  # The certificate whose subject carries the team (OU) the Mac apps are signed for.
  while read -r hash; do
    if security find-certificate -a -Z -p -c "Apple Development" | \
         awk -v h="$hash" '/^SHA-1 hash:/ {take=($3==h)} take' | \
         openssl x509 -noout -subject 2>/dev/null | grep -q "OU *= *$TEAM"; then
      IDENTITY=$hash
      break
    fi
  done < <(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2}')
fi
if [ -z "$IDENTITY" ]; then
  echo "No Apple Development certificate for team $TEAM; set MACREMOTE_SIGN_IDENTITY." >&2
  exit 1
fi

osascript -e 'tell application id "com.felixbaumann.macremote.windows" to quit' 2>/dev/null || true

(cd WindowsClient/src-tauri && cargo tauri build --debug --bundles app)

DEBUG=$PWD/WindowsClient/src-tauri/target/debug
# Copied to its own path: on a managed Mac the firewall keeps rules per path that cannot be
# removed, and an early unsigned build at the bundle's path may already be blocked.
APP="$DEBUG/dev/MacRemote Windows Dev.app"
rm -rf "$APP"
mkdir -p "$DEBUG/dev"
cp -R "$DEBUG/bundle/macos/MacRemote.app" "$APP"
rm -f "$APP/Contents/MacOS/portable" "$APP/Contents/MacOS/data"
# Own program name: a managed Mac's firewall may hold an old rule for "macremote" (an earlier
# unsigned build) that it matches by name and that cannot be removed without MDM.
EXE=MacRemoteWindowsDev
mv "$APP/Contents/MacOS/macremote" "$APP/Contents/MacOS/$EXE"
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable $EXE" "$APP/Contents/Info.plist"
codesign --force --sign "$IDENTITY" --identifier com.felixbaumann.macremote.windows \
  --options runtime --timestamp=none "$APP"
codesign --verify --strict "$APP"
echo "Signed: $(codesign -dvv "$APP" 2>&1 | grep -m1 '^Authority=')"

# Started from the shell so its output can be read; the log goes to target/debug.
"$APP/Contents/MacOS/$EXE" > "$DEBUG/windows-app.log" 2>&1 &
echo "Started (log: $DEBUG/windows-app.log)"
