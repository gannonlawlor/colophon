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
                            search, filters), BookDetail, RecentlyAdded, Shelves, Editing (Phase 3),
                            MetadataFetch, Attention, Bulk, SendTo, Uploads (Phase 4),
                            Connectivity, Offline, CustomColumns, Admin, Wishlist, Navigation,
                            SystemIntegration (Phase 5)
  Features/Diagnostics      redacted diagnostics export, MetricKit crash/hang report store
  Features/Onboarding       first-run introduction, why a feature is unavailable (FeatureAvailability)
  Support/                  AppConfiguration (Info.plist ids, launch flags), AccountStore (Keychain),
                            LiveQuery (observation → @Observable), BrowsingPreferences, Debouncer
AppTests/                   Swift Testing, hosted in the app; FakeServerTransport imitates CWA;
                            Support/TestSupport.swift (ManualSleeper, waitUntil, freshDefaults)
AppUITests/                 XCUITests (scheme ColophonUITests) against the local test server: tours,
                            sign-in smoke, offline launch, custom columns, admin, scan → wishlist,
                            IPadTourTests (run with SIMULATOR="iPad Pro 13-inch (M5)"); 5,000-book
                            scroll measurement (synthetic)
Packages/CWAClient          HTTP, auth, CSRF, routes, parsers. No UI, no persistence. Depends on SwiftSoup.
  Tests/CWAClientTests            fixture + stub-transport unit tests
  Tests/CWAClientContractTests    opt-in live tests (scripts/test-contract.sh)
Packages/LibraryStore       two products:
  LibraryStore              GRDB schema, writes, queries, observation. No networking.
  LibrarySync               SyncEngine: CWAClient → LibraryStore. Depends on both.
Packages/UploadKit          upload inbox (App Group files), background URLSession uploader, multipart
                            file writer, MinimalEPUB (test books). Depends on CWAClient; no GRDB.
  Tests/UploadKitContractTests    opt-in live upload test (run by scripts/test-contract.sh)
ShareUpload/                share extension "Add to Colophon" (com.jackabee.colophon.ShareUpload),
                            embedded in the app; uses UploadKit, the shared Keychain and App Group
Widgets/                    WidgetKit extension (com.jackabee.colophon.Widgets): Recently Added widget;
                            reads only the App Group snapshot (no network, no GRDB)
