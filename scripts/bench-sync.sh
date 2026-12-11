#!/bin/bash
# Large-library sync benchmark (release plan 1.4; results in docs/PERFORMANCE.md).
#
#   make bench-sync                          # 20,000 books on a disposable CWA 4.0.8 server
#   make bench-sync BENCH_BOOKS=50000        # grows the same server's library to 50,000 (KEEP=1 first)
#
# Brings up a matrix server of its own (instance "bench", port 18190 by default; never the everyday
# server), loads generated books with test-server/biglib.py until the library holds BENCH_BOOKS,
# creates the editor account, then runs the opt-in benchmark suite (Packages/LibraryStore,
# LibrarySyncBenchmarks, release build) as the editor while sampling the container's CPU every
# two seconds. Prints one JSON line per measurement and a CPU summary per sync phase, and appends
# both to .cache/bench/results.jsonl. Removes the server afterwards unless KEEP=1.
#
# Settings: BENCH_VERSION (image tag, v4.0.8), BENCH_BOOKS (20000), BENCH_FILTER (the Swift test
# filter, default the whole suite, then `biglib.py change` and quickSyncAfterChanges),
# BENCH_DETAIL_CONCURRENCY, MATRIX_INSTANCE, MATRIX_PORT, KEEP.
# Disk: about 10 MB of library per 1,000 books inside the container's volume (measured: PERFORMANCE.md).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
[ -f .env.test ] || { echo "No .env.test: benchmark skipped." >&2; exit 0; }
export MATRIX_INSTANCE="${MATRIX_INSTANCE:-bench}"
export MATRIX_PORT="${MATRIX_PORT:-18190}"
VERSION="${BENCH_VERSION:-v4.0.8}"
BOOKS="${BENCH_BOOKS:-20000}"
OUT_DIR="$ROOT/.cache/bench"
mkdir -p "$OUT_DIR"
set -a; . ./.env.test; set +a
test-server/matrix.sh up "$VERSION"
eval "$(test-server/matrix.sh env "$VERSION")"
mkdir -p "$COLOPHON_CACHE_DIR"

count_books() {
  docker exec "$COLOPHON_CWA_CONTAINER" python3 -c \
    "import sqlite3;print(sqlite3.connect('file:/calibre-library/metadata.db?mode=ro',uri=True).execute('select count(*) from books').fetchone()[0])"
}
have="$(count_books)"
if [ "$have" -lt "$BOOKS" ]; then
  echo "== Loading books $have..$((BOOKS - 1)) into $COLOPHON_CWA_CONTAINER"
  mise exec -- python test-server/biglib.py load --start "$have" --count "$((BOOKS - have))"
  test-server/matrix.sh up "$VERSION" >/dev/null
fi
echo "== Library holds $(count_books) books"
mise exec -- python test-server/biglib.py users

CPU_LOG="$OUT_DIR/cpu-$(date +%s).log"
( while :; do
    printf '%s %s\n' "$(date +%s)" "$(docker stats --no-stream --format '{{.CPUPerc}} {{.MemUsage}}' "$COLOPHON_CWA_CONTAINER" 2>/dev/null)"
    sleep 1
  done ) >"$CPU_LOG" &
SAMPLER=$!
cleanup() {
  kill "$SAMPLER" 2>/dev/null || true
  if [ "${KEEP:-0}" != 1 ]; then test-server/matrix.sh remove "$VERSION"; fi
}
trap cleanup EXIT

RESULT="$OUT_DIR/run-$(date +%s).jsonl"
KEPT_DB="$COLOPHON_CACHE_DIR/bench-synced.sqlite"
status=0
bench() {
  (cd Packages/LibraryStore && \
    CWA_BENCH_URL="$CWA_URL" CWA_BENCH_USER="$CWA_EDITOR_USER" CWA_BENCH_PASSWORD="$CWA_EDITOR_PASSWORD" \
    CWA_BENCH_CACHE_DIR="$COLOPHON_CACHE_DIR" CWA_BENCH_OUT="$RESULT" \
    CWA_BENCH_DETAIL_CONCURRENCY="${BENCH_DETAIL_CONCURRENCY:-}" \
    CWA_BENCH_KILL_LISTING_AT="$((BOOKS / 2))" CWA_BENCH_KEEP_DB="$KEPT_DB" \
    "$@" swift test -c release --no-parallel --filter "${BENCH_FILTER:-SyncBenchmarkTests}")
}
bench env || status=$?
# A handful of server-side changes, then the next foreground sync on the kept database.
if [ "$status" = 0 ] && [ -f "$KEPT_DB" ] && [ -z "${BENCH_FILTER:-}" ]; then
  mise exec -- python test-server/biglib.py change --add 5 --edit 3
  BENCH_FILTER=quickSyncAfterChanges bench env CWA_BENCH_DB="$KEPT_DB" || status=$?
fi
rm -f "$KEPT_DB"
kill "$SAMPLER" 2>/dev/null || true
mise exec -- python test-server/bench_report.py "$RESULT" "$CPU_LOG" --books "$(count_books)" --version "$VERSION" \
  | tee -a "$OUT_DIR/results.jsonl"
exit $status
