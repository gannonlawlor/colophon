# Architecture

A cold-start map for later phases. Build/test commands are in `README.md`; server behaviour in `docs/API_NOTES.md`.

## Targets and packages

```
project.yml                 XcodeGen spec (the .xcodeproj is generated, not committed)
App/                        SwiftUI app target "Colophon" (com.jackabee.colophon)
  ColophonApp.swift         @main, RootView (route switch)
  AppModel/                 AppModel (root state + dependency container), AppDependencies
  Features/                 Connection, Sync (initial sync, status text), Library placeholder,
                            Placeholders (Recently Added, Shelves), Settings, MainTabView
  Support/                  AppConfiguration (Info.plist ids, launch flags), AccountStore (Keychain),
                            LiveQuery (observation → @Observable)
AppTests/                   Swift Testing, hosted in the app; FakeServerTransport imitates CWA
AppUITests/                 XCUITest smoke test against the local test server (scheme ColophonUITests)
Packages/CWAClient          HTTP, auth, CSRF, routes, parsers. No UI, no persistence. Depends on SwiftSoup.
  Tests/CWAClientTests            fixture + stub-transport unit tests
  Tests/CWAClientContractTests    opt-in live tests (scripts/test-contract.sh)
Packages/LibraryStore       two products:
  LibraryStore              GRDB schema, writes, queries, observation. No networking.
  LibrarySync               SyncEngine: CWAClient → LibraryStore. Depends on both.
Fixtures/cwa-4.0.8/         Phase 0 recordings (+ opds/opds_new_editor.xml from Phase 1)
scripts/, Makefile          generate, build, test, test-contract, test-ui
```

Scheme `Colophon` tests: `ColophonTests` + the three package test targets (run on the simulator). Scheme `ColophonUITests`: the smoke test only.

## Data flow

```
CWA server
  │  HTTPTransport (URLSessionTransport: own cookie storage, no redirects followed)
  ▼
CWASession (actor)  — fixed User-Agent + custom headers (RequestBuilder), CSRF from /me,
  │                   302→/login ⇒ one silent re-login (CredentialProvider), 400 POST ⇒ one CSRF refresh,
  │                   LoginRateLimiter guard, ResponseClassifier → CWAError
  ▼
CWAClient (struct)  — typed routes; parsers in Parsing/ (JSON, HTML via SwiftSoup, OPDS via XMLParser)
  ▼  conforms to LibraryRemote
SyncEngine (actor)  — fullSync / enrich / quickSync / syncShelves / apply… (write-through)
  ▼  BookInput, EnrichmentInput, ShelfInput (store-side value types; the store never imports CWAClient)
LibraryStore (GRDB) — upsert/delete/enrichment writes; BookQuery reads; observe… streams
  ▼  AsyncThrowingStream
LiveQuery (@Observable, MainActor) ← views follow streams in `.task`
AppModel (@Observable, MainActor) owns session (client + engine), routes, sync activity
```

## Key types

**CWAClient**
- `ServerConfiguration`: normalised base URL (path prefix supported), `customHeaders`, fixed `userAgent`. `url(for:query:)` encodes queries for Werkzeug.
- `HTTPRequest` (method, path, query, `RequestBody` `.form/.json/.multipart`, `auth` `.session/.basic/.none`, `expects`), `RequestBuilder`, `HTTPTransport`, `HTTPResponse`.
- `CWASession` (actor): `send(_:)`, `login(_:)`, `logout()`, `currentCSRFToken()`, `authorizedRequest(for:)` (for covers/downloads loaded outside the client).
- `CWAClient`: `serverVersion()`, `login`, `logout`, `serverInfo(sampleBookID:)`, `listBooks`, `bookDetails(uuid:)`, `opdsBooks(offset:)`, `editForm(bookID:)`, `shelves()`, `shelfBooks(_:)`, `coverURL(bookID:resolution:)`, `downloadURL(bookID:format:)`.
- Models: `RemoteBook`, `BookListPage`, `RemoteBookDetails`, `RemoteFormat`, `OPDSBookEntry`, `OPDSBookPage`, `RemoteShelf`, `BookEditForm`, `ServerInfo` (`ServerVersion` + `AccountPermissions`).
- `CWAError`: `unauthorized(reason)`, `forbidden`, `rateLimited(retryAfter:)`, `unsupportedServer`, `server(status:message:)`, `network`, `decoding`.
- `LoginRateLimiter` + `LoginAttemptStore` (in-memory, UserDefaults, file).

