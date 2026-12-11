#!/bin/sh
# Contract tests: CWAClient and UploadKit against the live local test server (docs/TEST_SERVER.md).
# Reads URL, the editor and the probe account from the untracked .env.test. The write tests
# restore everything they change (check with test-server/snapshot.py). Suites run one at a
# time so read-only expectations never see a write in progress. Logs in at most once per
# account per run (cookies are reused from .cache/contract-*cookies.plist).
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENV_FILE="$ROOT/.env.test"
if [ ! -f "$ENV_FILE" ]; then
  echo "No .env.test: contract tests skipped." >&2
  exit 0
fi
# shellcheck disable=SC1090
set -a; . "$ENV_FILE"; set +a
export CWA_CONTRACT_URL="${CWA_URL}"
export CWA_CONTRACT_USER="${CWA_EDITOR_USER}"
export CWA_CONTRACT_PASSWORD="${CWA_EDITOR_PASSWORD}"
export CWA_CONTRACT_PROBE_USER="${CWA_PROBE_USER:-}"
export CWA_CONTRACT_PROBE_PASSWORD="${CWA_PROBE_PASSWORD:-}"
# The upload suite deletes what it uploads, which needs the admin (the editor has no delete role).
export CWA_CONTRACT_ADMIN_USER="${CWA_ADMIN_USER:-}"
export CWA_CONTRACT_ADMIN_PASSWORD="${CWA_ADMIN_PASSWORD:-}"
# Every switch a step makes on the server is undone on exit, whatever the outcome.
restore_header_login() { (cd "$ROOT" && mise exec -- python test-server/header_login.py restore) || true; }
restore_locale() { (cd "$ROOT" && mise exec -- python test-server/account_locale.py restore) || true; }
TLS_PID=""
cleanup() {
  restore_locale
  restore_header_login
  [ -n "$TLS_PID" ] && kill "$TLS_PID" 2>/dev/null || true
  pkill -f "test-server/tls_fixture.py --port 18086" 2>/dev/null || true
}
trap cleanup EXIT
cd "$ROOT/Packages/CWAClient"
swift test --no-parallel --filter CWAClientContractTests "$@"
# The write self-check (LibrarySync) on the book the app would choose, with the library snapshot
# compared before and after: the check must leave nothing behind (0 differences).
SNAP_BEFORE="$ROOT/.cache/selfcheck-before.json"
SNAP_AFTER="$ROOT/.cache/selfcheck-after.json"
(cd "$ROOT" && mise exec -- python test-server/snapshot.py >"$SNAP_BEFORE")
(cd "$ROOT/Packages/LibraryStore" && swift test --no-parallel --filter LibrarySyncContractTests "$@")
(cd "$ROOT" && mise exec -- python test-server/snapshot.py >"$SNAP_AFTER")
(cd "$ROOT" && mise exec -- python test-server/snapshot.py --compare "$SNAP_BEFORE" "$SNAP_AFTER" | tail -1 | grep -qx "0 difference(s)") \
  && echo "Write self-check left the library unchanged" \
  || { echo "Write self-check changed the library:" >&2; (cd "$ROOT" && mise exec -- python test-server/snapshot.py --compare "$SNAP_BEFORE" "$SNAP_AFTER") >&2; exit 1; }
# Non-English account (locale-independent parsing): the same suite again with the editor's
# interface language switched (German by default; CONTRACT_LOCALE=fr etc.), restored afterwards
# whatever the outcome (test-server/account_locale.py). CWALocaleContractTests runs only here.
CONTRACT_LOCALE="${CONTRACT_LOCALE:-de}"
(cd "$ROOT" && mise exec -- python test-server/account_locale.py set "$CONTRACT_LOCALE")
CWA_CONTRACT_LOCALE="$CONTRACT_LOCALE" swift test --no-parallel --filter CWAClientContractTests "$@"
restore_locale
# Header-only sign-in (Phase 7, B3): CWA's reverse-proxy header login is switched on only for this
# step and restored afterwards, whatever the outcome (test-server/header_login.py).
(cd "$ROOT" && mise exec -- python test-server/header_login.py check >/dev/null) \
  && echo "Header login check passed" || { echo "Header login check FAILED" >&2; exit 1; }
(cd "$ROOT" && mise exec -- python test-server/header_login.py enable)
CWA_CONTRACT_HEADER_NAME=X-Colophon-User swift test --no-parallel --filter headerOnlySignInNeedsNoLoginForm "$@"
restore_header_login
# Trust on first use (Phase 7, B4): a self-signed HTTPS stand-in in front of the test server.
(cd "$ROOT" && exec mise exec -- python test-server/tls_fixture.py --port 18086 --upstream "$CWA_URL" \
  >"$ROOT/.cache/tls-fixture.log" 2>&1) &
TLS_PID=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
  curl -fsSk -m 2 "https://127.0.0.1:18086/_tls/fingerprint" >/dev/null 2>&1 && break
  sleep 1
done
CWA_CONTRACT_TLS_URL="https://127.0.0.1:18086" swift test --no-parallel --filter CWACertificateTrustContractTests "$@"
# Kobo device sync (Phase 7): adding a book to the editor's Kobo shelf offers it at the next sync.
(cd "$ROOT" && mise exec -- python test-server/kobo_sync_check.py >/dev/null) \
  && echo "Kobo device sync check passed" || { echo "Kobo device sync check FAILED" >&2; exit 1; }
# Strong session protection (Phase 7, A6): what a changed network does to a plain and a remembered session.
(cd "$ROOT" && mise exec -- python test-server/session_drop_check.py >/dev/null) \
  && echo "Session protection check passed" || { echo "Session protection check FAILED" >&2; exit 1; }
cd "$ROOT/Packages/UploadKit"
exec swift test --no-parallel --filter UploadKitContractTests "$@"
