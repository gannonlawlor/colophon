<div align="center">

# Colophon

**A fast, native iOS & iPadOS library manager and offline reader for Calibre-Web-Automated, Calibre-Web-NextGen and Calibre-Web**

*Browse, search, curate metadata, organize shelves, favorite books, upload files, and read offline with Kobo position sync — private, offline-first, and built for your own self-hosted library.*

[![Swift 6](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org)
[![Platform](https://img.shields.io/badge/Platform-iOS%2026%2B%20%7C%20iPadOS%2026%2B-0A84FF?style=flat-square&logo=apple&logoColor=white)](https://developer.apple.com)
[![CWA](https://img.shields.io/badge/Calibre--Web--Automated-4.x%20%7C%205.x-2E7D32?style=flat-square)](docs/COMPATIBILITY.md)
[![NextGen](https://img.shields.io/badge/Calibre--Web--NextGen-4.x-2E7D32?style=flat-square)](docs/COMPATIBILITY.md)
[![Calibre-Web](https://img.shields.io/badge/Calibre--Web-0.6.28%2B-2E7D32?style=flat-square)](docs/COMPATIBILITY.md)
[![Privacy](https://img.shields.io/badge/Privacy-Data%20Not%20Collected-5E5CE6?style=flat-square)](docs/store/PRIVACY_POLICY.md)

[Screenshots](#screenshots) · [Features](#features) · [Server Compatibility](#server-compatibility) · [Architecture](#architecture) · [Getting Started](#getting-started) · [Commands](#commands) · [Documentation](#documentation) · [Licence](#licence)

</div>

---

**Status:** in TestFlight testing (0.1), not yet on the App Store. "Colophon" is a working name.

> [!NOTE]
> Colophon requires your own server and an account on it: [Calibre-Web-Automated](https://github.com/crocodilestick/Calibre-Web-Automated) (CWA) 4.x or 5.x, [Calibre-Web-NextGen](https://github.com/new-usemame/Calibre-Web-NextGen) 4.x, or [Calibre-Web](https://github.com/janeczku/calibre-web) 0.6.28 or later. It does not include, sell, or discover books — it connects only to the server you run.

## Screenshots

*All screenshots show public-domain classics hosted on a local CWA test server.*

### iPhone

<div align="center">
<table>
  <tr>
    <td align="center" width="33%">
      <img src="docs/images/iphone-home.png" alt="Home screen with Continue Reading, Favorites, and Recently Added" width="240" /><br />
      <sub><b>Home</b> — Continue Reading, Favorites &amp; Recently Added</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/images/iphone-library.png" alt="Library grid showing classic public-domain covers" width="240" /><br />
      <sub><b>Library</b> — Offline-first grid &amp; list with overflow menu</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/images/iphone-book-detail.png" alt="Book detail screen for Pride and Prejudice" width="240" /><br />
      <sub><b>Book Detail</b> — Native controls, Favorites &amp; quick actions</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="33%">
      <img src="docs/images/iphone-reader.png" alt="Offline EPUB reader in Sepia theme" width="240" /><br />
      <sub><b>Offline Reader</b> — Sepia/Light/Dark themes &amp; Kobo sync</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/images/iphone-search.png" alt="Instant local Search tab showing Sherlock Holmes results" width="240" /><br />
      <sub><b>Search</b> — Instant local FTS5 search &amp; composable filters</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/images/iphone-book-detail-dark.png" alt="Book detail screen in Dark Mode" width="240" /><br />
      <sub><b>Dark Mode</b> — Series strip, tags &amp; rich metadata</sub>
    </td>
  </tr>
</table>
</div>

### iPad

<div align="center">
<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/images/ipad-home.png" alt="iPad Home view with NavigationSplitView sidebar" width="380" /><br />
      <sub><b>iPad Sidebar &amp; Home</b> — Persistent shelves, smart shelves &amp; quick sections</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/images/ipad-book-detail.png" alt="iPad Book Detail view in split view" width="380" /><br />
      <sub><b>iPad Split View</b> — Full series strip, details, formats &amp; identifiers</sub>
    </td>
  </tr>
</table>
</div>

---

## Features

| Area | Highlights |
|---|---|
| **Home, Favorites & Browsing** | Clean four-tab layout (**Home**, **Library**, **Search**, **Settings**). Start on **Home** with Continue Reading, **Favorites** (synced via a private `Favorites` shelf on CWA), Recently Added, Recent Series, Shelves, and popular tags. Syncs your catalogue into a local SQLite + FTS5 index (GRDB) for instant prefix search, composable filters (author, series, tag, format, language, publisher, read/archived), grid/list layouts, windowed paging tested at 5,000+ books, and optional offline cover caching. |
| **Offline Reader & Kobo Sync** | Download EPUB, Kobo edition (KEPUB), PDF, or comic (CBZ, CBR) files and read offline with Readium. **Guided View** reads comics panel by panel, with the panels found on the device. Includes Light, Sepia, and Dark themes, typography and margin controls, chapter navigation, floating Apple Books–style controls, zero-network book sandboxing (books cannot phone home or run remote scripts), and reading-position sync with CWA's Kobo sync. |
| **Verified Metadata Editing** | Single-field writes first with a protected full-form pipeline (`FullFormProtector`) that guards comma tags, half-star ratings, and author sorts — every save is verified against the server. Supports custom columns, local autocomplete with near-duplicate warnings, 2:3 cover replacement (Photos, camera, clipboard, or URL), and optimistic read/favorite/archive/shelf actions with Undo. |
| **Curation & Apple Intelligence** | Multi-provider **Fetch Metadata** with side-by-side field comparison; on-device **Auto-Tag** powered by Apple Intelligence (`FoundationModels`, on supported devices); **Needs Attention** triage queue with one-by-one fixing; **Bulk Edit** jobs with range selection and crash-resilient journaling; Server Administration panel for admin accounts. |
| **Uploads, Wishlist & Send To** | Background uploads from Files or the **Add to Colophon** Share Extension; **Send To** e-reader (email, Kobo sync shelves, or system share sheet) with history; **ISBN Barcode Scanner** and persistent **Wishlist** that auto-matches new acquisitions. |
| **Your Server, Your Way** | Sign in with **Password**, **Web Page** (Authelia, authentik, oauth2-proxy, Cloudflare Access, CWA OIDC), or **Headers Only**. Configure multiple addresses per server (e.g. home LAN + remote HTTPS) with automatic failover, trust-on-first-use certificate pinning for self-signed / private CA certs, and explicit per-address plain-HTTP opt-in. |
| **Native iOS & iPadOS** | Adaptive iPad `NavigationSplitView` sidebar with keyboard shortcuts and drag-to-shelf; **Recently Added** Home Screen widget, Spotlight search indexing, App Intents / Shortcuts, Dynamic Type, VoiceOver, Dark Mode, and `colophon://` deep links. |
| **Private by Design** | No developer server, no accounts with us, no analytics, no ads, and no tracking. Metadata provider cover previews are off by default; checks in `make test` enforce private logging and reviewed network call sites. |

---

## Server Compatibility

| Server | Status | Notes |
|---|---|---|
| **CWA 4.0.6, 4.0.7, 4.0.8** | Fully tested | Full browsing, reading, editing, shelves, uploads, Kobo sync, and admin support out of the box. |
| **CWA 5.0.0** | Fully tested | Through its new JSON API. Formats cannot be added to an existing book, and the app shows the account's own library only. |
| **Other CWA 4.x and 5.x** | Read-only until opted in | Connects read-only by default; **Settings → Server & Editing → Turn On Editing…** runs a quick, reversible write self-check to enable editing for that version. |
| **Calibre-Web-NextGen 4.1.121** | Fully tested | As CWA. Other 4.x releases connect read-only until opted in. |
| **Calibre-Web 0.6.28** | Fully tested | No magic shelves or CWA admin tools. The version is shown to administrators only, so other accounts start read-only until the editing check. Later versions connect read-only until opted in. |
| **CWA 3.x, Calibre-Web before 0.6.28** | Not supported | Refused cleanly with an explanation during connection. |

See [`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md) for the full version matrix, library-shape tests, and reverse-proxy / SSO gateway verification table.

---

## Architecture

Colophon is structured around clean local Swift packages with strict Swift 6 concurrency and zero network calls on list screens (views observe `LibraryStore` via `LiveQuery`).

```text
colophon/
├── App/                        SwiftUI app target (iPhone + iPad, @Observable ViewModels, Readium reader)
├── ShareUpload/                Share extension ("Add to Colophon") using UploadKit
├── Widgets/                    WidgetKit extension (Recently Added widget via App Group snapshot)
├── Shared/                     Types shared between the app and widget extension
├── Packages/
│   ├── CWAClient/              HTTP transport, session/CSRF/rate-limit guard, routes, HTML/OPDS/Kobo parsers
│   ├── LibraryStore/           GRDB SQLite/FTS5 schema, queries, observation + LibrarySync (SyncEngine, BookEditor)
│   ├── PanelKit/               Comic panel detection for Guided View (CoreGraphics only)
│   └── UploadKit/              App Group upload inbox & background URLSession multipart uploader
├── Fixtures/                   Recorded server answers for the unit tests (CWA 4.0.8, 4.0.0, 3.1.4)
├── AppTests/ & AppUITests/     Swift Testing unit suite & XCUITest end-to-end suite
├── docs/store/                 App Store listing, screenshots, privacy policy, privacy label & support docs
└── test-server/                Disposable local CWA container scripts, seeders & gateway fixtures
```

See [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) for the full data-flow diagram, sync design, and extension guides.

---

## Getting Started

### Requirements

- **Xcode 27** with an **iOS 26+** simulator
- **[mise](https://mise.jdx.dev)** — pins `xcodegen` (`2.49.0`) and `python` (`3.13.9`) in [`mise.toml`](mise.toml)

> [!NOTE]
> `Colophon.xcodeproj` is generated by XcodeGen from [`project.yml`](project.yml) and is not committed to git.

### Quick Start

```sh
mise install          # Install pinned XcodeGen and Python versions
make generate         # Generate Colophon.xcodeproj
make build            # Build (Debug) for the iOS Simulator
make test             # Run all offline unit tests + privacy/isolation checks
```

No server is needed for any of these. To run on your own iPhone, set your team as `DEVELOPMENT_TEAM` in `project.yml` and change the `com.jackabee.colophon` bundle ids and App Group to your own.

To target a different simulator, override `SIMULATOR` or `DESTINATION`:

```sh
SIMULATOR="iPhone 17e" make test
```

---

## Commands

| Command | Description |
|---|---|
| `make generate` | Runs `xcodegen generate` to create `Colophon.xcodeproj`. |
| `make build` | Builds the app for the simulator (`SIMULATOR="iPhone 18 Pro"` by default). |
| `make test` | Runs the log-privacy and network-call-site checks, `swift test` in `CWAClient`, `LibraryStore` and `PanelKit`, and the `Colophon` scheme on the simulator. Completely offline. |
| `make test-optimized` | Runs the unit tests compiled with optimisation (`-O`), matching Release and TestFlight builds. Run before `make testflight`. Completely offline. |
| `make test-contract` | Runs `CWAClient` and `UploadKit` contract tests against the live local test server (opt-in; reads `.env.test`; restores all mutations; includes header-login and self-signed TLS checks). |
| `make test-matrix VERSIONS=<tag>` | Runs the contract suite on a fresh server of another version or product, for example `v5.0.0`, `ng-v4.1.121` or `cw-0.6.28`. |
| `make test-ui` | Runs XCUITests against the local test server: browsing/editing tours, offline launch, custom columns, reader, admin panel, scan → wishlist, uploads, four tabs & swipe gating, 5,000-book synthetic scroll measurement, and SSO gateway / header-only sign-in. |
| `make test-all` | Runs `test`, `test-optimized`, `test-contract`, and `test-ui`. |
| `make testflight BUILD=<n>` | Archives a Release build and uploads it to TestFlight (needs the owner's team). |

### Live Test Server & iPad UI Tour

> [!CAUTION]
> **Never point contract or UI tests at a real server.** Always use the disposable local test container bound to `127.0.0.1`.

Contract and UI tests require the local test server (see [`docs/TEST_SERVER.md`](docs/TEST_SERVER.md)). Without `.env.test` or a reachable server, they are automatically skipped.

```sh
cp .env.test.example .env.test       # accounts for the local test server
test-server/create-container.sh      # once
docker start colophon-cwa-test       # wait about a minute the first time
test-server/seed.sh                  # once: accounts and public-domain books
```

> [!TIP]
> `make test-ui` consumes **four logins per run**. Because CWA rate-limits logins to 3/minute per username, wait a minute between consecutive UI test runs.

To run the iPad tour specifically:

```sh
SIMULATOR="iPad Pro 13-inch (M5)" scripts/test-ui.sh -only-testing:ColophonUITests/IPadTourTests
```

---

## Debug & Simulator Tools

### Deep Links

Test navigation directly on a booted simulator (also supports `home`, `shelf/<id>`, `needs-attention`, `wishlist`, and more — see [`docs/STATUS.md`](docs/STATUS.md)):

```sh
xcrun simctl openurl booted colophon://book/2
```

### 5,000-Book Synthetic Stress Mode

Launch a `Debug` build with the following argument to browse 5,000 deterministic synthetic books in a temporary database (no server required; your real library is untouched):

```text
-ColophonSyntheticBooks 5000
```

---

## Documentation

| Document | Contents |
|---|---|
| [`docs/STATUS.md`](docs/STATUS.md) | Current state, phase history, TestFlight build log, and verification checklists |
| [`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md) | Results per server and version (CWA 5.0.0, 4.0.x, 3.1.4, NextGen, Calibre-Web), library shapes, and SSO gateway tests |
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | Targets, packages, data flow, key types, sync design, and extension how-tos |
| [`docs/API_NOTES.md`](docs/API_NOTES.md) | Verified route behavior and quirks of each supported server |
| [`docs/DISTRIBUTION.md`](docs/DISTRIBUTION.md) | Release builds, App Transport Security, privacy manifests, and submission checklist |
| [`docs/BACKEND_EVALUATION.md`](docs/BACKEND_EVALUATION.md) | Other book servers that were considered |
| [`docs/TEST_SERVER.md`](docs/TEST_SERVER.md) | Disposable local test servers: setup, seed library, version matrix |
| [`docs/store/LISTING.md`](docs/store/LISTING.md) | App Store listing copy, keywords, age rating, export compliance, and App Review notes |
| [`docs/store/SCREENSHOTS.md`](docs/store/SCREENSHOTS.md) | App Store screenshot sets, verified dimensions, and suggested captions |
| [`docs/store/PRIVACY_POLICY.md`](docs/store/PRIVACY_POLICY.md) | Privacy policy and code-backed data-flow appendix |
| [`docs/store/PRIVACY_LABEL.md`](docs/store/PRIVACY_LABEL.md) | App Store privacy nutrition label answers (`Data Not Collected`) |
| [`docs/store/SUPPORT.md`](docs/store/SUPPORT.md) | User support & FAQ page (addresses, SSO gateways, Kobo sync, Favorites, diagnostics) |

---

## Licence

There is no licence yet: the source can be read here, but all rights are reserved. Third-party packages keep their own licences, listed in the app under Settings → About → Acknowledgements; the recorded server pages in [`Fixtures/`](Fixtures/README.md) belong to their projects.

Calibre-Web-Automated, Calibre-Web-NextGen and Calibre-Web are independent open-source projects. Colophon is not affiliated with them or with calibre.
