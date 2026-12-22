#!/bin/sh
# Builds, then syncs every String(localized:) key into Stemma/Localizable.xcstrings
# (a plain xcodebuild extracts .stringsdata but does not update the catalog).
set -e
cd "$(dirname "$0")/.."
xcodebuild -project Stemma.xcodeproj -scheme Stemma -derivedDataPath build -quiet build
xcrun xcstringstool sync Stemma/Localizable.xcstrings --stringsdata $(find build/Build/Intermediates.noindex -name '*.stringsdata')
