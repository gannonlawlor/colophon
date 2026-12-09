#!/bin/sh
# Contract tests: CWAClient against the live local test server (docs/TEST_SERVER.md).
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
cd "$ROOT/Packages/CWAClient"
swift test --no-parallel --filter CWAClientContractTests "$@"
cd "$ROOT/Packages/UploadKit"
exec swift test --no-parallel --filter UploadKitContractTests "$@"
