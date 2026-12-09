#!/bin/bash
# DESTRUCTIVE, test server only: delete the colophon Shelfmark test container and its config
# volume (users, settings, request history), then recreate an empty container. Requires --yes.
# The shared CWA volumes (ingest, library) are left alone.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/shelfmark.env"
[[ "${1:-}" == --yes ]] || { echo "Usage: $0 --yes   (wipes the local Shelfmark test users and settings)" >&2; exit 2; }
if [[ -n "$(docker ps -aq -f name=^${SHELFMARK_CONTAINER}$)" && "$(docker inspect --format '{{index .Config.Labels "com.jackabee.colophon"}}' "$SHELFMARK_CONTAINER")" != shelfmark-test ]]; then
  echo "Refusing: $SHELFMARK_CONTAINER is not labelled as the colophon Shelfmark test container." >&2; exit 1
fi
~/.local/bin/devctl stop colophon-shelfmark-test >/dev/null 2>&1 || true
docker rm -f "$SHELFMARK_CONTAINER" >/dev/null 2>&1 || true
docker volume rm "$SHELFMARK_VOLUME_CONFIG" >/dev/null 2>&1 || true
rm -f "$here/../.cache/shelfmark-"*.cookies 2>/dev/null || true
"$here/create-shelfmark-container.sh"
echo "Now: devctl start colophon-shelfmark-test && mise exec -- python test-server/shelfmark_setup.py"
