#!/bin/sh
# UI smoke test against the local test server (docs/TEST_SERVER.md): signs in as the editor
# account from .env.test, waits for the first sync and checks the book count.
# Logs in once per run; wait a minute between runs (the app allows two logins per minute).
set -eu
. "$(dirname "$0")/common.sh"
if [ ! -f "$ROOT/.env.test" ]; then
  echo "No .env.test: UI smoke test skipped." >&2
  exit 0
fi
set -a; . "$ROOT/.env.test"; set +a
if ! curl -fsS -m 5 "$CWA_URL/health" >/dev/null; then
  echo "Test server $CWA_URL is not reachable (devctl start colophon-cwa-test)." >&2
  exit 1
fi
# xcodebuild passes TEST_RUNNER_<NAME> to the test runner as <NAME>.
export TEST_RUNNER_COLOPHON_UITEST_URL="$CWA_URL"
export TEST_RUNNER_COLOPHON_UITEST_USER="$CWA_EDITOR_USER"
export TEST_RUNNER_COLOPHON_UITEST_PASSWORD="$CWA_EDITOR_PASSWORD"
# UploadTests deletes the book it uploads as the admin (the editor has no delete role).
export TEST_RUNNER_COLOPHON_UITEST_ADMIN_USER="$CWA_ADMIN_USER"
export TEST_RUNNER_COLOPHON_UITEST_ADMIN_PASSWORD="$CWA_ADMIN_PASSWORD"
# ShelfmarkTests connects to the local Shelfmark test server with the admin API key (and removes
# the connection again). Skipped when the server is not configured or not running.
if [ -n "${SHELFMARK_URL:-}" ] && curl -fsS -m 5 "$SHELFMARK_URL/api/health" >/dev/null 2>&1; then
  export TEST_RUNNER_COLOPHON_UITEST_SHELFMARK_URL="$SHELFMARK_URL"
  export TEST_RUNNER_COLOPHON_UITEST_SHELFMARK_API_KEY="$SHELFMARK_API_KEY"
else
  echo "Shelfmark test server not reachable: the live Shelfmark UI test will skip." >&2
fi
[ -d Colophon.xcodeproj ] || "$ROOT/scripts/generate.sh"
# EditingTourTests replaces the cover of The war of the worlds (book 32); keep the original and
# put it back afterwards, whatever the outcome.
COVER_BOOK=32
COVER_FILE="$ROOT/.cache/uitest-cover-$COVER_BOOK.jpg"
mkdir -p "$ROOT/.cache"
if [ ! -f "$COVER_FILE" ]; then
  (cd "$ROOT" && mise exec -- python test-server/cover.py save "$COVER_BOOK" "$COVER_FILE")
fi
restore_cover() {
  (cd "$ROOT" && mise exec -- python test-server/cover.py restore "$COVER_BOOK" "$COVER_FILE") \
    && rm -f "$COVER_FILE"
  # Safety net for values the Phase 4 tests create (stub publisher, bulk tag, uploads).
  (cd "$ROOT" && mise exec -- python test-server/uitest_cleanup.py) || true
}
trap restore_cover EXIT
set -o pipefail 2>/dev/null || true
xcodebuild -project Colophon.xcodeproj -scheme ColophonUITests -destination "$DESTINATION" \
  -derivedDataPath "$DERIVED_DATA" test "$@" | xcpretty_filter
