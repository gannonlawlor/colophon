#!/bin/sh
# UI smoke test against the local test server (docs/TEST_SERVER.md): signs in as the editor
# account from .env.test, waits for the first sync and checks the book count.
# CWA_VERSION=<image tag> runs it against that version's matrix server (test-server/matrix.sh up/seed first).
# Logs in once per run; wait a minute between runs (the app allows two logins per minute).
set -eu
. "$(dirname "$0")/common.sh"
if [ ! -f "$ROOT/.env.test" ]; then
  echo "No .env.test: UI smoke test skipped." >&2
  exit 0
fi
set -a; . "$ROOT/.env.test"; set +a
[ -z "${CWA_VERSION:-}" ] || eval "$("$ROOT/test-server/matrix.sh" env "$CWA_VERSION")"
CACHE_DIR="${COLOPHON_CACHE_DIR:-$ROOT/.cache}"
if ! curl -fsS -m 5 "$CWA_URL/health" >/dev/null; then
  echo "Test server $CWA_URL is not reachable (devctl start colophon-cwa-test)." >&2
  exit 1
fi
# xcodebuild passes TEST_RUNNER_<NAME> to the test runner as <NAME>.
export TEST_RUNNER_COLOPHON_UITEST_URL="$CWA_URL"
export TEST_RUNNER_COLOPHON_UITEST_VERSION="$(printf %s "${CWA_VERSION:-}" | sed 's/^v//')"
export TEST_RUNNER_COLOPHON_UITEST_USER="$CWA_EDITOR_USER"
export TEST_RUNNER_COLOPHON_UITEST_PASSWORD="$CWA_EDITOR_PASSWORD"
# UploadTests deletes the book it uploads as the admin (the editor has no delete role).
export TEST_RUNNER_COLOPHON_UITEST_ADMIN_USER="$CWA_ADMIN_USER"
export TEST_RUNNER_COLOPHON_UITEST_ADMIN_PASSWORD="$CWA_ADMIN_PASSWORD"
# ReaderTests plays the Kobo: it reads and writes Emma's reading state with the editor's Kobo
# token (read from CWA's "Create/View" page, never regenerated).
export TEST_RUNNER_COLOPHON_UITEST_KOBO_TOKEN="$(cd "$ROOT" && mise exec -- python test-server/kobo_token.py 2>/dev/null || true)"
[ -d Colophon.xcodeproj ] || "$ROOT/scripts/generate.sh"
# EditingTourTests replaces the cover of The war of the worlds (book 32); keep the original and
# put it back afterwards, whatever the outcome.
COVER_BOOK=32
COVER_FILE="$CACHE_DIR/uitest-cover-$COVER_BOOK.jpg"
mkdir -p "$CACHE_DIR"
if [ ! -f "$COVER_FILE" ]; then
  (cd "$ROOT" && mise exec -- python test-server/cover.py save "$COVER_BOOK" "$COVER_FILE")
fi
restore_cover() {
  (cd "$ROOT" && mise exec -- python test-server/cover.py restore "$COVER_BOOK" "$COVER_FILE") \
    && rm -f "$COVER_FILE"
  # Safety net for values the Phase 4 tests create (stub publisher, bulk tag, uploads).
  (cd "$ROOT" && mise exec -- python test-server/uitest_cleanup.py) || true
}
# SignInMethodTests (Phase 7, B3): an SSO gateway stand-in in front of the test server, and CWA's
# reverse-proxy header login switched on for the run only (restored on exit, whatever the outcome).
GATEWAY_PORT=18085
GATEWAY_PASSWORD="fixture-$$"
GATEWAY_LOG="$ROOT/.cache/gateway-fixture.log"
(cd "$ROOT" && GATEWAY_FIXTURE_PASSWORD="$GATEWAY_PASSWORD" exec mise exec -- python test-server/gateway_fixture.py \
  --port "$GATEWAY_PORT" --upstream "$CWA_URL" >"$GATEWAY_LOG" 2>&1) &
GATEWAY_PID=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
  curl -fsS -m 2 "http://127.0.0.1:$GATEWAY_PORT/_gateway/status" >/dev/null 2>&1 && break
  sleep 1
done
export TEST_RUNNER_COLOPHON_UITEST_GATEWAY_URL="http://127.0.0.1:$GATEWAY_PORT"
export TEST_RUNNER_COLOPHON_UITEST_GATEWAY_PASSWORD="$GATEWAY_PASSWORD"
(cd "$ROOT" && mise exec -- python test-server/header_login.py enable)
export TEST_RUNNER_COLOPHON_UITEST_HEADER_NAME="X-Colophon-User"
cleanup() {
  kill "$GATEWAY_PID" 2>/dev/null || true
  pkill -f "test-server/gateway_fixture.py --port $GATEWAY_PORT" 2>/dev/null || true
  (cd "$ROOT" && mise exec -- python test-server/header_login.py restore) || true
  restore_cover
}
trap cleanup EXIT
set -o pipefail 2>/dev/null || true
xcodebuild -project Colophon.xcodeproj -scheme ColophonUITests -destination "$DESTINATION" \
  -derivedDataPath "$DERIVED_DATA" test "$@" | xcpretty_filter
