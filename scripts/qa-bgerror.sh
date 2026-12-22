#!/bin/bash
# Self-check: a repo that breaks while its window tab is in the background must not put an error sheet on screen
# (a sheet makes AppKit bring that tab to the front). Builds its own fixture under /tmp/stemma-qa-bgerror, starts the Debug
# app on it, and moves .git of the background repo away. RESTORE=1 puts .git back before the tab is selected again.
# Expected output: "background: ... sheet=false", then "selected: ... sheet=true" (or sheet=false with RESTORE=1).
# Build first: xcodebuild -project Stemma.xcodeproj -scheme Stemma -derivedDataPath build -quiet build
set -u
cd "$(dirname "$0")/.."
ROOT=/tmp/stemma-qa-bgerror
scripts/qa-setup.sh "$ROOT" >/dev/null 2>&1 || { echo "fixture failed" >&2; exit 1; }
APP=build/Build/Products/Debug/Stemma.app/Contents/MacOS/Stemma
[ -x "$APP" ] || { echo "Build the Debug app first (see CLAUDE.md)" >&2; exit 1; }
"$APP" -repoStore "$ROOT/repos.json" -sessionKey bgerror -snapshot "$ROOT/shot.png" -snapshotTab 2 -snapshotShow bgerror \
  -snapshotDelay 20 -AppleLanguages "(en)" > "$ROOT/out.txt" 2>/dev/null &
PID=$!
sleep 3.5; mv "$ROOT/stemma-demo/.git" "$ROOT/stemma-demo/.git-away"
if [ "${RESTORE:-0}" = 1 ]; then sleep 3.5; mv "$ROOT/stemma-demo/.git-away" "$ROOT/stemma-demo/.git"; fi
wait $PID
grep BGERROR "$ROOT/out.txt"
EXPECT="sheet=true"; [ "${RESTORE:-0}" = 1 ] && EXPECT="sheet=false"
grep -q "BGERROR background: .*sheet=false" "$ROOT/out.txt" && grep -q "BGERROR selected: .*$EXPECT" "$ROOT/out.txt" && echo "bgerror OK" || { echo "bgerror FAILED" >&2; exit 1; }
