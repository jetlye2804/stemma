#!/bin/bash
# Rebuilds the QA fixture and launches the Debug app on it (own repo list + session; your real repos/tabs are untouched).
# Run `xcodebuild -project Stemma.xcodeproj -scheme Stemma -derivedDataPath build -quiet build` first if needed.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/qa-setup.sh
APP=build/Build/Products/Debug/Stemma.app/Contents/MacOS/Stemma
[ -x "$APP" ] || { echo "Build the Debug app first (see CLAUDE.md)" >&2; exit 1; }
exec "$APP" -repoStore /tmp/stemma-qa/repos.json -sessionKey qa
