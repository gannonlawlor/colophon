#!/bin/bash
# Seed (or re-seed) the local CWA test server. Safe to re-run.
set -euo pipefail
cd "$(dirname "$0")/.."
exec "$(command -v mise || echo /opt/homebrew/bin/mise)" exec -- python test-server/seed.py "$@"
