# Architecture

A cold-start map for later phases. Build/test commands are in `README.md`; server behaviour in `docs/API_NOTES.md`.

## Targets and packages

```
project.yml                 XcodeGen spec (the .xcodeproj is generated, not committed)
App/                        SwiftUI app target "Colophon" (com.jackabee.colophon)
  ColophonApp.swift         @main, RootView (route switch)
  AppModel/                 AppModel (root state + dependency container), AppDependencies
  Features/                 Connection, Sync (initial sync, status text), Settings, MainTabView,
                            Books (shared list/grid, cells, covers), Library (collection screen,
                            search, filters), BookDetail, RecentlyAdded, Shelves
  Support/                  AppConfiguration (Info.plist ids, launch flags), AccountStore (Keychain),
                            LiveQuery (observation → @Observable), BrowsingPreferences, Debouncer
AppTests/                   Swift Testing, hosted in the app; FakeServerTransport imitates CWA;
                            Support/TestSupport.swift (ManualSleeper, waitUntil, freshDefaults)
AppUITests/                 XCUITests (scheme ColophonUITests): browsing tour and sign-in smoke test
                            against the local test server; 5,000-book scroll measurement (synthetic)
Packages/CWAClient          HTTP, auth, CSRF, routes, parsers. No UI, no persistence. Depends on SwiftSoup.
  Tests/CWAClientTests            fixture + stub-transport unit tests
  Tests/CWAClientContractTests    opt-in live tests (scripts/test-contract.sh)
Packages/LibraryStore       two products:
  LibraryStore              GRDB schema, writes, queries, observation. No networking.
  LibrarySync               SyncEngine: CWAClient → LibraryStore. Depends on both.
Fixtures/cwa-4.0.8/         Phase 0 recordings (+ opds/opds_new_editor.xml from Phase 1)
scripts/, Makefile          generate, build, test, test-contract, test-ui
```

Scheme `Colophon` tests: `ColophonTests` + the three package test targets (run on the simulator). Scheme `ColophonUITests`: the UI tests.

App dependencies: GRDB (via LibraryStore), SwiftSoup (via CWAClient, and directly for description rendering), Nuke + NukeUI 13.2.3 (covers).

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
- `CWAClient`: `serverVersion()`, `login`, `logout`, `serverInfo(sampleBookID:)`, `listBooks`, `bookDetails(uuid:)`, `opdsBooks(offset:)`, `editForm(bookID:)`, `shelves()`, `shelfBooks(_:)`, `coverURL(bookID:resolution:)`, `downloadURL(bookID:format:)`; media (`CWAClient+Media.swift`): `coverData(bookID:resolution:)` (rejects the SVG placeholder), `downloadBook(bookID:format:fallbackName:progress:)` → `DownloadedBook`, `CoverResolution.fitting(pointWidth:scale:)`.
- `CWASession.download(_:progress:)` streams to a file through `HTTPTransport.download` (same re-login rules as `send`); after a rate-limited silent re-login, requests fail fast until the retry time. `ContentDisposition` parses download file names.
- Models: `RemoteBook`, `BookListPage`, `RemoteBookDetails`, `RemoteFormat`, `OPDSBookEntry`, `OPDSBookPage`, `RemoteShelf`, `BookEditForm`, `ServerInfo` (`ServerVersion` + `AccountPermissions`).
- `CWAError`: `unauthorized(reason)`, `forbidden`, `rateLimited(retryAfter:)`, `unsupportedServer`, `server(status:message:)`, `network`, `decoding`.
- `LoginRateLimiter` + `LoginAttemptStore` (in-memory, UserDefaults, file).

