#!/bin/sh
# Unit tests: both packages on the host (swift test), then the app scheme on the simulator
# (app unit tests plus the package test targets on iOS). No network access is needed.
set -eu
. "$(dirname "$0")/common.sh"
echo "== CWAClient (swift test) =="
(cd Packages/CWAClient && swift test)
echo "== ShelfmarkClient (swift test) =="
(cd Packages/ShelfmarkClient && swift test)
echo "== LibraryStore + LibrarySync (swift test) =="
(cd Packages/LibraryStore && swift test)
echo "== Colophon scheme (iOS simulator) =="
[ -d Colophon.xcodeproj ] || "$ROOT/scripts/generate.sh"
set -o pipefail 2>/dev/null || true
xcodebuild -project Colophon.xcodeproj -scheme Colophon -destination "$DESTINATION" \
  -derivedDataPath "$DERIVED_DATA" test "$@" | xcpretty_filter
echo "== Flag-off compile check: Store configuration without SHELFMARK =="
"$ROOT/scripts/build-store.sh"
