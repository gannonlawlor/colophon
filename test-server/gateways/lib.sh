#!/bin/bash
# Shared by the gateway fixtures (test-server/gateways/<name>/gateway.sh). Source it; do not run it.
#
# Every fixture puts a real gateway in front of one CWA 4.0.8 server of its own: a version-matrix
# server (`test-server/matrix.sh`, instance "gw", port 18120 by default), never the everyday
# `colophon-cwa-test`. All ports are bound to 127.0.0.1. Host names are subdomains of
# `gw.localhost`, which macOS (and so the iOS simulator) resolves to this machine without any
# DNS server or /etc/hosts entry. Secrets are generated at each start into
# `.cache/gateways/<name>/` (gitignored) and never committed.
set -euo pipefail
GW_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GW_LABEL=com.jackabee.colophon
GW_NETWORK=colophon-gw
export MATRIX_INSTANCE="${GW_CWA_INSTANCE:-gw}"
export MATRIX_PORT="${GW_CWA_PORT:-18120}"
GW_CWA_TAG="${GW_CWA_TAG:-v4.0.8}"

gw_state_dir() { echo "$GW_ROOT/.cache/gateways/$1"; }

gw_secret() { python3 -c 'import secrets,sys;print(secrets.token_hex(int(sys.argv[1])))' "${1:-32}"; }

# The CWA behind the gateways: created and seeded once, started when stopped, put on the
# fixtures' network under the name `cwa`.
gw_cwa_up() {
  local container
  container="$("$GW_ROOT/test-server/matrix.sh" env "$GW_CWA_TAG" | sed -n 's/^export COLOPHON_CWA_CONTAINER=//p')"
  if ! docker inspect "$container" >/dev/null 2>&1; then
    "$GW_ROOT/test-server/matrix.sh" up "$GW_CWA_TAG"
    "$GW_ROOT/test-server/matrix.sh" seed "$GW_CWA_TAG"
  else
    "$GW_ROOT/test-server/matrix.sh" up "$GW_CWA_TAG" >/dev/null
  fi
  if ! docker network inspect "$GW_NETWORK" >/dev/null 2>&1; then
    docker network create --label "$GW_LABEL=gateway-fixture" "$GW_NETWORK" >/dev/null
  fi
  if [[ "$(docker inspect --format "{{if index .NetworkSettings.Networks \"$GW_NETWORK\"}}yes{{end}}" "$container")" != yes ]]; then
    docker network connect --alias cwa "$GW_NETWORK" "$container"
  fi
  GW_CWA_CONTAINER="$container"
}

# CWA's "Allow Reverse Proxy Authentication" with the header the gateway sets (or off).
gw_header_login() {
  local header="$1"
  ( cd "$GW_ROOT" && eval "$("$GW_ROOT/test-server/matrix.sh" env "$GW_CWA_TAG")" \
    && HEADER_LOGIN_NAME="$header" mise exec -- python - "$header" <<'PY'
import os, sys
sys.path.insert(0, "test-server")
import header_login
header = sys.argv[1]
header_login.apply(bool(header), header or header_login.current()[1])
print("CWA reverse-proxy header login:", header or "off")
PY
  )
}

gw_wait_url() {
  local url="$1" deadline=$((SECONDS + ${2:-120}))
  shift 2 || true
  until curl -s -o /dev/null -m 5 "$@" "$url"; do
    (( SECONDS > deadline )) && { echo "No answer from $url" >&2; return 1; }
    sleep 2
  done
}

# Removes the network once no fixture uses it (the CWA container is disconnected first).
gw_network_down() {
  docker network inspect "$GW_NETWORK" >/dev/null 2>&1 || return 0
  local others
  others="$(docker network inspect --format '{{range .Containers}}{{.Name}} {{end}}' "$GW_NETWORK")"
  for c in $others; do
    [[ "$c" == colophon-cwa-matrix-* ]] && docker network disconnect "$GW_NETWORK" "$c" >/dev/null 2>&1 || true
  done
  others="$(docker network inspect --format '{{range .Containers}}{{.Name}} {{end}}' "$GW_NETWORK")"
  [[ -z "${others// /}" ]] && docker network rm "$GW_NETWORK" >/dev/null && echo "Removed network $GW_NETWORK"
  return 0
}
