#!/bin/sh
# Build the app for the iOS simulator.
set -eu
. "$(dirname "$0")/common.sh"
[ -d Colophon.xcodeproj ] || "$ROOT/scripts/generate.sh"
set -o pipefail 2>/dev/null || true
xcodebuild -project Colophon.xcodeproj -scheme Colophon -destination "$DESTINATION" \
  -derivedDataPath "$DERIVED_DATA" build "$@" | xcpretty_filter
