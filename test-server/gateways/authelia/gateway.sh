#!/bin/bash
# Authelia forward auth behind Caddy, in front of the gateway fixtures' CWA (README.md here).
#
#   test-server/gateways/authelia/gateway.sh up       start (creates the CWA if needed), print the addresses
#   test-server/gateways/authelia/gateway.sh env      print the variables the tests read
#   test-server/gateways/authelia/gateway.sh expire   end every gateway session (Authelia keeps them in memory)
#   test-server/gateways/authelia/gateway.sh proxy-stop|proxy-start   stop or start Caddy (the addresses stop answering)
#   test-server/gateways/authelia/gateway.sh down     stop and remove the containers and the generated state
#
# GW_HTTPS_PORT (default 18131) is the one loopback port; every site is https://<name>.gw.localhost:<port>.
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../lib.sh"
NAME=authelia
export GW_STATE="$(gw_state_dir $NAME)"
export GW_HTTPS_PORT="${GW_HTTPS_PORT:-18131}"
IMAGE=authelia/authelia:4.39
compose() { docker compose -f "$here/compose.yml" "$@"; }

render() {
  mkdir -p "$GW_STATE/authelia" "$GW_STATE/caddy-data"
  local password secrets="$GW_STATE/secrets.env"
  if [[ ! -f "$secrets" ]]; then
    password="Gw1-$(gw_secret 8)"
    {
      echo "GW_USER=editor"
      echo "GW_PASSWORD=$password"
    } > "$secrets"
    chmod 600 "$secrets"
  fi
  source "$secrets"
  local digest
  digest="$(docker run --rm "$IMAGE" authelia crypto hash generate argon2 --password "$GW_PASSWORD" | sed -n 's/^Digest: //p')"
  # The gateway account has the CWA account's name: in mode B the gateway passes it to CWA.
  cat > "$GW_STATE/authelia/users_database.yml" <<YML
users:
  $GW_USER:
    displayname: "Gateway Fixture"
    password: "$digest"
    email: $GW_USER@example.invalid
    groups: [readers]
YML
  sed -e "s/@JWT_SECRET@/$(gw_secret)/" -e "s/@SESSION_SECRET@/$(gw_secret)/" -e "s/@STORAGE_KEY@/$(gw_secret)/" \
      -e "s/@HTTPS_PORT@/$GW_HTTPS_PORT/g" \
      -e "s/@SESSION_EXPIRATION@/${GW_SESSION_EXPIRATION:-1h}/" -e "s/@SESSION_INACTIVITY@/${GW_SESSION_INACTIVITY:-30m}/" \
      "$here/configuration.template.yml" > "$GW_STATE/authelia/configuration.yml"
  cp "$here/Caddyfile.template" "$GW_STATE/Caddyfile"
}

print_env() {
  source "$GW_STATE/secrets.env"
  cat <<ENV
export GW_AUTHELIA_PORTAL=https://auth.gw.localhost:$GW_HTTPS_PORT
export GW_AUTHELIA_MODE_A=https://books.gw.localhost:$GW_HTTPS_PORT
export GW_AUTHELIA_MODE_B=https://sso.gw.localhost:$GW_HTTPS_PORT
export GW_AUTHELIA_PREFIX=https://prefix.gw.localhost:$GW_HTTPS_PORT/books
export GW_AUTHELIA_USER=$GW_USER
export GW_AUTHELIA_PASSWORD=$GW_PASSWORD
export GW_AUTHELIA_CA=$GW_STATE/caddy-data/caddy/pki/authorities/local/root.crt
ENV
}

case "${1:-}" in
  up)
    gw_cwa_up
    gw_header_login Remote-User
    render
    compose up -d --quiet-pull
    gw_wait_url "https://auth.gw.localhost:$GW_HTTPS_PORT/" 120 -k
    print_env
    ;;
  env) print_env ;;
  expire)
    compose restart authelia >/dev/null
    gw_wait_url "https://auth.gw.localhost:$GW_HTTPS_PORT/" 60 -k
    echo "Authelia restarted: every gateway session ended"
    ;;
  proxy-stop) compose stop caddy ;;
  proxy-start)
    compose start caddy
    gw_wait_url "https://auth.gw.localhost:$GW_HTTPS_PORT/" 60 -k
    ;;
  down)
    compose down --remove-orphans
    gw_header_login ""
    rm -rf "$GW_STATE"
    gw_network_down
    ;;
  *) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2 ;;
esac
