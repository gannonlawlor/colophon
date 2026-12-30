#!/bin/sh
# Contract tests: CWAClient and UploadKit against the live local test server (docs/TEST_SERVER.md).
# Reads URL, the editor and the probe account from the untracked .env.test. The write tests
# restore everything they change (check with test-server/snapshot.py). Suites run one at a
# time so read-only expectations never see a write in progress. Logs in at most once per
# account per run (cookies are reused from .cache/contract-*cookies.plist).
#
# CWA_VERSION=<image tag> runs the suite against that version's matrix server instead
# (test-server/matrix.sh up/seed <tag> first; docs/COMPATIBILITY.md). The tag of the everyday
# server (cwa.env) or an empty value means the everyday server, unless MATRIX_INSTANCE or
# MATRIX_PORT is set: then even the everyday server's tag means that instance's matrix server
# (a 4.0.8 server of one's own; every helper script then reads from its container).
# CONTRACT_KEEP_GOING=1 runs every step even after a failure and prints a summary (exit 1 if any failed).
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENV_FILE="$ROOT/.env.test"
if [ ! -f "$ENV_FILE" ]; then
  echo "No .env.test: contract tests skipped." >&2
  exit 0
fi
# shellcheck disable=SC1090
set -a; . "$ENV_FILE"; set +a
# shellcheck disable=SC1091
. "$ROOT/test-server/cwa.env"
CWA_VERSION="${CWA_VERSION:-}"
if [ -n "$CWA_VERSION" ] && { [ "$CWA_VERSION" != "${CWA_IMAGE##*:}" ] || [ -n "${MATRIX_INSTANCE:-}${MATRIX_PORT:-}" ]; }; then
  eval "$("$ROOT/test-server/matrix.sh" env "$CWA_VERSION")"
  if [ "$(docker inspect --format '{{.State.Running}}' "$COLOPHON_CWA_CONTAINER" 2>/dev/null)" != true ]; then
    echo "$COLOPHON_CWA_CONTAINER is not running: test-server/matrix.sh up $CWA_VERSION && test-server/matrix.sh seed $CWA_VERSION" >&2
    exit 1
  fi
  echo "Contract suite against CWA $CWA_VERSION ($CWA_URL)"
else
  CWA_VERSION="${CWA_IMAGE##*:}"
fi
# A CWA container restarted while an upload was being imported keeps that import's marker
# (/tmp/cwa_ingest_processing/*.processing, in the container's own layer, so a restart does not
# clear it). With one present CWA never finishes its post-import follow-up and answers every
# duplicate scan with 409 "ingest in progress". Markers older than two minutes belong to no
# running import on a test server: remove them. (Test servers only; never a real one.)
CONTRACT_CONTAINER="${COLOPHON_CWA_CONTAINER:-colophon-cwa-test}"
STALE_MARKERS="$(docker exec "$CONTRACT_CONTAINER" find /tmp/cwa_ingest_processing -name '*.processing' -mmin +2 -print -delete 2>/dev/null || true)"
[ -z "$STALE_MARKERS" ] || echo "Removed stale import markers from $CONTRACT_CONTAINER: $(echo "$STALE_MARKERS" | wc -l | tr -d ' ')"
CACHE_DIR="${COLOPHON_CACHE_DIR:-$ROOT/.cache}"
mkdir -p "$CACHE_DIR"
export CWA_CONTRACT_URL="${CWA_URL}"
# The version the server runs, for the tests that check what /health reports.
# A NextGen tag (`ng-v4.1.121`) is written the way NextGen's /health says it.
case "$CWA_VERSION" in
  ng-*) export CWA_CONTRACT_VERSION="Calibre-Web-NextGen/${CWA_VERSION#ng-}" ;;
  cw-*) export CWA_CONTRACT_VERSION="Calibre-Web/${CWA_VERSION#cw-}" ;;
  *) export CWA_CONTRACT_VERSION="$CWA_VERSION" ;;
esac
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
FAILED=""
# The TLS stand-in's port; another run on this machine can use a different one (CONTRACT_TLS_PORT).
TLS_PORT="${CONTRACT_TLS_PORT:-18086}"
cleanup() {
  restore_locale
  restore_header_login
  [ -n "$TLS_PID" ] && kill "$TLS_PID" 2>/dev/null || true
  pkill -f "test-server/tls_fixture.py --port $TLS_PORT " 2>/dev/null || true
}
trap cleanup EXIT
# step <name> <command…>: runs one step; stops the run on failure unless CONTRACT_KEEP_GOING=1.
step() {
  name="$1"; shift
  if "$@"; then
    echo "== step passed: $name"
  else
    echo "== step FAILED: $name" >&2
    FAILED="$FAILED
  $name"
    [ "${CONTRACT_KEEP_GOING:-0}" = 1 ] || exit 1
  fi
}
in_dir() { (cd "$1" && shift && "$@"); }
# swift_in <dir> <command…>: a swift test step that also fails when a suite that needs the server
# skipped (an unreachable server, or a /health the suites do not recognise, reads as "skipped").
# SKIP_ALSO names one more skip reason that fails the step (the TLS step: its fixture must run).
swift_in() {
  out="$CACHE_DIR/swift-step.log"
  (cd "$1" && shift && "$@") >"$out" 2>&1
  swift_status=$?
  cat "$out"
  if grep -qF -e 'skipped: "set CWA_CONTRACT_* (' -e 'skipped: "set CWA_CONTRACT_* with' -e "skipped: \"${SKIP_ALSO:-set CWA_CONTRACT_* (}" "$out"; then
    echo "Suites that need the server were skipped: is it up and does /health answer as CWA?" >&2
    return 1
  fi
  return $swift_status
}
py() { (cd "$ROOT" && mise exec -- python "$@"); }

