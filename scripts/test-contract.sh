#!/bin/sh
# Contract tests: CWAClient against the live local test server (docs/TEST_SERVER.md).
# Reads URL and the editor account from the untracked .env.test. Read-only against the library.
# Logs in at most once per run (cookies are reused from .cache/contract-cookies.plist).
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
cd "$ROOT/Packages/CWAClient"
exec swift test --filter CWAClientContractTests "$@"
