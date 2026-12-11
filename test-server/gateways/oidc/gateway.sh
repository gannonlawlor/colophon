#!/bin/bash
# oauth2-proxy + Dex in front of the gateway fixtures' CWA, and CWA's own OpenID Connect login
# against the same Dex (README.md here).
#
#   test-server/gateways/oidc/gateway.sh up       start (creates the CWA if needed), print the addresses
#   test-server/gateways/oidc/gateway.sh env      print the variables the tests read
#   test-server/gateways/oidc/gateway.sh expire   end every oauth2-proxy session (new cookie secret)
#   test-server/gateways/oidc/gateway.sh proxy-stop|proxy-start   stop or start oauth2-proxy (Caddy then answers 502)
#   test-server/gateways/oidc/gateway.sh down     stop and remove the containers, CWA's OIDC login off, state removed
#
# GW_HTTPS_PORT (default 18133): https://oauth.gw.localhost:<port> (oauth2-proxy) and
# https://cwa.gw.localhost:<port> (CWA with its OIDC button) and https://dex.gw.localhost:<port> (Dex).
# CWA must trust Caddy's private CA to talk to Dex: `up` adds it to the CA bundle inside the fixtures'
# disposable CWA container (as an administrator with a private CA would), `down` removes it.
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../lib.sh"
NAME=oidc
export GW_STATE="$(gw_state_dir $NAME)"
export GW_HTTPS_PORT="${GW_HTTPS_PORT:-18133}"
compose() { docker compose -f "$here/compose.yml" "$@"; }

proxy_env() {
  source "$GW_STATE/secrets.env"
  cat > "$GW_STATE/oauth2-proxy.env" <<ENV
OAUTH2_PROXY_PROVIDER=oidc
OAUTH2_PROXY_PROVIDER_DISPLAY_NAME=Dex
OAUTH2_PROXY_OIDC_ISSUER_URL=https://dex.gw.localhost:$GW_HTTPS_PORT/dex
OAUTH2_PROXY_PROVIDER_CA_FILES=/ca/root.crt
OAUTH2_PROXY_CLIENT_ID=oauth2-proxy
OAUTH2_PROXY_CLIENT_SECRET=$GW_PROXY_CLIENT_SECRET
OAUTH2_PROXY_REDIRECT_URL=https://oauth.gw.localhost:$GW_HTTPS_PORT/oauth2/callback
OAUTH2_PROXY_UPSTREAMS=http://cwa:8083
OAUTH2_PROXY_HTTP_ADDRESS=0.0.0.0:4180
OAUTH2_PROXY_EMAIL_DOMAINS=*
OAUTH2_PROXY_SCOPE=openid email profile
OAUTH2_PROXY_COOKIE_SECRET=$(gw_secret 16)
OAUTH2_PROXY_COOKIE_SECURE=true
OAUTH2_PROXY_REVERSE_PROXY=true
OAUTH2_PROXY_SKIP_PROVIDER_BUTTON=true
OAUTH2_PROXY_SKIP_AUTH_ROUTES=^/kobo/
ENV
  chmod 600 "$GW_STATE/oauth2-proxy.env"
}

render() {
  mkdir -p "$GW_STATE/caddy-data"
  local secrets="$GW_STATE/secrets.env"
  if [[ ! -f "$secrets" ]]; then
    {
      echo "GW_USER=editor"
      echo "GW_PASSWORD=Gw1-$(gw_secret 8)"
      echo "GW_PROXY_CLIENT_SECRET=$(gw_secret)"
      echo "GW_CWA_CLIENT_SECRET=$(gw_secret)"
    } > "$secrets"
    chmod 600 "$secrets"
  fi
  source "$secrets"
  local hash
  # Dex reads bcrypt; htpasswd writes the same algorithm under the $2y$ prefix.
  hash="$(htpasswd -bnBC 10 "" "$GW_PASSWORD" | tr -d ':\n' | sed 's/^\$2y\$/$2a$/')"
  sed -e "s/@HTTPS_PORT@/$GW_HTTPS_PORT/g" -e "s/@USER@/$GW_USER/g" \
      -e "s#@PASSWORD_HASH@#$hash#" -e "s/@USER_ID@/$(python3 -c 'import uuid;print(uuid.uuid4())')/" \
      -e "s/@PROXY_CLIENT_SECRET@/$GW_PROXY_CLIENT_SECRET/" -e "s/@CWA_CLIENT_SECRET@/$GW_CWA_CLIENT_SECRET/" \
      "$here/dex.template.yml" > "$GW_STATE/dex.yml"
  sed -e "s/@HTTPS_PORT@/$GW_HTTPS_PORT/g" "$here/Caddyfile.template" > "$GW_STATE/Caddyfile"
  proxy_env
}

