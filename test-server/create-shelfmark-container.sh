#!/bin/bash
# Deliberately create the disposable local Shelfmark test container (once).
# Day-to-day start/stop goes through `devctl start|stop colophon-shelfmark-test`.
# Binds only 127.0.0.1. A named volume keeps /config (users.db, settings) across restarts.
#
#   test-server/create-shelfmark-container.sh             create it if it does not exist
#   test-server/create-shelfmark-container.sh --recreate  remove the container only (never a
#                                                         volume) and create it again, e.g. after
#                                                         a change to its environment or mounts
#
# Authentication is AUTH_METHOD=cwa, as on the owner's server: users sign in with their CWA
# username and password, which Shelfmark checks against CWA's app.db (the CWA test server's
# config volume, mounted read-only at /auth). The API key stays set on the test server so the
# key path keeps its contract tests; the owner's server has none.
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
  if [[ "${1:-}" != --recreate ]]; then
    echo "Container $SHELFMARK_CONTAINER already exists; nothing to do (use --recreate to rebuild it)." >&2
    exit 0
  fi
  if [[ "$(docker inspect --format '{{index .Config.Labels "com.jackabee.colophon"}}' "$SHELFMARK_CONTAINER")" != shelfmark-test ]]; then
    echo "Refusing: $SHELFMARK_CONTAINER is not labelled as the colophon Shelfmark test container." >&2
    exit 1
  fi
  ~/.local/bin/devctl stop colophon-shelfmark-test >/dev/null 2>&1 || docker stop --time 30 "$SHELFMARK_CONTAINER" >/dev/null 2>&1 || true
  # The container only: every volume (Shelfmark's config, CWA's) is kept.
  docker rm "$SHELFMARK_CONTAINER" >/dev/null
  echo "Removed container $SHELFMARK_CONTAINER (volumes kept)."
fi
docker volume create "$SHELFMARK_VOLUME_CONFIG" >/dev/null
# The CWA volumes are created by create-container.sh; create them here too if missing.
docker volume create "$SHELFMARK_VOLUME_INGEST" >/dev/null
docker volume create "$SHELFMARK_VOLUME_LIBRARY" >/dev/null
docker volume create "$SHELFMARK_VOLUME_CWA_CONFIG" >/dev/null
# No --rm and no restart policy: devctl owns start/stop.
# Environment-supplied settings are locked in Shelfmark's settings UI.
docker create \
  --name "$SHELFMARK_CONTAINER" \
  --label com.jackabee.colophon=shelfmark-test \
  -e PUID=1000 -e PGID=1000 -e TZ=Etc/UTC \
  -e SHELFMARK_API_KEY="$api_key" \
  -e ONBOARDING=false \
  -e AUTH_METHOD="$SHELFMARK_AUTH_METHOD" \
  -e CWA_DB_PATH=/auth/app.db \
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
  -v "$SHELFMARK_VOLUME_CWA_CONFIG:/auth:ro" \
  "$SHELFMARK_IMAGE"
echo "Created $SHELFMARK_CONTAINER. Start it with: devctl start colophon-shelfmark-test"
echo "Then configure it once: mise exec -- python test-server/shelfmark_setup.py"
