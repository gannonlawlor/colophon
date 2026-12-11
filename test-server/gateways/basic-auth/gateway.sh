#!/bin/bash
# HTTP Basic auth at Caddy in front of the gateway fixtures' CWA (README.md here).
#
#   test-server/gateways/basic-auth/gateway.sh up       start (creates the CWA if needed), print the address
#   test-server/gateways/basic-auth/gateway.sh env      print the variables the tests read
#   test-server/gateways/basic-auth/gateway.sh expire   nothing to end (Basic auth has no session); says so
#   test-server/gateways/basic-auth/gateway.sh proxy-stop|proxy-start   stop or start Caddy
#   test-server/gateways/basic-auth/gateway.sh down     stop and remove the container and the generated state
#
# GW_HTTPS_PORT (default 18134): https://basic.gw.localhost:<port>.
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../lib.sh"
NAME=basic-auth
export GW_STATE="$(gw_state_dir $NAME)"
export GW_HTTPS_PORT="${GW_HTTPS_PORT:-18134}"
compose() { docker compose -f "$here/compose.yml" "$@"; }

render() {
  mkdir -p "$GW_STATE/caddy-data"
  local secrets="$GW_STATE/secrets.env"
  if [[ ! -f "$secrets" ]]; then
    { echo "GW_USER=reader"; echo "GW_PASSWORD=Gw1-$(gw_secret 8)"; } > "$secrets"
    chmod 600 "$secrets"
  fi
  source "$secrets"
  local hash
  hash="$(htpasswd -bnBC 10 "" "$GW_PASSWORD" | tr -d ':\n' | sed 's/^\$2y\$/$2a$/')"
  sed -e "s/@USER@/$GW_USER/" -e "s#@HASH@#$hash#" "$here/Caddyfile.template" > "$GW_STATE/Caddyfile"
}

print_env() {
  source "$GW_STATE/secrets.env"
  cat <<ENV
export GW_BASIC_URL=https://basic.gw.localhost:$GW_HTTPS_PORT
export GW_BASIC_USER=$GW_USER
export GW_BASIC_PASSWORD=$GW_PASSWORD
export GW_BASIC_CA=$GW_STATE/caddy-data/caddy/pki/authorities/local/root.crt
ENV
}

case "${1:-}" in
  up)
    gw_cwa_up
    gw_header_login ""
    render
    compose up -d --quiet-pull
    gw_wait_url "https://basic.gw.localhost:$GW_HTTPS_PORT/health" 60 -k
    print_env
    ;;
  env) print_env ;;
  expire) echo "HTTP Basic auth has no session to end" ;;
  proxy-stop) compose stop caddy ;;
  proxy-start)
    compose start caddy
    gw_wait_url "https://basic.gw.localhost:$GW_HTTPS_PORT/health" 60 -k
    ;;
  down)
    compose down --remove-orphans
    rm -rf "$GW_STATE"
    gw_network_down
    ;;
  *) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2 ;;
esac
