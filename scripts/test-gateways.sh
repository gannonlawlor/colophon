#!/bin/bash
# Gateway UI tests (release plan 1.9): the app's connection life cycle through the real gateways in
# test-server/gateways/. Start the fixtures first (each README says how); this script reads the
# addresses of those that are up, starts the loopback control endpoint the tests use to end
# sessions, and runs GatewayTests. A test whose fixture is not up is skipped.
#
#   scripts/test-gateways.sh                     every test in GatewayTests
#   scripts/test-gateways.sh testAutheliaSingleSignOn   one test
#
# Uses only the fixtures' own CWA (test-server/matrix.sh instance "gw"), never colophon-cwa-test.
set -euo pipefail
. "$(dirname "$0")/common.sh"
GW="$ROOT/test-server/gateways"
[ -f "$ROOT/.env.test" ] || { echo "No .env.test (the fixtures' CWA accounts)." >&2; exit 1; }
set -a; . "$ROOT/.env.test"; set +a
export MATRIX_INSTANCE=gw MATRIX_PORT="${GW_CWA_PORT:-18120}"
eval "$("$ROOT/test-server/matrix.sh" env v4.0.8)"
curl -fsS -m 5 "$CWA_URL/health" >/dev/null || { echo "The fixtures' CWA ($CWA_URL) is not up: start a gateway fixture." >&2; exit 1; }

export TEST_RUNNER_COLOPHON_UITEST_URL="$CWA_URL"
export TEST_RUNNER_COLOPHON_UITEST_USER="$CWA_EDITOR_USER"
export TEST_RUNNER_COLOPHON_UITEST_PASSWORD="$CWA_EDITOR_PASSWORD"
export TEST_RUNNER_COLOPHON_UITEST_ADMIN_USER="$CWA_ADMIN_USER"
export TEST_RUNNER_COLOPHON_UITEST_ADMIN_PASSWORD="$CWA_ADMIN_PASSWORD"

found=""
if [ -f "$ROOT/.cache/gateways/authelia/secrets.env" ]; then
  eval "$("$GW/authelia/gateway.sh" env)"
  export TEST_RUNNER_COLOPHON_UITEST_GW_AUTHELIA_A_URL="$GW_AUTHELIA_MODE_A"
  export TEST_RUNNER_COLOPHON_UITEST_GW_AUTHELIA_B_URL="$GW_AUTHELIA_MODE_B"
  export TEST_RUNNER_COLOPHON_UITEST_GW_AUTHELIA_PREFIX_URL="$GW_AUTHELIA_PREFIX"
  export TEST_RUNNER_COLOPHON_UITEST_GW_AUTHELIA_USER="$GW_AUTHELIA_USER"
  export TEST_RUNNER_COLOPHON_UITEST_GW_AUTHELIA_PASSWORD="$GW_AUTHELIA_PASSWORD"
  found="$found authelia"
fi
if [ -f "$ROOT/.cache/gateways/authentik/secrets.env" ]; then
  eval "$("$GW/authentik/gateway.sh" env)"
  export TEST_RUNNER_COLOPHON_UITEST_GW_AUTHENTIK_A_URL="$GW_AUTHENTIK_MODE_A"
  export TEST_RUNNER_COLOPHON_UITEST_GW_AUTHENTIK_B_URL="$GW_AUTHENTIK_MODE_B"
  export TEST_RUNNER_COLOPHON_UITEST_GW_AUTHENTIK_USER="$GW_AUTHENTIK_USER"
  export TEST_RUNNER_COLOPHON_UITEST_GW_AUTHENTIK_PASSWORD="$GW_AUTHENTIK_PASSWORD"
  found="$found authentik"
fi
if [ -f "$ROOT/.cache/gateways/oidc/secrets.env" ]; then
  eval "$("$GW/oidc/gateway.sh" env)"
  export TEST_RUNNER_COLOPHON_UITEST_GW_OIDC_PROXY_URL="$GW_OIDC_PROXY"
  export TEST_RUNNER_COLOPHON_UITEST_GW_OIDC_CWA_URL="$GW_OIDC_CWA"
  export TEST_RUNNER_COLOPHON_UITEST_GW_OIDC_USER="$GW_OIDC_USER"
  export TEST_RUNNER_COLOPHON_UITEST_GW_OIDC_PASSWORD="$GW_OIDC_PASSWORD"
  found="$found oidc"
fi
if [ -f "$ROOT/.cache/gateways/basic-auth/secrets.env" ]; then
  eval "$("$GW/basic-auth/gateway.sh" env)"
  export TEST_RUNNER_COLOPHON_UITEST_GW_BASIC_URL="$GW_BASIC_URL"
  export TEST_RUNNER_COLOPHON_UITEST_GW_BASIC_PREFIX_URL="$GW_BASIC_PREFIX_URL"
  export TEST_RUNNER_COLOPHON_UITEST_GW_BASIC_USER="$GW_BASIC_USER"
  export TEST_RUNNER_COLOPHON_UITEST_GW_BASIC_PASSWORD="$GW_BASIC_PASSWORD"
  found="$found basic-auth"
fi
[ -n "$found" ] || { echo "No gateway fixture is up (test-server/gateways/*/gateway.sh up)." >&2; exit 1; }
echo "Gateway fixtures up:$found"

CONTROL_PORT="${GW_CONTROL_PORT:-18139}"
(cd "$ROOT" && GW_CWA_CONTAINER="$COLOPHON_CWA_CONTAINER" exec python3 "$GW/control.py" --port "$CONTROL_PORT" \
  >"$ROOT/.cache/gateways/control.log" 2>&1) &
CONTROL_PID=$!
trap 'kill $CONTROL_PID 2>/dev/null || true' EXIT
for _ in 1 2 3 4 5 6 7 8 9 10; do curl -fsS -m 2 "http://127.0.0.1:$CONTROL_PORT/status" >/dev/null 2>&1 && break; sleep 1; done
export TEST_RUNNER_COLOPHON_UITEST_GW_CONTROL="http://127.0.0.1:$CONTROL_PORT"

[ -d Colophon.xcodeproj ] || "$ROOT/scripts/generate.sh"
only="-only-testing:ColophonUITests/GatewayTests${1:+/$1}"
set -o pipefail
xcodebuild -project Colophon.xcodeproj -scheme ColophonUITests -destination "$DESTINATION" \
  -derivedDataPath "$DERIVED_DATA" test "$only" | xcpretty_filter
