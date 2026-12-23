#!/bin/sh
# Unit tests: the packages on the host (swift test), then the app scheme on the simulator
# (app unit tests plus the package test targets on iOS). No network access is needed.
# First: the log privacy check (no value logged public without review).
set -eu
. "$(dirname "$0")/common.sh"
echo "== Log privacy (scripts/check-log-privacy.py) =="
python3 -I "$ROOT/scripts/check-log-privacy.py"
echo "== Network call sites (scripts/check-network-call-sites.py) =="
python3 -I "$ROOT/scripts/check-network-call-sites.py" --self-test
python3 -I "$ROOT/scripts/check-network-call-sites.py"
echo "== CWAClient (swift test) =="
(cd Packages/CWAClient && swift test)
echo "== LibraryStore + LibrarySync (swift test) =="
(cd Packages/LibraryStore && swift test)
echo "== PanelKit (swift test) =="
(cd Packages/PanelKit && swift test)
echo "== Colophon scheme (iOS simulator) =="
[ -d Colophon.xcodeproj ] || "$ROOT/scripts/generate.sh"
set -o pipefail 2>/dev/null || true
xcodebuild -project Colophon.xcodeproj -scheme Colophon -destination "$DESTINATION" \
  -derivedDataPath "$DERIVED_DATA" test "$@" | xcpretty_filter