**LibraryStore**
- `LibraryStore(url:)` / `.inMemory()` / `defaultDatabaseURL(appGroupIdentifier:)`; `eraseAll()`; `syncValue/setSyncValue/syncDate`.
- Writes: `beginGeneration`, `upsertBooks(_:generation:)`, `deleteBooks(notSeenIn:)`, `applyEnrichment`, `markDetailsUnavailable`, `booksNeedingDetails(refreshBefore:)`, `setIdentifiers`, `replaceShelves`.
- Reads: `books(matching: BookQuery, limit:offset:)`, `bookCount`, `totalBookCount`, `search`, `bookDetail(id:)`, `facetValues(_:)`, `recentlyAdded`, `shelves()`; each has an `observe…` counterpart. Browsing (`LibraryStore+Browsing.swift`): `bookIDs(matching:)` / `observeBookIDs(matching:)` (ordered ids only), `books(ids:)` (rows in the given order), `bookCount(addedAfter:)` / `observeBookCount(addedAfter:)`, `newestDateAdded()`.
- `BookQuery` = `BookSort` + `ascending` + `BookFilter` (+ `searchText`). `BookFilter.bookIDs` restricts to an explicit set (magic shelves). Read models: `BookListItem` (with `lastModified` for cover cache keys), `BookDetail`, `FacetValue`, `ShelfSummary`, `RecentlyAddedSection` → `RecentlyAddedEntry` (item + `MetadataFacts`).
- `SyntheticLibrary` / `addSyntheticBooks(count:)`: deterministic fake books for stress tests and the debug launch argument.
- Schema doc comment in `Schema.swift`.

**LibrarySync**
- `SyncEngine(remote:store:configuration:)`; `fullSync(progress:)`, `enrich`, `quickSync`, `syncShelves`, `isFullSyncDue`, write-through `apply(changedBook:)`, `apply(details:)`, `apply(editForm:)`, `applyDeletion(bookIDs:)`.
- `SyncProgress`/`SyncPhase`, reports, `SyncStateKey`.

## Browsing UI (Phase 2)

```
MainTabView ── Library: LibraryView ─► CollectionScreen(LibraryViewModel)
            │                              ├─ BookCollectionView(list | grid) over BookCollectionModel
            │                              ├─ header: SyncStatusLine, FilterChipsBar, result count
            │                              ├─ toolbar: layout toggle, sort menu, filters → FilterSheet → FacetPickerView
            │                              └─ .browseDestinations(): BrowseRoute
            │                                    .book(id)          → BookDetailScreen(BookDetailViewModel)
            │                                    .collection(preset)→ PresetCollectionScreen (author/series/tag)
            │                                    .shelf(summary)    → ShelfBooksScreen (regular) | MagicShelfScreen
            ├─ Recently Added: RecentlyAddedView(RecentlyAddedViewModel, RecentlyAddedVisits)
            ├─ Shelves: ShelvesView
            └─ Settings
```

