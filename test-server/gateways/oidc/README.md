# oauth2-proxy + Dex, and CWA's own OpenID Connect login

Dex v2.44 (identity provider, one static user), oauth2-proxy v7.12 and Caddy 2.10 (TLS with its
internal CA), on one loopback port, 18133 (`GW_HTTPS_PORT`):

- `https://oauth.gw.localhost:18133` — **oauth2-proxy** in front of CWA. Dex's page, then
  CWA's own form. Use **Web Page**. `/kobo/` is let through (`OAUTH2_PROXY_SKIP_AUTH_ROUTES=^/kobo/`).
- `https://cwa.gw.localhost:18133` — CWA itself with its **OpenID Connect** button (generic
  OIDC against Dex, login type OAuth). Use **Web Page** (chosen by hand: Test Address sees CWA).
- `https://dex.gw.localhost:18133/dex` — Dex. Caddy answers to this name inside the Docker
  network too, so the issuer URL is the same for the browser and for oauth2-proxy and CWA.

CWA's OAuth library refuses a plain-HTTP provider, and CWA checks the provider's certificate, so
`up` adds Caddy's root certificate to the CA bundle inside the fixtures' disposable CWA container
(between marker lines) and `down` removes it. A real setup with a private CA needs the same.

```sh
./gateway.sh up            # renders config (user editor@example.invalid, generated password), starts the stack, CWA's OIDC on
eval "$(./gateway.sh env)" # GW_OIDC_* URLs, user, password, CA path
./gateway.sh expire        # oauth2-proxy gets a new cookie secret: its sessions end
./gateway.sh proxy-stop    # / proxy-start: oauth2-proxy stops (Caddy answers 502 there)
./gateway.sh down          # stops the stack, CWA's OIDC login off, CA removed from CWA, state removed
```
