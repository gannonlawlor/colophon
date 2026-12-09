# Colophon

Native iOS library manager for a Calibre-Web-Automated (CWA) v4.0.8 server. Plan: `docs/PLAN.md`; progress: `docs/STATUS.md`; code map: `docs/ARCHITECTURE.md`; server reference: `docs/API_NOTES.md`; local test server: `docs/TEST_SERVER.md`.

## Requirements

Xcode 27 with an iOS 26+ simulator, and [mise](https://mise.jdx.dev) (pins XcodeGen and Python in `mise.toml`). The Xcode project is generated and not committed.

## Commands

| Command | What it does |
|---|---|
| `make generate` | `xcodegen generate` → `Colophon.xcodeproj` |
| `make build` | Build the app for the simulator (`SIMULATOR="iPhone 18 Pro"` by default) |
| `make test` | `swift test` in both packages, then the `Colophon` scheme on the simulator (app unit tests plus the package tests on iOS). Offline. |
| `make test-contract` | CWAClient against the live local test server (opt-in; reads `.env.test`; read-only; reuses a saved session) |
| `make test-ui` | XCUITests: a browsing tour against the local test server (reuses the stored session), a 5,000-book scroll measurement (synthetic, offline) and the sign-in smoke test (resets and logs in). At most two logins per run; wait a minute between runs. |
| `make test-all` | All of the above |

The contract and UI tests need the test server running: `devctl start colophon-cwa-test` (see `docs/TEST_SERVER.md`). Without `.env.test` or a reachable server they are skipped. Never point them at a real server.

Set `SIMULATOR` or `DESTINATION` to choose another simulator, e.g. `SIMULATOR="iPhone 17e" make test`.

Debug stress mode: launch a DEBUG build with the argument `-ColophonSyntheticBooks 5000` to browse 5,000 synthetic books in a temporary database (no server, the real library untouched).