step "CWAClient contract (English)" swift_in "$ROOT/Packages/CWAClient" swift test --no-parallel --filter CWAClientContractTests "$@"
# The write self-check (LibrarySync) on the book the app would choose, with the library snapshot
# compared before and after: the check must leave nothing behind (0 differences).
SNAP_BEFORE="$CACHE_DIR/selfcheck-before.json"
SNAP_AFTER="$CACHE_DIR/selfcheck-after.json"
self_check() {
  py test-server/snapshot.py >"$SNAP_BEFORE" || return 1
  swift_in "$ROOT/Packages/LibraryStore" swift test --no-parallel --filter LibrarySyncContractTests "$@" || return 1
  py test-server/snapshot.py >"$SNAP_AFTER" || return 1
  if py test-server/snapshot.py --compare "$SNAP_BEFORE" "$SNAP_AFTER" | tail -1 | grep -qx "0 difference(s)"; then
    echo "Write self-check left the library unchanged"
  else
    echo "Write self-check changed the library:" >&2
    py test-server/snapshot.py --compare "$SNAP_BEFORE" "$SNAP_AFTER" >&2
    return 1
  fi
}
step "Write self-check (LibrarySync), snapshot unchanged" self_check "$@"
# Non-English account (locale-independent parsing): the same suite again with the editor's
# interface language switched (German by default; CONTRACT_LOCALE=fr etc.), restored afterwards
# whatever the outcome (test-server/account_locale.py). CWALocaleContractTests runs only here.
CONTRACT_LOCALE="${CONTRACT_LOCALE:-de}"
locale_suite() {
  py test-server/account_locale.py set "$CONTRACT_LOCALE" || return 1
  status=0
  swift_in "$ROOT/Packages/CWAClient" env CWA_CONTRACT_LOCALE="$CONTRACT_LOCALE" swift test --no-parallel --filter CWAClientContractTests "$@" || status=1
  restore_locale
  return $status
}
step "CWAClient contract ($CONTRACT_LOCALE)" locale_suite "$@"
# Header-only sign-in (Phase 7, B3): CWA's reverse-proxy header login is switched on only for this
# step and restored afterwards, whatever the outcome (test-server/header_login.py).
header_suite() {
  py test-server/header_login.py check >/dev/null || { echo "Header login check FAILED" >&2; return 1; }
  echo "Header login check passed"
  py test-server/header_login.py enable || return 1
  status=0
  swift_in "$ROOT/Packages/CWAClient" env CWA_CONTRACT_HEADER_NAME=X-Colophon-User swift test --no-parallel --filter headerOnlySignInNeedsNoLoginForm "$@" || status=1
  restore_header_login
  return $status
}
step "Header-only sign-in" header_suite "$@"
# Trust on first use (Phase 7, B4): a self-signed HTTPS stand-in in front of the test server.
(cd "$ROOT" && exec mise exec -- python test-server/tls_fixture.py --port "$TLS_PORT" --upstream "$CWA_URL" \
  >"$CACHE_DIR/tls-fixture.log" 2>&1) &
TLS_PID=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
  curl -fsSk -m 2 "https://127.0.0.1:$TLS_PORT/_tls/fingerprint" >/dev/null 2>&1 && break
  sleep 1
done
SKIP_ALSO="scripts/test-contract.sh starts"
step "Certificate trust (TLS stand-in)" swift_in "$ROOT/Packages/CWAClient" env CWA_CONTRACT_TLS_URL="https://127.0.0.1:$TLS_PORT" swift test --no-parallel --filter CWACertificateTrustContractTests "$@"
SKIP_ALSO=""
kill "$TLS_PID" 2>/dev/null || true
TLS_PID=""
# Kobo device sync (Phase 7): adding a book to the editor's Kobo shelf offers it at the next sync.
step "Kobo device sync check" py test-server/kobo_sync_check.py
# Strong session protection (Phase 7, A6): what a changed network does to a plain and a remembered session.
step "Session protection check" py test-server/session_drop_check.py
step "UploadKit contract" swift_in "$ROOT/Packages/UploadKit" swift test --no-parallel --filter UploadKitContractTests "$@"

if [ -n "$FAILED" ]; then
  echo "Contract run against CWA $CWA_VERSION: failed steps:$FAILED" >&2
  exit 1
fi
echo "Contract run against CWA $CWA_VERSION: all steps passed"
