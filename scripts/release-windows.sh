#!/bin/bash
# Builds the Windows client on this Mac (cross-build, D28): NSIS setup and portable ZIP.
#   MACREMOTE_CK_API_TOKEN  CloudKit API token for internet access (optional; without it
#                           only the local network works). Never commit it.
#   MACREMOTE_CK_ENVIRONMENT  development | production (default production)
# Needs: rustup with target x86_64-pc-windows-gnu, mingw-w64, nsis, tauri-cli (docs/WINDOWS.md).
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$(brew --prefix rustup)/bin:$HOME/.cargo/bin:$PATH"
# makensis (Homebrew) crashes with bad_alloc when no locale is set.
export LC_ALL=en_US.UTF-8 LANG=en_US.UTF-8

TARGET=x86_64-pc-windows-gnu
# The build tool is pinned, and every crate comes from Cargo.lock as committed.
TAURI_CLI=2.13.0
if [ "$(cargo tauri --version 2>/dev/null)" != "tauri-cli $TAURI_CLI" ]; then
  echo "Needs tauri-cli $TAURI_CLI: cargo install tauri-cli --version $TAURI_CLI --locked" >&2
  exit 1
fi
VERSION=$(python3 -c 'import json;print(json.load(open("WindowsClient/src-tauri/tauri.conf.json"))["version"])')
OUT=build/release/windows
rm -rf "$OUT"
mkdir -p "$OUT"

(cd WindowsClient/ui && node --test tests/*.test.mjs)
(cd WindowsClient/src-tauri && cargo test --quiet --locked)
(cd WindowsClient/src-tauri && cargo tauri build --target "$TARGET" -- --locked)

BUILT=WindowsClient/src-tauri/target/$TARGET/release
SETUP="$BUILT/bundle/nsis/MacRemote_${VERSION}_x64-setup.exe"
[ -f "$SETUP" ] || { echo "Setup $SETUP not found" >&2; exit 1; }
cp "$SETUP" "$OUT/MacRemote-$VERSION-Setup.exe"

# Portable: the exe plus a file `portable` next to it keeps all data in `data\` beside it.
PORTABLE="$OUT/MacRemote-$VERSION-Portable"
mkdir -p "$PORTABLE"
cp "$BUILT/macremote.exe" "$PORTABLE/MacRemote.exe"
[ -f "$BUILT/WebView2Loader.dll" ] && cp "$BUILT/WebView2Loader.dll" "$PORTABLE/"
: > "$PORTABLE/portable"
cat > "$PORTABLE/README.txt" <<'TXT'
MacRemote for Windows - portable

Start MacRemote.exe. Pairings and settings are kept in the "data" folder next to it,
so the whole folder can live on a USB stick. Delete the file "portable" to store them
in your Windows profile instead.

Windows 10 and 11 normally have the Microsoft Edge WebView2 Runtime. If MacRemote does
not start, install it from https://go.microsoft.com/fwlink/p/?LinkId=2124703
TXT
(cd "$OUT" && zip -qr "MacRemote-$VERSION-Portable.zip" "MacRemote-$VERSION-Portable" && rm -rf "MacRemote-$VERSION-Portable")

(cd "$OUT" && shasum -a 256 *.exe *.zip > SHA256SUMS.txt)
cat "$OUT/SHA256SUMS.txt"
echo "Done: $OUT"
