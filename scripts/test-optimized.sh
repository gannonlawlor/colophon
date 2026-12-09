#!/bin/sh
# The app scheme's unit tests (app and package targets) compiled with optimisation, as the
# Release and TestFlight builds are. `make test` compiles without it, so a fault that only an
# optimised build has (the fetch-metadata crash in TestFlight 0.1 (1) was one) passes there.
# Uses its own derived data so the unoptimised build products stay warm. No network access.
set -eu
. "$(dirname "$0")/common.sh"
[ -d Colophon.xcodeproj ] || "$ROOT/scripts/generate.sh"
set -o pipefail 2>/dev/null || true
xcodebuild -project Colophon.xcodeproj -scheme Colophon -destination "$DESTINATION" \
  -derivedDataPath "$ROOT/.build/DerivedData-optimized" SWIFT_OPTIMIZATION_LEVEL=-O test "$@" | xcpretty_filter
