#!/bin/bash
# Deliberately create the disposable local CWA test container (once).
# Day-to-day start/stop goes through `devctl start|stop colophon-cwa-test`.
# Never binds anything but 127.0.0.1. Named volumes keep data across restarts.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/cwa.env"
if docker inspect "$CWA_CONTAINER" >/dev/null 2>&1; then
  echo "Container $CWA_CONTAINER already exists; nothing to do." >&2
  exit 0
fi
for v in "$CWA_VOLUME_CONFIG" "$CWA_VOLUME_LIBRARY" "$CWA_VOLUME_INGEST"; do
  docker volume create "$v" >/dev/null
done
# No --rm and no restart policy: devctl owns start/stop.
docker create \
  --name "$CWA_CONTAINER" \
  --label com.jackabee.colophon=cwa-test \
  -e PUID=1000 -e PGID=1000 -e TZ=Etc/UTC \
  -e NETWORK_SHARE_MODE=false \
  -p "127.0.0.1:${CWA_HOST_PORT}:8083" \
  -v "$CWA_VOLUME_CONFIG:/config" \
  -v "$CWA_VOLUME_LIBRARY:/calibre-library" \
  -v "$CWA_VOLUME_INGEST:/cwa-book-ingest" \
  "$CWA_IMAGE"
echo "Created $CWA_CONTAINER. Start it with: devctl start colophon-cwa-test"
