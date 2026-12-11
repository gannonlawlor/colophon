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

| Fixture | Ports | State |
|---|---|---|
| `authelia/` | 18131 (HTTPS) | written and run (mode A in the app up to the first sync; mode B and prefix by curl) |
| `authentik/`, `oauth2-proxy/`, `basic-auth/` | 18132–18134 planned | not written yet |

## Disk budget

The Docker VM's disk is 40 GB in total. Run one gateway stack at a time and remove its images
before pulling the next: authelia (~50 MB) + caddy (~50 MB) is small; authentik's server image
is ~700 MB and needs PostgreSQL as well.

## Resume

```sh
test-server/gateways/authelia/gateway.sh up          # CWA + Authelia + Caddy
SIMULATOR="<a dedicated simulator>" mise exec -- scripts/test-gateways.sh testAutheliaInFrontOfCWALogin
mise exec -- scripts/test-gateways.sh testAutheliaSingleSignOn
test-server/gateways/authelia/gateway.sh down        # gateway, header login off, state removed
MATRIX_INSTANCE=gw MATRIX_PORT=18120 test-server/matrix.sh down v4.0.8
docker image rm authelia/authelia:4.39 caddy:2.10.2-alpine
```