- **`LibraryViewModel`** (`Features/Library`): layout, sort, direction (persisted through `BrowsingPreferences` when `persistsSort`), `searchText` debounced by `Debouncer` into the applied search, `FilterSelection` (facet values, read, archived → chips), a base `BookFilter` that user filters never remove (shelf id, explicit ids, preset), and the resulting `query`, which it pushes into its `BookCollectionModel`.
- **`BookCollectionModel`** (`Features/Books`): observes `observeBookIDs(matching:)` for the current query, keeps `ids`, and loads rows by id in pages of 60 (`willShow(id)` from each cell's `onAppear` loads that page and its neighbours; at most 6 pages stay resident, least recently used evicted). Store changes reload the resident pages. `generation` changes with the query and resets the scroll position.
- **`BookCollectionView`** (the reusable list/grid): `List` of `BookListRow` or `LazyVGrid` of `BookGridCell`, both keyed by book id and wrapped in `NavigationLink(value: BrowseRoute.book(id))`, with a header slot. A cell whose row is not loaded yet shows a redacted placeholder of the same size.
- **Covers** (`Covers.swift`): `CoverLoader` (client + Nuke `ImagePipeline`) in the environment (`\.coverLoader`, set by `MainTabView`); `BookCoverView` sizes a 2:3 frame, asks for the fitting resolution, and falls back to `CoverPlaceholder`.
- **`BookDetailViewModel`**: follows `observeBookDetail`, caches the rendered description (`DescriptionRenderer`), loads the series strip, runs `refresh()` (details + identifiers through `BookDetailActions`) and the download state machine. `BookDetailScreen` is a `ScrollView` of `DetailCard`s; `BookActionBar` holds the actions (Download only in Phase 2).
- **`RecentlyAddedViewModel`** + `MetadataGap` (which gaps a book has) + `RecentlyAddedVisits` (last visit, "new" markers, tab badge).
- **`MagicShelfModel`**: loading / loaded(ids) / failed; the loaded ids become a `bookIDs` base filter on a normal `CollectionScreen`.
- Preferences: `BrowsingPreferences` (standard `UserDefaults`; a separate suite in synthetic mode).

### Adding selection mode (bulk edit, Phase 3+)

1. Add `var selection: Set<Int>` and `var isSelecting: Bool` to `BookCollectionModel` (ids, so selection survives paging and eviction; select-all is `Set(ids)` with no row loading).
2. In `BookCollectionView`, when `isSelecting`: the list uses `List(selection:)` with the ids as tags (native checkmarks and two-finger pan selection); the grid wraps each cell in a `Button` that toggles the id and overlays a checkmark instead of the `NavigationLink`. Give the cells an `isSelected` accessibility trait.
3. In `CollectionContent`, add a Select/Done toolbar button and, while selecting, a bottom toolbar with the bulk actions and "N selected". Actions take `selection` and go through `SyncEngine` write-throughs; the observed ids update the screen.
4. Clear the selection when the query changes, or intersect it with the new `ids` to keep what is still visible.

## Sync design in one paragraph

Full sync stamps every listed book with a new *generation*; deletion runs only after a complete pass that saw at least the server's total, and an interrupted pass resumes from its saved offset minus an overlap. Each book stores a *listing fingerprint* (`listingHash`); `bookEnrichment.detailsListingHash` records which fingerprint the `/ajax/book` details belong to, so details are fetched only when missing, stale (fingerprint changed) or older than 30 days. The OPDS pass (formats, sizes, pubdate) runs on every full sync because it is cheap. Results commit in batches, so enrichment is incremental across launches. Quick sync reads the newest pages until it meets a stored id.

## How to…

**Add a route.** In `CWAClient.swift` (or a new `CWAClient+Area.swift`), build an `HTTPRequest` and call `session.send`. Writes: `method: .post`, a `.form`/`.json`/`.multipart` body; CSRF, re-login and CSRF retry are automatic. Put parsing in `Parsing/`, add a fixture under `Fixtures/cwa-4.0.8/`, unit-test the parser, and add a read-only check to the contract suite if safe. Check `API_NOTES.md` for each route's quirks (e.g. some JSON errors come with status 200).

**Add a query.** Add a `static func name(_ db: Database, …)` in `LibraryStore+Queries.swift`, a public wrapper calling `writer.read`, and an `observe…` wrapper in `LibraryStore+Observation.swift`. Schema changes go in a new `registerMigration` in `Schema.swift` (never edit `v1`). Test with `LibraryStore.inMemory()` and the `Sample` library in `LibraryStoreTests`.

**Add a screen.** Create `App/Features/<Area>/<Name>View.swift` (+ `<Name>ViewModel.swift`, `@MainActor @Observable`). Read `AppModel` from `@Environment(AppModel.self)`; follow store streams with `LiveQuery` inside `.task`. Push it with a new `BrowseRoute` case handled in `browseDestinations()`. Give testable elements `accessibilityIdentifier`s. A screen that lists books should be a `CollectionScreen` with a base filter, not a new list.

**Add a book action.** Add a closure to `BookDetailActions` (and its `.live`), a state to `BookDetailViewModel`, and a button to `BookActionBar`. Unit-test the view model with closure stubs.

**Stress-test.** Launch a DEBUG build with `-ColophonSyntheticBooks 5000` (e.g. scheme arguments, or `LargeLibraryScrollTests`).

## Conventions

- Swift 6 language mode everywhere; no `@preconcurrency`/blanket suppression. `@unchecked Sendable` is used only for lock-protected classes (stores, test stubs) and `ParsedPage`.
- Logging via `os.Logger`, subsystem `com.jackabee.colophon`.
- No force unwraps on server data; parsers return typed errors.
- Tests use Swift Testing (`import Testing`); UI tests use XCTest.
