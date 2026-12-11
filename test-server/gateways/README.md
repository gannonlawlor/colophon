# Sign-in gateway fixtures (release plan 1.9)

Disposable gateways in front of a disposable CWA, all bound to 127.0.0.1. Never point them at
a real server.

- **CWA:** a matrix server of its own, `colophon-cwa-matrix-v4.0.8-gw` on port 18120
  (`MATRIX_INSTANCE=gw MATRIX_PORT=18120 test-server/matrix.sh …`). `lib.sh` creates and seeds it
  on first use, and joins it to the Docker network `colophon-gw` with the alias `cwa`.
- **Host names:** `*.localhost` resolves to loopback on macOS and in the simulator, so the
  fixtures use `books.gw.localhost`, `sso.gw.localhost`, `prefix.gw.localhost` and
  `auth.gw.localhost`. Cookies are scoped to `gw.localhost`.
- **Credentials** are generated at `up` into `.cache/gateways/<name>/secrets.env` (mode 600,
  untracked) and removed at `down`.
- **Control server** (`control.py`, port 18139, started by `scripts/test-gateways.sh`): lets the
  UI tests end a gateway session, end a user's CWA sessions, and stop or start a proxy.
- Every container, volume and network carries the label `com.jackabee.colophon`.

| Fixture | Ports | Host names | State |
|---|---|---|---|
| `authelia/` | 18131 (HTTPS) | `books.`, `sso.`, `prefix.`, `auth.gw.localhost` | run in the app: modes A, B and `/books/` prefix |
| `oidc/` | 18133 (HTTPS) | `oauth.`, `cwa.`, `dex.gw.localhost` | run in the app: oauth2-proxy + Dex, and CWA's own OpenID Connect with Dex |
| `basic-auth/` | 18134 (HTTPS) | `basic.gw.localhost` | run in the app: Caddy `basic_auth` |
| authentik | (18132 reserved) | | not written: over the disk budget (see COMPATIBILITY.md) |

The control server listens on 18139. Each fixture's own README says what it sets up and how
its `gateway.sh` ends sessions and stops the proxy.

## Disk budget

The Docker VM's disk is 40 GB in total. Run one gateway stack at a time and remove its images
before pulling the next: authelia (~50 MB) + caddy (~50 MB) is small; authentik's server image
is ~700 MB and needs PostgreSQL as well.

## Running

```sh
test-server/gateways/<fixture>/gateway.sh up         # creates the gw CWA on first use
SIMULATOR="<a dedicated simulator>" mise exec -- scripts/test-gateways.sh <test name>
test-server/gateways/<fixture>/gateway.sh down       # containers, state and CWA settings undone
MATRIX_INSTANCE=gw MATRIX_PORT=18120 test-server/matrix.sh remove v4.0.8
```

Tests: `testAutheliaInFrontOfCWALogin`, `testAutheliaSingleSignOn`, `testAutheliaUnderAPathPrefix`
(authelia), `testOAuth2ProxyWithDex`, `testCWAOwnOpenIDConnectLogin` (oidc),
`testHTTPBasicAtTheProxy` (basic-auth). Each takes about five minutes and two or three CWA
sign-ins. Remove the images afterwards (`authelia/authelia:4.39`, `ghcr.io/dexidp/dex:v2.44.0`,
`quay.io/oauth2-proxy/oauth2-proxy:v7.12.0`, `caddy:2.10.2-alpine`).
