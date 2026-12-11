# Authelia + Caddy

Authelia 4.39 behind Caddy 2.10 (`forward_auth`), with Caddy's internal CA for TLS. One stack
serves three sites on port 18131 (`GW_HTTPS_PORT`):

- `https://books.gw.localhost:18131` — **mode A**: Authelia first, then CWA's own login. Use
  **Web Page**.
- `https://sso.gw.localhost:18131` — **mode B**: Authelia passes `Remote-User` and CWA's
  "Allow Reverse Proxy Authentication" (header `Remote-User`) signs the user in. Use **Web
  Page**, or **Headers Only** with **Add Proxy Password** (Authelia's user name and password).
  `/kobo/` bypasses Authelia here.
- `https://prefix.gw.localhost:18131/books/` — mode A under a path prefix (`X-Script-Name`).
- `https://auth.gw.localhost:18131` — Authelia's portal.

Caddy removes a client-sent `Remote-User` on every site; the removal is inside `route {}` so
that it runs before `forward_auth` copies the real one.

```sh
./gateway.sh up            # renders config, account editor / generated password, starts the stack
eval "$(./gateway.sh env)" # GW_AUTHELIA_* URLs, user, password, CA path
./gateway.sh expire        # restarts Authelia: its in-memory sessions end
./gateway.sh proxy-stop    # / proxy-start: the address stops answering
./gateway.sh down          # stops the stack, turns CWA header login off, removes state
```

To trust the CA outside the app: `.cache/gateways/authelia/caddy-data/caddy/pki/authorities/local/root.crt`.