Shared/                     sources compiled into both the app and Widgets (RecentlyAddedSnapshot)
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
- Capabilities (`Models/ServerCapabilities.swift`, `CWAClient+Capabilities.swift`): `ServerCapabilities` (Codable; `nil` = unknown = 4.0.8 behaviour), `probeCapabilities(version:permissions:sampleBookUUID:)` (read-only GETs, API_NOTES §14), `client.capabilities` (held by the session's `ServerCapabilityBox`, so every copy of the client agrees). Routes that follow them: `supportsFeeds`, `supportsDetailsRoute`, `shelves()` (magic index), `snapshot` (details source). `WriteAccessPolicy` / `WriteAccessGrant`: which versions may be written to.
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
- Editing (`BookEditor.swift`, `BookEditor+State.swift`, `EditingRemote.swift`): `BookEditor(remote:store:)` with `load`, `save`, `replaceCover`, `set(_:to:bookID:)`; `ShelfEditor` (add/remove/create/rename/delete); `EditableField`, `FieldSaveState`, `SaveReport`, `KnownNames`. See "Editing" below.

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
- **`RecentlyAddedViewModel`** + `MetadataGap` (which gaps a book has) + `RecentlyAddedVisits` (last visit, "new" markers, the badge: on the Recently Added row in the Library's Filters on iPhone, on the sidebar row on iPad; the root view owns it and puts it in the environment).
- **`MagicShelfModel`**: loading / loaded(ids) / failed; the loaded ids become a `bookIDs` base filter on a normal `CollectionScreen`.
- Preferences: `BrowsingPreferences` (standard `UserDefaults`; a separate suite in synthetic mode).

### Adding selection mode (bulk edit, Phase 3+)

Implemented in Phase 4 as `BookSelection` (see "Differentiators" below); the original plan is kept for reference.

1. Add `var selection: Set<Int>` and `var isSelecting: Bool` to `BookCollectionModel` (ids, so selection survives paging and eviction; select-all is `Set(ids)` with no row loading).
2. In `BookCollectionView`, when `isSelecting`: the list uses `List(selection:)` with the ids as tags (native checkmarks and two-finger pan selection); the grid wraps each cell in a `Button` that toggles the id and overlays a checkmark instead of the `NavigationLink`. Give the cells an `isSelected` accessibility trait.
3. In `CollectionContent`, add a Select/Done toolbar button and, while selecting, a bottom toolbar with the bulk actions and "N selected". Actions take `selection` and go through `SyncEngine` write-throughs; the observed ids update the screen.
4. Clear the selection when the query changes, or intersect it with the new `ids` to keep what is still visible.

## Editing (Phase 3)

```
MetadataEditorView ─ MetadataEditorViewModel ─ MetadataEditorService (.live) ─┐
CoverEditorView    ─ CoverEditorModel (CoverImageProcessor) ─────────────────┤
Row/detail actions ─ LibraryActions (optimistic, undo) ─ LibraryActionPerformer┤
                                                                              ▼
                     BookEditor / ShelfEditor (LibrarySync) ── EditingRemote (CWAClient conforms)
                                                                              │ write-through
                                                                              ▼
                                                                        LibraryStore
```

**Save pipeline** (`BookEditor.save(bookID:base:edited:progress:)`, `LibrarySync/BookEditor.swift`):

1. `EditableField.changes(from: base, to: edited)` lists the fields to save, in `EditableField` order: title, authors, series, series index, tags, publisher, languages, rating, comments, then pubdate and identifiers (the only full-form fields).
2. A fresh `BookSnapshot` (listing row, `/ajax/book` details, the edit form when needed).
3. Per field: **conflict check** (the server value still equals `base`), then `validate` (required values, `&` in authors, commas in tags, names that the server's case-insensitive match would rename, description sanitiser hazards, identifier rules). Failures mark the field `.failed(message)` and skip it.
4. Single-field writes through `EditingRemote.editField` (`route(for:)` maps the value; a new series carries its index). Errors are recorded, never retried; a 500 is left for the re-read to judge.
5. Pubdate/identifiers: `postFullForm` → `FullFormProtector.plan` from a form fetched just now → `submitEditForm` → re-read → `FullFormProtector.reconcile` → single-field repairs → re-read → any remaining difference reported.
6. A final snapshot decides each attempted field (`EditableField.isEqual`), so "500 but saved" ends `.saved` and "200 but ignored" ends `.failed`.
7. Fields not attempted that changed are returned as `unexpectedChanges` (sorts and the series index are ignored when their parent field was saved).
8. `writeThrough(final)` updates the listing row, details (with the new `lastModified`) and identifiers in the store; screens follow the store.

`replaceCover` reuses step 5 with a cover change, checks that the book has a cover with a new modification time, and writes through; the app then drops every cached resolution (`AppModel.invalidateCovers`). `set(_:to:bookID:)` (read/archive) reads the state, sends a change only when it differs (toggle routes, or the value routes when `capabilities.toggleRoutes == false`) and verifies. `WriteSelfCheck` (LibrarySync) is the check before editing an untested version: one book's series number up by one, verify, restore the form's exact text, verify the book is as before.

**4.0.8 quirks, both ways.** `FakeEditingServer.Quirks` has a switch per 4.0.8 bug (`.cwa408`, `.fixed`); `ServerQuirkTests` runs the pipeline against both. Read/archive, the first description (always through the form, which commits on both), half stars (form shown truncated or exact) and author sort (repaired only when it changed) are decided by what the re-read shows. Comma tags stay refused on every server. `ShelfEditor` adds/removes and verifies membership from the OPDS shelf feed, and creates/renames/deletes from the shelf form.

**Full-form protector** (`CWAClient/Editing/FullFormProtector.swift`). The edit form re-saves every field, and the server mangles some on the way (API_NOTES §5.2). `plan(form:current:change:knownAuthors:)`:

- refuses (typed `FullFormRefusal` with a user-facing explanation) for comma tags, description hazards, author names that would rename another author, a form missing a field whose omission resets data (`requiredFields`), and a form whose rating or description disagrees with the snapshot (the book changed underneath);
- builds the post from the form's fields in order, each exactly as presented except the change, with the true half-star rating from `/ajax/book`, without `csrf_token` (sent as a header) and `detail_view`;
- returns the `expected` metadata. `reconcile(expected:observed:)` turns differences into `FieldRepair`s (title, sorts, authors, series, index, tags, publisher, languages, comments, rating, custom columns; ordered so a parent field comes before its sort/index) and unrepairable `MetadataDiscrepancy`s (pubdate, identifiers, comma tags, `&` authors).

Fixture tests (`CWAClientTests/EditingTests.swift`) cover a comma-tag book (refused) and a half-star book (no-op post sends "3.5"); the contract suite proves a no-op post leaves every tracked field identical.

**App side.** `MetadataEditorViewModel` holds `base`, `draft`, per-field `fieldStates`, the description in markup or HTML (`DescriptionMarkup` converts only when the round trip is exact), autocomplete (`NameMatching.suggestions`, `nearDuplicates`) and `save()` (adopts the final snapshot, keeps failed fields' edits). `LibraryActions` applies read/archive/shelf changes optimistically (`LibraryStore.setBookState`, `addBook(_:toShelf:)`), calls the performer, rolls back with a message on failure and offers Undo in a `Toast`. `.bookRowActions(item)` adds swipes, context menu and accessibility actions to any book row; `.libraryActionPresentation(actions)` on the tab view shows the toast and the shelf picker.

## Differentiators (Phase 4)

**Fetch metadata.** `CWAClient+Metadata.swift` lists providers and searches one provider per request. `LibrarySync/ProviderMetadata.swift` normalises results against the library (names, languages, covers, ISBNs, ratings, descriptions) and ranks them; `ProposalComparison` turns a chosen result into per-field items with defaults and availability (asking `FullFormProtector` whether a full-form field could be saved). App: `MetadataSearchModel` (query, provider chips, results), `ProposalComparisonModel` + `ProposalComparisonView` (cards, switches, Apply and Review / Apply and Save), `MetadataFetchService` (`.live`, stubbed in UI tests by `COLOPHON_UITEST_METADATA`). Saving is `BookEditor.save` from a fresh base, then `replaceCover(.url)`.

**Needs attention.** Rules are SQL over the local index in `LibraryStore/Attention.swift` (`AttentionRule`, counts, ids, a "not loaded yet" count for rules that depend on enrichment) with dismissals in table `attentionDismissal` (schema v2). App: `AttentionPreferences` / `AttentionSettings` (enabled rules, per device; `AttentionRules.swift`), `NeedsAttentionView` (rule list, rule screen built on `CollectionScreen`), `AttentionFixFlow` (queue, skip, dismiss; the live query decides what is still open). `EditingPresenter` is shared by book detail and the fix flow to present the editor, Fetch Metadata and cover sheets.

**Bulk jobs.**

```
BookSelection (ids) ─ BulkActionBar ─ confirmation ─ BulkJobCenter.start(action, ids)
                                                         │ BulkJobRunner (LibrarySync/BulkJob.swift)
                                                         │   bounded concurrency, per-book outcome,
                                                         │   cancel, journal after every book
                                                         ▼
          operations: BookEditor.save / BookEditor.set / ShelfEditor.add|remove / send to e-reader
```

`BulkAction` gives each action's title and concurrency; `BulkOutcome` is succeeded / unchanged / refused(reason) / failed(message); `BulkJobRecord` is a job and its results. `BulkJobJournal` writes each job as JSON in the App Group (`BulkJobs/`), so the next launch reports unseen or interrupted jobs and can resume the books not done. `BulkJobCenter` (`@Observable`, on `AppModel`) owns the running job, the sheet and the background task.

**Send To.** `CWAClient+Send.swift` (book page options, profile, `/send`, `/ajax/emailstat`). `LibrarySync/SendTo.swift`: `SendFormatPolicy` (format order for sharing and e-reader), refusals, `SendRecord`, `SendHistoryStore` (App Group JSON, newest 50), `EmailTaskFollower` (matches server e-mail tasks to sends). App: `SendCenter` (`@Observable`, on `AppModel`: settings from `/me`, SMTP state learned from refusals, Kobo shelves, history, task polling) and `SendToSheet` + `SendToModel` (destinations, availability reasons, downloads and the share sheet). Entry points: `LibraryActions.sendBookID` (rows), book detail, the bulk menu (`BulkAction.sendToEReader`).

**Uploads.**

```
App: AddBooksSheet / detail Add Format ─┐               Share extension (ShareUpload)
                                        ▼                         │
                         UploadInbox (App Group: Colophon/Uploads/<id>.json + file + body)
                                        │ UploadStarter: fresh CSRF, MultipartFileWriter → body file
                                        ▼
               BackgroundUploader (background URLSession per process:
               com.jackabee.colophon.upload.app / .upload.extension, shared container)
                                        │ delegate writes the answer into the item
                                        ▼
       UploadCenter (app): reload, quick sync, match new book ids (> knownMaxBookID) → "In your library"
```

`UploadSessions` (main-actor singleton) recreates both sessions on demand; `AppDelegate.handleEventsForBackgroundURLSession` hands the completion handler to the matching uploader. The extension never opens the GRDB store; it signs in through the shared Keychain account and App Group cookie storage, stages, starts and leaves. The app reads the inbox on foreground and finishes the bookkeeping.

## Phase 5

**Navigation.** `AppNavigator` (`Features/Navigation`, on `AppModel`) is the one source of truth for where the user is:

- `destination` is one of home, library, search, recentlyAdded, attention, shelves, shelf(id), wishlist, uploads, admin or settings.
- `pendingBook` is a book to push.
- `requestID` changes with every open.

`AdaptiveRootView` chooses `SidebarRootView` (regular width: `NavigationSplitView`, one `NavigationStack` in the detail column, keyed by the place; Home is its first row) or `MainTabView` (compact: four fixed tabs, `AppNavigator.Tab` in tab bar order: Home, Library, Search, Settings). `HomeView` (`Features/Home`) is rows that scroll sideways: `ContinueReadingSection`, Recently Added, recent series, the shelves and one row for each of the most used tags, all but the first and the shelves from one store read (`LibraryStore.observeHomeOverview(seed:)`, `LibraryStore+Home.swift`; the seed is the local day, so each tag's pick of books changes daily). `LibraryView` is the whole collection, `SearchView` the Search tab; both, and every pushed collection, are a `CollectionScreen` with a `CollectionRole` (`.library`, `.search`, `.collection`). The role decides the search field (the Library has none with tabs; on iPad, which has no Search place in the sidebar, it keeps its own) and Add Books (Library only). The top bar holds one item: the "…" menu (`library.more`: Select, Add Books, Filters, Grid/List, Sort By with the direction one level down), or Cancel while selecting. An active search field replaces the navigation bar, so Sort, Filters and Select are repeated in the header then. Search is an ordinary `Tab`, not `Tab(role: .search)`: on iOS 27 the search role is always drawn last in the bar, after Settings. `AppNavigator.searchActivations` counts the times Search is chosen by its tab bar button or a link (not by a swipe); `CollectionContent` presents the search field on each, so one tap is enough to type. Library and Settings take `embedsStack` so they can live in either root; the other places (Home, Recently Added, Shelves, the Wishlist, …) are plain content and get their stack from whoever shows them. `.pendingBook()` pushes a pending book in the sidebar's detail stack (`.pendingBook(.settings)` on the Settings tab). Each of the Home, Library and Search tabs is a `TabStack`, which owns a `NavigationPath` and follows the navigator once per request: what the navigator asks of the tab (Recently Added, the shelves or a shelf on Home; a pending book) becomes `BrowseRoute` values on the path, like the links inside it. They must not be pushed with `navigationDestination(item:)`: a value link tapped inside such a place lands under it. Settings uses `.pushesPlaces([...])` (item-driven) for Needs Attention, the Wishlist, Uploads and administration. `DeepLink` parses and builds `colophon://` URLs (including `colophon://home` and `colophon://search`) and opens them through the navigator. Spotlight, the widget and intents all end in `navigator.open(_:)` / `openBook(_:)`. Book drags use `BookDragItem` (`Transferable`, exported type `com.jackabee.colophon.book`).

**Swiping between tabs.** `.tabSwipe` on the `TabView` (`TabSwipeInstaller` and `TabSwipePhysics` in `TabStack.swift`) puts one interactive `UIPanGestureRecognizer` on the view of the controller hosting the tabs. It is UIKit because it has to give way to things a SwiftUI gesture cannot see and directly drives the adjacent tab's live view 1:1 with the finger underneath the floating tab bar. It begins only when the movement is sideways, the touch is inside the tab bar controller on the first screen of the tab's stack (a pushed screen keeps the back swipe), the tab bar is showing (not while selecting books) and the touch is not on a control, a bar, an active search or a sideways-scrolling view (Home's rows scroll themselves; a swipe on a section title or between rows changes the tab). `canSwipe` (from `AppNavigator.canSelectAdjacentTab`) makes the first and last tab rubber-band. It requires a list row's swipe-action recogniser to fail first, so rows keep their swipe actions and the tab changes only where a row has none for that direction. It recognises together with everything else, because SwiftUI's own recogniser has already begun for the button under the finger (a grid cell); when the swipe begins it cancels that press and any vertical scroll underneath so the list stays still while sliding sideways. During the drag it lazily stages only the adjacent tab's view controller (`TabSwipePhysics.adjacentTabController`, supporting iOS 18+ `UITab` and `viewControllers`) inside the tab container with a soft edge shadow, supports mid-drag direction reversal and asymptotic rubber-band resistance at the first/last tab, and finishes with a velocity-matched spring (`UIViewPropertyAnimator`). On commit it holds the finished frame with a 1-frame snapshot cover while restoring its temporary staging so `UITabBarController` runs a clean native tab switch via `AppNavigator.selectAdjacentTab(±1)` with zero flash. Grid cells have no swipe actions (`bookRowActions(_:swipes: false)`); their actions are in the context menu.

**Offline.** `ReachabilityMachine` (pure state machine: available / checking / unavailable(device offline or server unreachable), with probe backoff) and `ServerReachability` (`@Observable`, on `AppModel`; wraps the transport so requests fail fast while unavailable, probes `/health`, never logs in). `AppModel.writeBlockReason` is the one place write controls ask whether they may write: the reachability reason, else the version gate (`versionWriteBlockReason`: `WriteAccessPolicy` over the server's version, or the probed version before it is read, and the profile's `WriteAccessGrant`). `writeBlockSymbol` picks the offline or lock symbol. Bulk jobs (`writeBlockReason`), uploads (`mayUpload`) and Kobo position pushes (`ReadingCenter.mayWrite`) check the version gate themselves; downloads follow reachability only. Settings → Editing (`EditingAccessSection`: turn editing on through `WriteSelfCheckSheet` → `AppModel.turnOnEditing`, turn it off, `ServerFeaturesView`). `BulkJobCenter` waits at a gate and `UploadCenter` holds uploads until it clears. `ServerUnavailableBanner` (`.serverStatusBanner()` on tab roots: a modifier that stacks the banner above the content; as a top safe-area inset it made iOS 27 blur the large title away). `OfflineCoverStore` / `OfflineCovers` pre-cache list thumbnails; `OfflineSettingsSection` controls them.

**Custom columns.** `CWAClient/Editing/CustomColumnRules.swift` converts between the listing, editor and route formats and validates (the route accepts anything). The edit-form parser reads definitions. `LibraryStore+CustomColumns.swift` stores definitions (schema v3), values and counts, and filters. `BookEditor` saves columns in the same pipeline as fields (`CustomColumnEditorTests`). App: `CustomColumnDisplay` (detail formatting) and `CustomColumnSections` (editor controls per kind).

**Admin.** `CWAClient+Admin.swift` covers duplicates (status, page parser, scan, dismiss/undismiss, preview), refresh, task status and job status. **It deliberately has no execute-resolution call.** App: `AdminModel` + `AdminView` + `DuplicatesView`, made by `AppModel.makeAdminModel()` only for admin accounts.

**Wishlist.** `LibraryStore/ISBN.swift` (validation, ISBN-10/13, forms used for matching). `LibraryStore+Wishlist.swift`: table `wishlistItem` (schema v4), add/list/observe/delete, library matching (`libraryBooks(isbn:)`, `libraryBooks(title:authors:)`, `libraryMatch`) and `updateWishlistAcquisitions` (called from `AppModel.finishSync`). `eraseAll(keepingWishlist:)` keeps it across sign-out. App: `ISBNLookupService` / `ISBNLookupModel` (library check, parallel provider search), `ISBNScanSheet` (VisionKit `BarcodeScanner`, manual entry, result), `WishlistView`. Phase 6 plugs in through `WishlistExtensionPoint.swift`.

**System integration.**

```
AppModel.finishSync ─ updateSystemIntegration()
   ├─ WidgetSnapshotWriter → App Group Colophon/Widget/recently-added.json + cover-<id>-<modified>.jpg
   │                          → WidgetCenter.reloadTimelines (only when changed)
   │                               Widgets/RecentlyAddedWidget reads it (Shared/RecentlyAddedSnapshot)
   └─ SpotlightIndexer → CSSearchableIndex (domain com.jackabee.colophon.books, fingerprint-gated)
ColophonApp .onOpenURL / .onContinueUserActivity ─ AppModel.open(url) / continueSpotlight → AppNavigator
App Intents (ColophonIntents.swift) ─ IntentContext.model (set at launch) → BookEditor / ShelfEditor /
   SendCenter / UploadCenter, the same verified pipelines as the UI
```

`AppModel.clearSystemIntegration()` (sign-out) writes a signed-out snapshot, deletes the Spotlight domain and resets navigation.

## Connection model (Phase 7)

- **Profile.** The stored account (`StoredAccount`, one Keychain item) is a profile. It holds an ordered list of `ServerAddress` values (URL, label, the headers for that address), the credentials, the ids of the addresses that were checked to lead to this library, a fixed `cacheHost` that cover caches and offline thumbnails are filed under, the probed `capabilities` (`AppModel.probeCapabilitiesIfNeeded`, after the first sync and when the version changes) and `writeAccess` (editing turned on for one untested version). The share extension refuses uploads while `versionWriteBlockReason` is set. Items from earlier phases (one `serverURL` plus `customHeaders`) decode as a profile with one checked address and keep their cache host. The legacy keys are still written.
- **Endpoint.** `CWASession` reads its configuration from a `ServerEndpoint`, a thread-safe box. Each request reads it once, so an exchange never mixes two addresses. A switch drops the CSRF token. Cookies are kept per host, and a login clears only its own host's cookies. A switch to an address without a session there therefore ends in the A6 path: one shared silent login, reads retried and writes never replayed. Covers, downloads, uploads (in-process and the background session's request), App Intents and the widget snapshot all go through the client, so they follow the endpoint. The share extension starts with the address the app used last (`ActiveAddressRecord` in the App Group).
- **Choosing.** `AddressFailover` (CWAClient, pure) is the state machine. The app runs it in `ConnectionCoordinator`.
  - Probes: every address gets an unauthenticated `GET /health` in parallel (`AddressProbe`, 4 s).
  - Choice: the first address in the user's order that answers as CWA is used.
  - Checks: an address that has not been checked is first compared with the local library (`SameServerCheck`): same version, and the books the app knows have the same uuids. An address leading to another library is never used.
  - Triggers: launch, before the first sync; every network path change (`ServerReachability.onPathChange`); and the reachability probe. With several addresses, that probe is a failover round, so any request that fails at the network level leads to a new choice.
- **Settings** shows the active address. When it is not the first, a branch symbol and a note say so.
- **Sign-in method (B3).** `StoredAccount.signIn` is `.password`, `.browser` (web page) or `.headers`. It decides the session's `BasicAuthPolicy` (credentials / none / headers only) and whether the session has a credential provider at all: only a password profile can sign in silently. A web-page sign-in (`BrowserSignInModel`) runs in a non-persistent `WKWebView` with the app's User-Agent, recognises CWA's account link, copies the host's cookies into the shared cookie storage (`CWASession.adoptCookies`, `HTTPTransport.addCookies`) and keeps them only if the app's own `/me` is signed in. The Keychain item keeps a copy for cookies the storage drops at exit (restored at launch before the first request, and by the share extension). A lost session on a web-page profile sets `AppModel.needsWebSignIn`; MainTabView shows the sign-in sheet seeded with the app's remaining cookies. Without HTTP Basic, `LibraryRemote.supportsFeeds` is false: the sync skips the OPDS pass and its details pass reads `/book/<id>` pages, and shelves come from HTML (`ShelfPageParser`, `BookPageParser`).
- **TLS (B4).** `URLSessionTransport(trust:)` answers server-trust challenges with `CertificateTrustStore`: system-trusted → default handling; untrusted but pinned for `host:port` → accepted; otherwise the system's failure is turned into `CWAError.untrustedCertificate` / `.certificateChanged`, which `AddressProbe` reports and Test Address turns into "Trust This Certificate". The same store (`CertificatePins.shared`, App Group defaults) answers the background upload session, the share extension and the web sign-in sheet. Pins exist only for the stored profile's addresses (`CertificateTrustStore.forgetAll(except:)`): sign-out forgets all of them, `updateAddresses` and `completeConnection` drop pins of addresses not in the profile, and a launch without a profile drops pins of an abandoned sign-in. Trust on first use is unchanged: a forgotten address shows its certificate and asks again; a kept pin still refuses a changed certificate.
- **Provider images.** The only loads from a host other than the user's server are metadata-provider cover previews and a typed cover address, all through `ProviderImageFetcher` (`App/Features/ProviderImages/ProviderImageGate.swift`: its own ephemeral, cookie-less session and Nuke cache), which refuses a request unless Settings → Privacy → "Load Cover Previews from Providers" (`privacy.loadProviderCoverPreviews`, off by default) is on or the user approved that one image (Load Preview). Views use `ProviderCoverImage`; `scripts/check-network-call-sites.py` (in `make test`) fails on any unreviewed `AsyncImage`, `URLSession`, web view or `Data(contentsOf:)` call site. Sign-out and Clear Caches empty its cache. The diagnostics export carries the switch as `features.providerCoverPreviews`. `ServerAddress.plainHTTPAcknowledged` gates plain HTTP to another machine; the coordinator never probes an address without it.

## Reader and Kobo position sync (Phases R1–R2)

Design and protocol facts: `docs/READER_PLAN.md`; routes: `API_NOTES.md` §8.3.

- **CWAClient** (`CWAClient+Kobo.swift`, `Models/KoboReadingState.swift`): `koboAuthToken()` (session; `/me` → "Create/View" page, never regenerates), `koboReadingState(token:bookUUID:)` and `updateKoboReadingState(token:update:)` (`/kobo/<token>/v1/library/<uuid>/state`, no cookies, no re-login replay). `KoboSyncError` `.invalidToken` / `.syncDisabled` / `.bookNotFound`. `KoboStateUpdate.jsonBody` always carries the keys CWA requires.
- **LibraryStore** schema v5 (`LibraryStore+Reading.swift`): `downloadedBook` (file per book) and `readingProgress` (Readium locator JSON, Kobo `Source` + span id, percentages, status, `needsPush`, `lastOpenedAt`). Both cascade with the book. `observeReadingOverview()` feeds progress bars, Continue Reading and download state.
- **App** (`App/Features/Reader/`):
  - `ReadingCenter` (`AppModel.reading`, MainActor): downloads (KEPUB → EPUB → PDF, 404 moves to the next format) into `BookFileStore` (`Application Support/Colophon/Books/<id>/`, excluded from backup); presents the reader (`presented`, a full-screen cover on the root view); the Kobo token (Keychain, in `StoredAccount.koboToken`, or pasted in Settings); `savePosition` → store → throttled push (one `PUT` per book per 20 s, flushed on close, background, foreground and server recovery); `serverState(uuid:)` (one `GET` when a book opens). `ReadingService` is the seam tests fake.
  - `ReaderModel` (per open book): opens with Readium (`AssetRetriever` + `PublicationOpener`), builds `EPUBNavigatorViewController` / `PDFNavigatorViewController`, decides the start position with `KoboPosition.decide` (stay / jump with "Go Back" / offer with "Go There"), and records positions: for KEPUB, `KoboSpanBridge` JavaScript picks the Kobo span at the top of the page (keeping the span received from the Kobo while it is still visible, so positions do not drift between devices).
  - `ReaderScreen` (controls in the style of Apple Books: a round close button and the title above the page, a thin position bar and one round menu button below it for Contents, Themes & Settings and the Kobo sync; no bars), `ReaderChromeMetrics.contentInset` (given to Readium through `navigatorContentInset`, so a reflowable EPUB's text stays clear of the controls; PDFs and fixed-layout books return `nil` and stay full-page), `ReaderPreferences` (per device), `ReadingSettingsSection`, `ReadingProgressBar`; Home's `ContinueReadingSection`; Book Detail's `ReadControl`.
- **Guided View** (`App/Features/Reader/GuidedView/`, plan and measurements: `docs/GUIDED_VIEW_PLAN.md`): one comic panel at a time, in our own view over the navigator (Readium has no public zoom control).
  - `Packages/PanelKit`: `PanelDetector` finds the panels of a page image, or answers "show it whole". Raise `PanelDetector.version` when results change. `panelbench` scores it.
  - `ComicPagePreparer` decodes a page (at most 3600 px) and detects off the main actor; `PanelCache` keeps the results in `panels.json` beside `book.cbz`.
  - `GuidedViewModel`: the current page, its steps and the neighbours ready in memory. `GuidedComicView`: the camera, gestures, keys and VoiceOver.
  - While it is on, `ReaderModel.guided` is the source of the position and the navigator only follows. The panel is saved in the locator's `otherLocations["colophonPanel"]`; a panel move on the same page is not sent to the Kobo, and the last page counts as finished at its last panel.
- Readium's types are not `Sendable`: the reader files use `@preconcurrency import` for the three Readium modules (only there).
- **Book content never reaches the network** (`ReaderContentPolicy`). Readium 3.11.1 builds the EPUB web view's `WKWebViewConfiguration` inside `EPUBSpreadView` (no content rule lists, no app navigation delegate), so the policy works on the book instead: `PublicationOpener.open(onCreatePublication: ReaderContentPolicy.transform)` maps every HTML resource of the container to carry a Content-Security-Policy `<meta>` as the first element of its head (resources only from `readium:`/`data:`/`blob:`, `script-src 'none'` for the book's own scripts, no form targets, no `<base>` elsewhere) and removes `<meta http-equiv="refresh">` and `dns-prefetch`/`preconnect`/`prefetch`/`prerender` links. Readium's own scripts are `WKUserScript`s and `evaluateJavaScript` calls, which a page's policy does not govern. Readium cancels link-activated navigations and hands external links to `presentExternalURL` → `ReaderContentPolicy.open` (http, https, mailto only; Safari/Mail, after the tap); PDF link annotations take the same path. Readium gets `NoNetworkHTTPClient`. Measured by `ReaderRemoteContentTests` (UI, no server): `-ColophonReaderAllowsRemoteContent YES` (Debug) turns the policy off for the baseline; `COLOPHON_UITEST_READER_BOOK=<base64>` + `COLOPHON_UITEST_READER_FORMAT` open a test book in the synthetic library. Not covered: SVG spine documents (a CSP `<meta>` does not apply to SVG), which no test book has.

## Onboarding and unavailable features

Signed out, `SignedOutView` shows `IntroductionView` once (flag `onboarding.introductionSeen` in the app's preferences), then `ConnectionView`; Settings → About → Introduction shows it again. The connection form adds `AddressHint` (a hint only when the typed address suggests a mistake) and the "Which Address?" sheet; `ServerSupport` holds the support-range wording.

A feature hidden because of the account's permissions, the server's capabilities or a server setting gets its reason from `FeatureAvailability.of` (pure, unit-tested against the gates `mayEditBooks` and `showsAdmin`). Views show it with `FeatureUnavailableNote` (one footnote with a "Why?" that opens `AccountFeaturesView`), and Settings → Account → Permissions lists every feature. Temporary blocks (offline, an untested version) stay with `writeBlockReason`. When adding a permission- or capability-gated control, add its case to `AccountFeature` and show the note where it would have been.

Debug launch switches for UI tests without a server: `COLOPHON_UITEST_SIGNED_OUT=1` (signed out on throwaway in-memory state, introduction unseen), `-ColophonColorScheme dark`, `-ColophonAccessibilityText YES`.

## Diagnostics

Settings → Diagnostics (`DiagnosticsSettingsSection`, below Sign-In) exports one JSON file for a support request and shows the stored crash and hang reports. Nothing leaves the device unless the user shares the file.

```
DiagnosticsExporter.snapshot(of: AppModel)   reads models through their public surface → DiagnosticsSnapshot
   (holds secrets: account, tokens; never written)   + OSLogStore (this process, last hour) + CrashReportStore
        ▼
DiagnosticsReportBuilder.build (pure)        DiagnosticsRedactor seeded with the account's hosts, secrets and the
        ▼                                    library's titles, authors and series → DiagnosticsReport (Encodable)
encoded() → tmp/Diagnostics/<uuid>/Colophon-Diagnostics-<date>.json → DiagnosticsExportSheet (preview of the exact
                                                                        text) → ShareLink; folder deleted on close
```

- **Redaction by construction.** `DiagnosticsReport` holds runtime text only as `Scrubbed`, whose initialiser is private to `DiagnosticsRedactor.swift`; everything else is counts, flags, dates and fixed vocabularies (roles, scheme, sign-in method, bulk action kind). There is no field for a username, password, token, cookie, header name or value, address label, title or author. The redactor (pure, `DiagnosticsTests`) replaces known secrets, known library phrases (`PhraseMatcher`, a word trie, so 5,000 titles cost one pass per text), e-mail addresses, URLs (scheme and port kept, path dropped), file paths, query strings, `key=value` credentials, UUIDs and long tokens, quoted text, IP addresses and lower-case host names. Hosts get stable placeholders: the profile's addresses first (`host-1` is the first address).
- **Log lines** (`DiagnosticsLog.swift`): `DiagnosticsLogCollector` reads `OSLogEntryLog`s of subsystem `com.jackabee.colophon` (info and above) and keeps the constant `formatString` plus typed arguments. `DiagnosticsLogRenderer` rebuilds each line: numbers are kept, arguments not marked public become `‹private›`, public strings are redacted, and in categories that log library content (`contentCategories`: MetadataFetch, Upload, Reader, …) public strings are dropped whole. Newest 400 lines / 96 KB.
- **MetricKit** (`CrashReportStore`, `DiagnosticReports`): `AppModel.diagnosticReports` subscribes a `MetricKitReceiver` to `MXMetricManager` when `AppDependencies.subscribesToMetricKit` is set (only `live()` outside unit-test hosts; synthetic mode keeps it off and uses a temporary directory) and stores `pastDiagnosticPayloads` too. Payloads are files in `Application Support/Colophon/Diagnostics` of the app's own container (not the App Group), excluded from backup, deduplicated by content hash, newest 10 within 2 MB. `composedMessage` and `arguments` (an Objective-C exception's runtime values) are removed before writing; the rest (app/OS version, device type, exception type/code/signal, termination reason, call stacks of binary names, UUIDs and offsets, hang duration, CPU time, bytes written) goes into the export with its strings redacted.
- **Capabilities and write access** come from the stored profile (`StoredAccount.capabilities`, `.writeAccess`): `capabilities` (each probed feature true / false / absent when unknown, the probed version, completeness) and `writeAccess` (`WriteAccessPolicy`'s decision for the server's version, whether a grant exists, for which version and when). Versions are written from parsed numbers only; the book the self-check used is left out.
- **Adding a field**: add it to `DiagnosticsSnapshot` (raw) and `DiagnosticsReport` (as a count, flag or `Scrubbed`), map it in `DiagnosticsReportBuilder.build`, fill it in `DiagnosticsExporter.snapshot`, and if it brings a new secret or library string, feed it to `makeRedactor`. Extend `exportContainsNoSecretsOrNames`.

## Sync design in one paragraph

Full sync stamps every listed book with a new *generation*; deletion runs only after a complete pass that saw at least the server's total, and an interrupted pass resumes from its saved offset minus an overlap. Each book stores a *listing fingerprint* (`listingHash`); `bookEnrichment.detailsListingHash` records which fingerprint the `/ajax/book` details belong to, so details are fetched only when missing, stale (fingerprint changed) or older than 30 days. The OPDS pass (formats, sizes, pubdate) runs on every full sync because it is cheap. Results commit in batches, so enrichment is incremental across launches. Quick sync reads the newest pages until it meets a stored id.

## How to…

**Add a route.** In `CWAClient.swift` (or a new `CWAClient+Area.swift`), build an `HTTPRequest` and call `session.send`. Writes: `method: .post`, a `.form`/`.json`/`.multipart` body; CSRF, re-login and CSRF retry are automatic. Put parsing in `Parsing/`, add a fixture under `Fixtures/cwa-4.0.8/`, unit-test the parser, and add a read-only check to the contract suite if safe. Check `API_NOTES.md` for each route's quirks (e.g. some JSON errors come with status 200).

**Add a query.** Add a `static func name(_ db: Database, …)` in `LibraryStore+Queries.swift`, a public wrapper calling `writer.read`, and an `observe…` wrapper in `LibraryStore+Observation.swift`. Schema changes go in a new `registerMigration` in `Schema.swift` (never edit `v1`). Test with `LibraryStore.inMemory()` and the `Sample` library in `LibraryStoreTests`.

**Add a screen.** Create `App/Features/<Area>/<Name>View.swift` (+ `<Name>ViewModel.swift`, `@MainActor @Observable`). Read `AppModel` from `@Environment(AppModel.self)`; follow store streams with `LiveQuery` inside `.task`. Push it with a new `BrowseRoute` case handled in `browseDestinations()`. Give testable elements `accessibilityIdentifier`s. A screen that lists books should be a `CollectionScreen` with a base filter, not a new list.

**Add a book action.** Add a closure to `BookDetailActions` (and its `.live`), a state to `BookDetailViewModel`, and a button to `BookActionBar`. Unit-test the view model with closure stubs. Actions that also belong on rows (like read/archive) go through `LibraryActions` and `.bookRowActions`.

**Add an editable field.**
1. `CWAClient`: add the `BookField` case (its `/ajax/editbooks/<name>`), the value encoder if the server wants a special format, and the field in `BookMetadata` plus `MetadataComparison` (`Field`, `differences`, description). If the full form carries it, handle it in `FullFormProtector.plan` (send as presented unless changed), `requiredFields` if omitting it resets data, and `reconcile` (a repair or an unrepairable discrepancy). Add request-builder and protector tests with a fixture.
2. `LibrarySync`: add the `EditableField` case in save order with `usesFullForm`, `isEqual`, `text(in:)` and `copy(from:into:)`; map it in `route(for:)` and `comparisonField`; add rules to `validate`. Teach `FakeEditingServer` the server's behaviour and add `BookEditorTests`.
3. Store: make sure `writeThrough` stores it (listing row, details or form).
4. App: a section in `MetadataEditorView` with an `accessibilityIdentifier` and a `FieldFooter`; extend `MetadataEditorViewModel` tests (diffing, validation).
5. Contract: a round trip in `CWAWriteContractTests` that restores the value; check `test-server/snapshot.py` tracks it.

**Add a place** (a sidebar row / tab destination):
1. Add a case to `AppNavigator.Destination` and decide its iPhone tab in `tab(for:)`.
2. Add a row in `SidebarRootView` and handle it in `detail(_:)`.
3. Add a shortcut in `KeyboardShortcuts`.
4. Add a `DeepLink` case, and add it to a `.pushesPlaces` list if it has no tab.
5. Extend `NavigationTests` and `SystemIntegrationTests`.

**Add an App Intent.** In `ColophonIntents.swift`: get the model with `IntentContext.signedIn()` (reads) or `writable()` (writes: signed in and not blocked). Call the same model or pipeline the UI uses, throw `IntentFailure` with a user-facing reason, and add a phrase to `ColophonShortcuts` if it deserves one. Ask for confirmation for anything that cannot be undone.

**Stress-test.** Launch a DEBUG build with `-ColophonSyntheticBooks 5000` (e.g. scheme arguments, or `LargeLibraryScrollTests`).

## Conventions

- Swift 6 language mode everywhere; no `@preconcurrency`/blanket suppression, except `@preconcurrency import` of the Readium modules in `App/Features/Reader/` (Readium's types are not `Sendable`). `@unchecked Sendable` is used only for lock-protected classes (stores, test stubs) and `ParsedPage`.
- Logging via `os.Logger`, subsystem `com.jackabee.colophon`. **Privacy:** public log values are readable by anyone who connects the device to a Mac and are in every sysdiagnose, so only counts, durations, states, HTTP status codes, fixed words, provider ids and ids (book ids included) may be `privacy: .public`; anything from the user's library, account, server address or typing is private (`.private`, or `.private(mask: .hash)` when equal values must be correlated, as the Fetch Metadata query is). Log an error as `\(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))`: the summary is type, case and code only (`CWAClient/LogSafe.swift`); a request path as `LogSafe.route(path)` (no ids, tokens or queries); an enum with payloads through a `logName`. `scripts/check-log-privacy.py`, run first by `make test`, fails on any other public interpolation unless it is on `scripts/log-privacy-allowlist.txt` with the reason it is safe; add an entry only after checking every value the expression can take. The in-app Search Details and Share Details screens still show the query: the user chooses to share those.
- No force unwraps on server data; parsers return typed errors.
- Tests use Swift Testing (`import Testing`); UI tests use XCTest.