**LibraryStore**
- `LibraryStore(url:)` / `.inMemory()` / `defaultDatabaseURL(appGroupIdentifier:)`; `eraseAll()`; `syncValue/setSyncValue/syncDate`.
- Writes: `beginGeneration`, `upsertBooks(_:generation:)`, `deleteBooks(notSeenIn:)`, `applyEnrichment`, `markDetailsUnavailable`, `booksNeedingDetails(refreshBefore:)`, `setIdentifiers`, `replaceShelves`.
- Reads: `books(matching: BookQuery, limit:offset:)`, `bookCount`, `totalBookCount`, `search`, `bookDetail(id:)`, `facetValues(_:)`, `recentlyAdded`, `shelves()`; each has an `observe…` counterpart.
- `BookQuery` = `BookSort` + `ascending` + `BookFilter` (+ `searchText`). Read models: `BookListItem`, `BookDetail`, `FacetValue`, `ShelfSummary`, `RecentlyAddedSection`.
- Schema doc comment in `Schema.swift`.

**LibrarySync**
- `SyncEngine(remote:store:configuration:)`; `fullSync(progress:)`, `enrich`, `quickSync`, `syncShelves`, `isFullSyncDue`, write-through `apply(changedBook:)`, `apply(details:)`, `apply(editForm:)`, `applyDeletion(bookIDs:)`.
- `SyncProgress`/`SyncPhase`, reports, `SyncStateKey`.

## Sync design in one paragraph

Full sync stamps every listed book with a new *generation*; deletion runs only after a complete pass that saw at least the server's total, and an interrupted pass resumes from its saved offset minus an overlap. Each book stores a *listing fingerprint* (`listingHash`); `bookEnrichment.detailsListingHash` records which fingerprint the `/ajax/book` details belong to, so details are fetched only when missing, stale (fingerprint changed) or older than 30 days. The OPDS pass (formats, sizes, pubdate) runs on every full sync because it is cheap. Results commit in batches, so enrichment is incremental across launches. Quick sync reads the newest pages until it meets a stored id.

## How to…

**Add a route.** In `CWAClient.swift` (or a new `CWAClient+Area.swift`), build an `HTTPRequest` and call `session.send`. Writes: `method: .post`, a `.form`/`.json`/`.multipart` body; CSRF, re-login and CSRF retry are automatic. Put parsing in `Parsing/`, add a fixture under `Fixtures/cwa-4.0.8/`, unit-test the parser, and add a read-only check to the contract suite if safe. Check `API_NOTES.md` for each route's quirks (e.g. some JSON errors come with status 200).

**Add a query.** Add a `static func name(_ db: Database, …)` in `LibraryStore+Queries.swift`, a public wrapper calling `writer.read`, and an `observe…` wrapper in `LibraryStore+Observation.swift`. Schema changes go in a new `registerMigration` in `Schema.swift` (never edit `v1`). Test with `LibraryStore.inMemory()` and the `Sample` library in `LibraryStoreTests`.

**Add a screen.** Create `App/Features/<Area>/<Name>View.swift` (+ `<Name>ViewModel.swift`, `@MainActor @Observable`). Read `AppModel` from `@Environment(AppModel.self)`; follow store streams with `LiveQuery` inside `.task`. Replace the placeholder in `MainTabView`. Give testable elements `accessibilityIdentifier`s.

## Conventions

- Swift 6 language mode everywhere; no `@preconcurrency`/blanket suppression. `@unchecked Sendable` is used only for lock-protected classes (stores, test stubs) and `ParsedPage`.
- Logging via `os.Logger`, subsystem `com.jackabee.colophon`.
- No force unwraps on server data; parsers return typed errors.
- Tests use Swift Testing (`import Testing`); UI tests use XCTest.
