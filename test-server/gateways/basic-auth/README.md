# HTTP Basic auth at the reverse proxy

Caddy 2.10 `basic_auth` (realm "Books", its own account `reader`, generated password) in front
of CWA's own sign-in, with Caddy's internal CA, on port 18134 (`GW_HTTPS_PORT`):
`https://basic.gw.localhost:18134`. `/kobo/` is exempt (an e-reader cannot answer the challenge).

In the app: **Password** (CWA's account) plus **Add Proxy Password…** under Custom Headers (the
proxy's account). Test Address says "The proxy asks for a password" and suggests exactly that.

```sh
./gateway.sh up            # renders the Caddyfile (bcrypt hash), starts Caddy
eval "$(./gateway.sh env)" # GW_BASIC_URL, user, password, CA path
./gateway.sh proxy-stop    # / proxy-start
./gateway.sh down
```
