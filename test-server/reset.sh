#!/bin/bash
# DESTRUCTIVE, test server only: delete the colophon CWA test container and its
# named volumes, then recreate an empty container. Requires --yes.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/cwa.env"
[[ "${1:-}" == --yes ]] || { echo "Usage: $0 --yes   (wipes the local test library and users)" >&2; exit 2; }
if [[ "$(docker inspect --format '{{index .Config.Labels "com.jackabee.colophon"}}' "$CWA_CONTAINER" 2>/dev/null)" != cwa-test && -n "$(docker ps -aq -f name=^${CWA_CONTAINER}$)" ]]; then
  echo "Refusing: $CWA_CONTAINER is not labelled as the colophon test container." >&2; exit 1
fi
if [[ -x ~/.local/bin/devctl ]]; then ~/.local/bin/devctl stop "$CWA_CONTAINER" >/dev/null 2>&1 || true; fi
docker rm -f "$CWA_CONTAINER" >/dev/null 2>&1 || true
docker volume rm "$CWA_VOLUME_CONFIG" "$CWA_VOLUME_LIBRARY" "$CWA_VOLUME_INGEST" >/dev/null 2>&1 || true
rm -f "$here/../.cache/cookies"*.txt "$here/../.cache/"*.cookies 2>/dev/null || true
"$here/create-container.sh"
echo "Now: docker start $CWA_CONTAINER && test-server/seed.sh"
