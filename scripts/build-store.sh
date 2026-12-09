#!/bin/sh
# Build the Store configuration (no Shelfmark integration, docs/DISTRIBUTION.md) for a generic
# iOS device without signing, then check that the app binary and its bundle carry no Shelfmark
# symbols or strings. Fails if any are found.
set -eu
. "$(dirname "$0")/common.sh"
[ -d Colophon.xcodeproj ] || "$ROOT/scripts/generate.sh"
STORE_DATA="$ROOT/.build/DerivedData-Store"
set -o pipefail 2>/dev/null || true
xcodebuild -project Colophon.xcodeproj -scheme Colophon -configuration Store \
  -destination 'generic/platform=iOS' -derivedDataPath "$STORE_DATA" \
  CODE_SIGNING_ALLOWED=NO build "$@" | xcpretty_filter
APP="$STORE_DATA/Build/Products/Store-iphoneos/Colophon.app"
[ -d "$APP" ] || { echo "Store build produced no app at $APP" >&2; exit 1; }
echo "== Checking $APP for Shelfmark =="
found=0
for file in $(find "$APP" -type f); do
  if LC_ALL=C grep -qi "shelfmark" "$file"; then
    echo "Shelfmark text in ${file#"$APP"/}:" >&2
    LC_ALL=C strings -a "$file" | grep -i "shelfmark" | head -5 >&2
    found=1
  fi
done
if nm -a "$APP/Colophon" 2>/dev/null | grep -qi "shelfmark"; then
  echo "Shelfmark symbols in the Colophon binary" >&2
  found=1
fi
if [ "$found" -ne 0 ]; then
  echo "FAILED: the Store build contains Shelfmark." >&2
  exit 1
fi
echo "OK: no Shelfmark symbols or strings in the Store build ($(du -sh "$APP" | cut -f1))."
