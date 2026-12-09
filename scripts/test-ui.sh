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
[ -d Colophon.xcodeproj ] || "$ROOT/scripts/generate.sh"
set -o pipefail 2>/dev/null || true
xcodebuild -project Colophon.xcodeproj -scheme ColophonUITests -destination "$DESTINATION" \
  -derivedDataPath "$DERIVED_DATA" test "$@" | xcpretty_filter
