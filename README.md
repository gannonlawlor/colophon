# Colophon

Native iOS library manager for a Calibre-Web-Automated (CWA) v4.0.8 server. Plan: `docs/PLAN.md`; progress: `docs/STATUS.md`; code map: `docs/ARCHITECTURE.md`; server reference: `docs/API_NOTES.md`; local test servers: `docs/TEST_SERVER.md`; Shelfmark: `docs/SHELFMARK_API_NOTES.md`; build variants: `docs/DISTRIBUTION.md`.

## Requirements

Xcode 27 with an iOS 26+ simulator, and [mise](https://mise.jdx.dev) (pins XcodeGen and Python in `mise.toml`). The Xcode project is generated and not committed.

## Commands

| Command | What it does |
|---|---|
| `make generate` | `xcodegen generate` → `Colophon.xcodeproj` |
| `make build` | Build the app for the simulator (`SIMULATOR="iPhone 18 Pro"` by default), with Shelfmark |
| `make build-store` | Build the Store configuration (no Shelfmark) for a generic device, unsigned, and fail if any Shelfmark symbol or string is in the product |
| `make test` | `swift test` in the packages (CWAClient, ShelfmarkClient, LibraryStore), then the `Colophon` scheme on the simulator (app unit tests plus the package tests on iOS), then the Store flag-off check (`build-store`). Offline. |
| `make test-contract` | CWAClient, UploadKit and ShelfmarkClient against the live local test servers (opt-in; reads `.env.test`; restores what it changes; reuses saved sessions). Also: CWA's reverse-proxy header login switched on for a check and restored (`test-server/header_login.py`), and trust on first use against a self-signed HTTPS stand-in (`test-server/tls_fixture.py`, started and stopped by the script). |
| `make test-ui` | XCUITests against the local test server (most reuse the stored session): tours, offline launch, custom columns, admin panel, scan → wishlist, uploads, Shelfmark (connection setup and search live; releases → queue → Open Book on the DEBUG stub server), a 5,000-book scroll measurement (synthetic) and the sign-in smoke test. Also the web sign-in through a loopback SSO gateway stand-in (`test-server/gateway_fixture.py`, started and stopped by the script) and header-only sign-in (CWA's header login switched on for the run and restored). Four logins per run (sign-in smoke; admin panel signs in as admin, then editor; the web sign-in); wait a minute between runs. The iPad tour: `SIMULATOR="iPad Pro 13-inch (M5)" scripts/test-ui.sh -only-testing:ColophonUITests/IPadTourTests`. |
| `make test-all` | All of the above |

The contract and UI tests need the test servers running: `devctl start colophon-cwa-test colophon-shelfmark-test` (see `docs/TEST_SERVER.md`). Without `.env.test` or a reachable server they are skipped. Never point them at a real server.

Set `SIMULATOR` or `DESTINATION` to choose another simulator, e.g. `SIMULATOR="iPhone 17e" make test`.

Deep links for trying things on the simulator: `xcrun simctl openurl booted colophon://book/32` (also `shelf/<id>`, `needs-attention`, `wishlist`, …; see `docs/STATUS.md` Phase 5).

Debug stress mode: launch a DEBUG build with the argument `-ColophonSyntheticBooks 5000` to browse 5,000 synthetic books in a temporary database (no server, the real library untouched).

Shelfmark screens without a Shelfmark server: launch a DEBUG build with `-ColophonShelfmarkStub 1` (or `requester`) for a canned server, then `xcrun simctl openurl booted 'colophon://shelfmark/search?q=frankenstein'`.