# CWA's own OpenID Connect login (Admin → Configuration → Login type OAuth, generic provider),
# written into app.db; CWA reads it at start, so the container is restarted.
cwa_oidc() {
  local on="$1"
  source "$GW_STATE/secrets.env" 2>/dev/null || true
  docker exec -i "$GW_CWA_CONTAINER" python3 - "$on" "https://dex.gw.localhost:$GW_HTTPS_PORT/dex/.well-known/openid-configuration" \
      "${GW_CWA_CLIENT_SECRET:-}" "https://cwa.gw.localhost:$GW_HTTPS_PORT" <<'PY'
import sqlite3, sys
on, metadata, secret, redirect_host = sys.argv[1] == "on", sys.argv[2], sys.argv[3], sys.argv[4]
db = sqlite3.connect("/config/app.db")
if db.execute("select count(*) from oauthProvider where provider_name='generic'").fetchone()[0] == 0:
    db.execute("insert into oauthProvider (provider_name, active) values ('generic', 0)")
if on:
    # Dex's static users have no preferred_username claim (CWA's default username field); their
    # name is in "name", which CWA matches to the existing user of that name.
    db.execute("""update oauthProvider set oauth_client_id='cwa', oauth_client_secret=?, metadata_url=?,
                  scope='openid profile email', username_mapper='name', email_mapper='email',
                  login_button='OpenID Connect', active=1 where provider_name='generic'""", (secret, metadata))
    # No "OAuth redirect host": with one set, CWA sends every sign-in, from any address, to that
    # host (seen on 4.0.8: the oauth2-proxy address was redirected to cwa.gw.localhost). CWA
    # builds the callback from the forwarded host and scheme instead.
    db.execute("update settings set config_login_type=2, config_oauth_redirect_host=''")
else:
    db.execute("update oauthProvider set active=0, oauth_client_secret=NULL where provider_name='generic'")
    db.execute("update settings set config_login_type=0, config_oauth_redirect_host=''")
db.commit()
print("CWA OpenID Connect login:", "on" if on else "off")
PY
  docker restart "$GW_CWA_CONTAINER" >/dev/null
  gw_wait_url "http://127.0.0.1:$MATRIX_PORT/health" 180
}

# Caddy's root certificate in the CA bundle CWA's Python requests use (certifi), between markers.
cwa_trust_ca() {
  local action="$1" ca="$GW_STATE/caddy-data/caddy/pki/authorities/local/root.crt"
  [[ "$action" == remove || -f "$ca" ]] || { echo "No Caddy CA yet at $ca" >&2; return 1; }
  { [[ "$action" == add ]] && cat "$ca"; true; } | docker exec -i "$GW_CWA_CONTAINER" python3 -c '
import sys, certifi
action, path = sys.argv[1], certifi.where()
begin, end = "# colophon-gw-oidc CA begin\n", "# colophon-gw-oidc CA end\n"
text = open(path).read()
if begin in text:
    text = text[:text.index(begin)] + text[text.index(end) + len(end):]
if action == "add":
    text += begin + sys.stdin.read() + end
open(path, "w").write(text)
print("CWA trusts the fixture CA:", action == "add")
' "$action"
}

print_env() {
  source "$GW_STATE/secrets.env"
  cat <<ENV
export GW_OIDC_PROXY=https://oauth.gw.localhost:$GW_HTTPS_PORT
export GW_OIDC_CWA=https://cwa.gw.localhost:$GW_HTTPS_PORT
export GW_OIDC_DEX=https://dex.gw.localhost:$GW_HTTPS_PORT/dex
export GW_OIDC_USER=$GW_USER@example.invalid
export GW_OIDC_PASSWORD=$GW_PASSWORD
export GW_OIDC_CA=$GW_STATE/caddy-data/caddy/pki/authorities/local/root.crt
ENV
}

case "${1:-}" in
  up)
    gw_cwa_up
    gw_header_login ""
    render
    compose up -d --quiet-pull
    gw_wait_url "https://dex.gw.localhost:$GW_HTTPS_PORT/dex/.well-known/openid-configuration" 120 -k
    cwa_trust_ca add
    cwa_oidc on
    gw_wait_url "https://oauth.gw.localhost:$GW_HTTPS_PORT/ping" 120 -k
    print_env
    ;;
  env) print_env ;;
  expire)
    proxy_env
    compose up -d --force-recreate oauth2-proxy >/dev/null
    gw_wait_url "https://oauth.gw.localhost:$GW_HTTPS_PORT/ping" 60 -k
    echo "oauth2-proxy has a new cookie secret: every gateway session ended"
    ;;
  # Only oauth2-proxy: Caddy also serves CWA's own address (the second address in the UI test).
  proxy-stop) compose stop oauth2-proxy ;;
  proxy-start)
    compose start oauth2-proxy
    gw_wait_url "https://oauth.gw.localhost:$GW_HTTPS_PORT/ping" 60 -k
    ;;
  down)
    gw_cwa_up
    cwa_trust_ca remove
    compose down --remove-orphans
    cwa_oidc off
    rm -rf "$GW_STATE"
    gw_network_down
    ;;
  *) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2 ;;
esac
