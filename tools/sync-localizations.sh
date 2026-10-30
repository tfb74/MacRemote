#!/bin/sh
# Syncs code strings into the source .xcstrings catalogs (Xcode export rewrites them in place).
# New keys appear without translations / with state "new" -> fill de/es, then run `swift test`.
# Review with `git diff -- MacHost RemoteClient Packages/MacRemoteKit/Sources`.
set -e
cd "$(dirname "$0")/.."
xcodegen generate
xcodebuild -exportLocalizations -project MacRemote.xcodeproj -localizationPath build/loc \
  -exportLanguage de -exportLanguage es
