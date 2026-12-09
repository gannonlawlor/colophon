#!/bin/bash
# Deliberately create the disposable local Shelfmark test container (once).
# Day-to-day start/stop goes through `devctl start|stop colophon-shelfmark-test`.
# Binds only 127.0.0.1. A named volume keeps /config (users.db, settings) across restarts.
#
# Safety: no release source is enabled by this script or by shelfmark_setup.py. Every
# Shelfmark release source (direct download, Prowlarr, Jackett, Newznab, IRC, Soulseek,
# LibGen, AudiobookBay, Webshare) is off unless configured, and this test server must stay
# that way: Colophon's tests never search sources or download books (see docs/TEST_SERVER.md).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/shelfmark.env"
env_file="$here/../.env.test"
[[ -f "$env_file" ]] || { echo "Missing $env_file (SHELFMARK_API_KEY)" >&2; exit 1; }
api_key="$(grep '^SHELFMARK_API_KEY=' "$env_file" | cut -d= -f2-)"
[[ -n "$api_key" ]] || { echo "SHELFMARK_API_KEY is not set in .env.test" >&2; exit 1; }
if docker inspect "$SHELFMARK_CONTAINER" >/dev/null 2>&1; then
  echo "Container $SHELFMARK_CONTAINER already exists; nothing to do." >&2
  exit 0
fi
docker volume create "$SHELFMARK_VOLUME_CONFIG" >/dev/null
# The CWA volumes are created by create-container.sh; create them here too if missing.
docker volume create "$SHELFMARK_VOLUME_INGEST" >/dev/null
docker volume create "$SHELFMARK_VOLUME_LIBRARY" >/dev/null
# No --rm and no restart policy: devctl owns start/stop.
# Environment-supplied settings are locked in Shelfmark's settings UI.
docker create \
  --name "$SHELFMARK_CONTAINER" \
  --label com.jackabee.colophon=shelfmark-test \
  -e PUID=1000 -e PGID=1000 -e TZ=Etc/UTC \
  -e SHELFMARK_API_KEY="$api_key" \
  -e ONBOARDING=false \
  -e SEARCH_MODE=universal \
  -e METADATA_PROVIDER=openlibrary \
  -e OPENLIBRARY_ENABLED=true \
  -e INGEST_DIR=/cwa-book-ingest \
  -e BOOKS_OUTPUT_MODE=folder \
  -e LIBRARY_CHECK_CALIBRE_ENABLED=true \
  -e CALIBRE_LIBRARY_DB_PATH=/calibre-library/metadata.db \
  -e DIRECT_DOWNLOAD_ENABLED=false \
  -p "127.0.0.1:${SHELFMARK_HOST_PORT}:8084" \
  -v "$SHELFMARK_VOLUME_CONFIG:/config" \
  -v "$SHELFMARK_VOLUME_INGEST:/cwa-book-ingest" \
  -v "$SHELFMARK_VOLUME_LIBRARY:/calibre-library:ro" \
  "$SHELFMARK_IMAGE"
echo "Created $SHELFMARK_CONTAINER. Start it with: devctl start colophon-shelfmark-test"
echo "Then configure users once: mise exec -- python test-server/shelfmark_setup.py"
