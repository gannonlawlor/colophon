# Status

| Phase | State | Notes |
|---|---|---|
| 0 API spike and fixtures | done 2026-12-09 | Against a local CWA v4.0.8 test server, not the owner's server. Reference: `docs/API_NOTES.md`. Fixtures: `Fixtures/cwa-4.0.8/`. Server: `docs/TEST_SERVER.md`. |
| 1 Foundation | done 2026-12-08 | Packages `CWAClient`, `LibraryStore`/`LibrarySync`; app shell with connection, initial sync, placeholder library, settings. Map: `docs/ARCHITECTURE.md`. Details below. |
| 2 Browsing | done 2026-12-08 | Library grid/list, covers, search and filters, book detail with download, Recently Added, Shelves (read-only), offline and accessibility. Details below. |
| 3 Editing and organising | done 2026-12-09 | Metadata editor with a verified save pipeline, cover replacement, read/archive with undo, shelves (add/remove/create/rename/delete). Details below. |
| 4 Differentiators | done 2026-12-09 | Fetch metadata (4a), needs-attention queue (4b), bulk edit (4c), Send To (4e), uploads and share extension (4d). Details below. |
| 5 Later | done 2026-12-09 | Offline hardening, custom columns, admin panel, ISBN scan and wishlist, iPad layout, widget/Spotlight/App Intents/deep links. Duplicate resolution is preview-only. Details below. |
| 6 Shelfmark | **removed 2026-12-10** | Built and working on 2026-12-09, then taken out of the app at the owner's request (too slow to be useful). See [Shelfmark removed](#shelfmark-removed-optional-tabs-and-swiping-between-tabs-2026-12-10). The Phase 6 section below is history. |
| S Other servers | done 2026-12-30, merged | Calibre-Web-NextGen 4.x and Calibre-Web 0.6.28+. See [Other servers](#other-servers-calibre-web-nextgen-and-calibre-web-2026-12-30). CWA 5.0.0 through its JSON API: see [CWA 5](#cwa-5-2026-12-30). |
| R Reader | R0–R2 + CBZ/CBR done 2026-12-18 | Offline Readium reader (KEPUB/EPUB/CBZ/CBR/PDF) with two-way Kobo position sync. See [Phases R1–R2](#phases-r1r2-offline-reader-and-two-way-kobo-position-sync-2026-12-10) and `docs/COMIC_READER_PLAN.md`. R3 (search, highlights, bookmarks) not started. Guided View (panel-by-panel comics) built 2026-12-22, not yet on a device: see [Guided View](#guided-view-panel-by-panel-comics-2026-12-22). |

**Current state (2026-12-23): all phases done; [Guided View](#guided-view-panel-by-panel-comics-2026-12-22) for comics built; Shelfmark (Phase 6) removed again; in-app reader with Kobo position sync (R1–R2) and CBZ/CBR comic reading built; the iPhone tabs are Home, Library, Search, Settings; latest TestFlight build 0.1 (20).** Start here: [Home, Library, Search and Settings tabs](#home-library-search-and-settings-tabs-one-menu-reader-controls-2026-12-11), [Reader and Kobo sync](#phases-r1r2-offline-reader-and-two-way-kobo-position-sync-2026-12-10), [Shelfmark removed, optional tabs, tab swipe](#shelfmark-removed-optional-tabs-and-swiping-between-tabs-2026-12-10), [Unverified](#unverified-all-phases), [Open questions for the owner](#open-questions-for-the-owner), [Known issues](#known-issues), [TestFlight crash fix](#testflight-01-1-crash-on-fetch-metadata-fixed-2026-12-09), [Fetch Metadata results and logging](#fetch-metadata-few-or-no-results-and-how-to-trace-a-search-2026-12-09), [First descriptions](#first-descriptions-not-saved-identifiers-and-a-half-saved-description-fixed-2026-12-09), [First run against your real servers](#first-run-against-your-real-servers), [Run on your iPhone](#run-on-your-iphone). Building: `docs/DISTRIBUTION.md`. The per-phase sections further down are the history: decisions, deviations and what each phase handed to the next.

**Scraping approach: go.** The JSON routes cover reading the library and all writes. HTML is needed only for the CSRF token, the edit form (identifiers, custom column definitions), the account's roles and the sidebar shelf counts, and each of those has a stable `id`/`name` to anchor on. OPDS and `/ajax/book/<uuid>` (HTTP Basic) fill the fields listbooks lacks.

## Metadata provider preferences

Fetch Metadata starts with IBDb first. Use Rank and Choose on any book or Metadata Providers in Settings to reorder providers and switch individual lookups off for every book on this device. Ranked searches contact providers in order and group their results by provider, with the closest matches first within each group. Reset Order restores best-match sorting while keeping exclusions. ISBN lookup also uses the saved provider choices.

## Confirmed / changed assumptions from the plan

The plan's **(verify)** items:

| Plan item | Finding |
|---|---|
| 3.1 CSRF: header or form field for JSON routes | Form posts accept the `X-CSRFToken` header, `X-CSRF-Token` header or `csrf_token` field. JSON posts accept the header only. Always use the header. |
| 3.2 Tags containing commas | Ambiguous in listbooks (joined with `","`). Calibre itself turns commas in tags into `;`, so such tags only appear if written by other tools; the seed has one, written directly. Still open how many the owner's library has (question 4). |
| 3.2 `data` and `identifiers` serialisation | Unusable. `data` is file base names; `identifiers`, `pubdate`, `timestamp`, `last_modified`, `ratings` are always empty strings. |
| 3.2 Cover resolution names | `sm` (162×255), `md` (324×510), `lg` (445×700) WebP, `og` original. No cover returns a 200 SVG placeholder. |
| 3.3 New-book upload field | `btn-upload` on `POST /upload`; returns `{"location": "/tasks"}`; the book is listed about 1 s later. |
| Phase 3: HTML sanitising | Keeps `p b i h2 ul li blockquote span a(http)`; strips event handlers, `javascript:` links, `target`, `style`; turns `script u img table` into escaped visible text. |
| Phase 4c: bulk tags replace or append | Replace. Empty values are ignored, so nothing can be cleared in bulk. |
| Phase 6: Shelfmark session login route | `POST /api/auth/login` (JSON username/password, cookie `shelfmark_session`), verified on v1.8.0 in Phase 6. |

Other confirmed assumptions: login rate limit (3/minute per username, observed; 40/day from source), 302 to `/login` on every route when logged out, no server-side filters, default order newest-added first, `/ajax/editbooks/<field>` changes one field, OPDS shelf routes with Basic auth, metadata search shape, send routes, role-gated routes.

Changed assumptions (the plan has been edited for each):

1. **listbooks lacks publication date, rating, identifiers, formats, sizes and last-modified.** The index needs an enrichment pass: OPDS feed (formats, sizes, pubdate), `/ajax/book/<uuid>` with Basic auth (rating, about 50 ms per book), edit form (identifiers, on demand). There is no way to sync incrementally by modification time.
2. **"Strong" session protection by default.** A changed User-Agent or client IP logs the session out and deletes the remember-me cookie. The app must use one fixed User-Agent everywhere and expect re-logins when the phone's IP changes (question 1).
3. **Read/archive cannot be set explicitly.** "False" toggles, and a never-read book becomes read whatever is sent, on the single-field and bulk routes alike. The plan's "use an explicit value instead of the toggle" does not work; the app compares against fresh server state and toggles only when needed.
4. **The full-form round trip is not lossless** even when nothing changed: it splits comma tags, recomputes author sort and truncates half-star ratings. Omitted fields reset `pubdate` and set the description to the text "None".
5. **Autocomplete routes are not limited to 5** (only languages is).
6. **Adding a description to a book that has none via `/ajax/editbooks/comments` returns 500 and is not committed** (corrected 2026-12-09; it was first recorded as "although it saves"). The app sends a first description through the full form. See [First descriptions](#first-descriptions-not-saved-identifiers-and-a-half-saved-description-fixed-2026-12-09).
7. **Upload may change the format** (auto-convert: a PDF became EPUB-only).
8. **File sizes are stale**: CWA's metadata enforcer rewrites the EPUB after every edit without updating calibre's recorded size.
9. **listbooks `sort` is buggy** (title sort returns no rows); the app sorts locally anyway.
10. `languages` are display names in listbooks and in writes (codes are rejected); `/ajax/book` uses ISO 639-2 codes.
11. `/health` (no auth) reports the server version, so the connection screen can check it before logging in.

## Deviations from the plan

- Phase 0 ran against a disposable local server (`colophon-cwa-test`, devctl-managed, `127.0.0.1:18083`) with a seeded public-domain library, not against the owner's server with one sacrificial book. Item 7 of Phase 0 (which features the owner's server has enabled) therefore describes defaults, not the owner's configuration: SMTP unconfigured, Kobo sync off, uploads on, magic shelves on (five system shelves per user), custom columns none until added. kepubify was not checked.
- Shelfmark was not touched in Phase 0 (it was in Phase 6, against its own local test server).
- PLAN.md edits: header note, §2.1 (enrichment pass), §2.2 (Basic-auth sources), §3.1 (CSRF, session protection, `/health`), §3.2 (row shape, autocomplete, covers, `/ajax/book`), §3.3 (editbooks caveats, bulk routes, upload field, full-form hazards), Phase 0 marked done, Phase 1 sync (page size, enrichment), Phase 3 (read/archive, sanitising), Phase 4c (tags replace), risks (session protection).

## Phase 1: Foundation

Built: XcodeGen project (`Colophon`, iOS 26, Swift 6 language mode, App Group `group.com.jackabee.colophon`, Keychain group `com.jackabee.colophon.shared`), local packages `CWAClient` and `LibraryStore` (products `LibraryStore`, `LibrarySync`), scripts and Makefile (`README.md`), app shell with tabs Library / Recently Added / Shelves / Settings. Commands: `make generate build test test-contract test-ui`.

Tests at hand-off: CWAClient 73, LibraryStore 33, LibrarySync 17, app unit 9 (scheme `Colophon` runs app and package tests on the simulator), contract 6 (live, opt-in), UI smoke 1.

### Decisions made (Phase 1)

1. **Login guard is stricter than the server**: 2 logins/minute and 30/day per username (server: 3 and 40), because the web UI spends the same budget. Attempts persist in the App Group `UserDefaults` and survive sign-out, so signing out and in cannot bypass it. A server rate-limit answer (a "wait" flash or 429) also blocks local attempts until its `Retry-After`, or a minute; that block is in memory only.
2. **Cookies live in the App Group `HTTPCookieStorage`**, so a later share extension can reuse the session. Basic-auth requests (OPDS, `/ajax/book`) neither send nor store cookies. Redirects are never followed; a 302 to `/login` is the logged-out signal.
3. **Account storage**: one Keychain item (JSON: URL, username, password, custom headers, since header values may be secrets) in the shared access group, `AfterFirstUnlock`. If the group entitlement is missing (unsigned test hosts), it falls back to the default group.
4. **Version policy**: 4.0.8 is "tested"; other 4.x versions are accepted with a warning on the connection screen; other majors are refused (`unsupportedServer`).
5. **Permissions** are inferred from HTML: admin/upload/edit from `/me`'s layout, delete/download from the first book's page. "Edit shelves" cannot be detected; Phase 3 must handle a 403 on shelf writes.
6. **Enrichment**: the OPDS `/opds/new` pass (formats, sizes, pubdate) runs on every full sync and pages until an empty page, since `rel=next` on full pages is unverified. `/ajax/book/<uuid>` (rating, exact tags, ISO languages) is fetched only for books whose details are missing, whose listing fingerprint changed, or that are older than 30 days; 4 in parallel, committed every 20. Exact tags from details replace comma-split tags.
7. **Comma tags** in listbooks: a split piece starting with a space is glued to the previous piece (`"a, b"` stays one tag); corrected by details.
8. **Identifiers are on demand** (edit form, `SyncEngine.apply(editForm:)`), not bulk-synced: one HTML page per book is too slow for a whole library.
9. **Magic shelves**: the list syncs, contents do not (they are server-side queries; Phase 2 can fetch them live). Regular shelves sync with their book ids.
10. **Deletion safety**: local books are deleted only after a listing pass that saw at least the server's reported total. An interrupted pass resumes from its saved offset minus 50 rows.
11. **Library filters**: archived books are hidden by default (`BookFilter.archived`). Tags must all match; other facets match any selected value.
12. **Database location**: App Group container `Library/Application Support/Colophon/library.sqlite`, falling back to the app's Application Support if the group is unavailable.
13. **UI test login** uses the `.env.test` editor account and spends one login per run; the contract suite reuses a cached cookie file (`.cache/`, untracked) and logs in only when it has expired.
14. **CI on push is deferred**: the repo has no remote (CLAUDE.md forbids adding one). `make test` is the local equivalent.

### Deviations from the plan (Phase 1)

- No CI (decision 14). Magic-shelf contents not synced (9). Identifiers not synced (8).
- Recorded one more fixture: `Fixtures/cwa-4.0.8/opds/opds_new_editor.xml` (OPDS "new" feed for the editor account).
- "Survives an airplane-mode launch": relaunch with a synced library opens the library from the database before any network call (unit-tested with a fake server), and sync failures show in Settings without blocking browsing. A real airplane-mode launch was not exercised on a device.

### What Phase 2 must know

- Read everything from `LibraryStore` (`books(matching:)`, `facetValues`, `recentlyAdded`, `bookDetail`, `search`, and their `observe…` streams wrapped in `LiveQuery`). Do not call the client from list screens.
- Covers and downloads: `CWAClient.coverURL/downloadURL` plus `CWASession.authorizedRequest(for:)` produce a request carrying the session cookie, User-Agent and custom headers; Nuke must use that request (or the same `URLSessionTransport` cookie storage), not a plain URL.
- `bookDetail` has formats and sizes only after the OPDS pass, and rating after details; `EnrichmentStatus` tells the UI what is still missing.
- The placeholder tabs (Recently Added, Shelves) and the library list are to be replaced; `MainTabView` wires them.
- Swift 6 language mode is on everywhere; the packages use Swift Testing.

### Known issues and risks (Phase 1)

- **App Group database and extensions**: the database uses WAL in a shared container. When an extension starts writing (Phase 4+), suspended-process lock termination (0xdead10cc) becomes a risk; follow GRDB's guidance for shared databases (`DatabasePool` with `observesSuspensionNotifications`) before adding one.
- **CSRF expiry is untested** (API_NOTES §13). The session refreshes the token once on a 400 and retries; a different expiry signal would surface as a server error.
- **Strong session protection**: an IP change logs the app out; each silent re-login spends one attempt from the guard (open question 1).
- **Reverse proxies and SSO are untested** (open question 2); custom headers are sent on every request including Basic-auth ones.
- **Comma-tag heuristic** can merge tags if a server emits a tag whose own text starts with a space after a comma; details fix it later.
- Phase 3 must avoid the full-form round trip hazards and the read/archive toggle bug (Known issues below); write-through hooks exist on `SyncEngine`.
- File sizes from OPDS are stale after edits (CWA bug); show them as approximate.

## Phase 2: Browsing

Built (all screens read from `LibraryStore`; the network is used only for sync, covers, the detail refresh, downloads and magic-shelf contents):

- **Library tab**: grid (adaptive column count from the width and a Dynamic-Type-scaled minimum cell width, 3 columns on iPhone portrait, 6 in landscape) and list, toggled in the toolbar and remembered. Sort menu: date added, title, author, series (series then index), each ascending or descending, remembered. Windowed loading: the screen observes the ordered ids only and loads rows by id in pages of 60, keeping 6 pages resident; cells are keyed by book id with fixed-size cover frames and reserved text lines, so nothing jumps as rows arrive. Pull to refresh runs the quick sync; a status line shows "Updated …", progress, or "Sync failed: reason" with Retry.
- **Covers**: Nuke pipeline whose data loader is `CWAClient.coverData` (session cookies, fixed User-Agent, custom headers, the shared silent re-login). Memory cache 60 MB, disk cache 300 MB (`com.jackabee.colophon.covers`, cleared on sign-out). Resolution picked from the displayed pixel width (`sm`/`md`/`lg`/`og`). Books without a cover, and the server's SVG placeholder, get a generated cover (title/author, hue from a hash). `LazyImage` cancels requests for cells that scroll away.
- **Search and filters**: FTS5 prefix search (diacritics folded) debounced 250 ms; clearing applies at once. Filter sheet: read state, archived (hidden by default), and searchable pickers with book counts for authors, series, tags, languages, formats and publishers. Active filters show as removable chips with Clear All. Search, filters and sort compose; while the search field is active the sort and filter buttons move into the list header (the navigation bar hides its buttons then).
- **Book detail**: cover (tap for full screen), title, authors and series (tappable: open the library filtered to that author/series; tags too), rating, description rendered from HTML into `AttributedString` (no web view, nothing fetched), tags, publisher, publication date, language, date added, custom columns, formats with approximate sizes, identifiers with links (ISBN, Goodreads, Amazon, Google, DOI, OCLC, Open Library, LCCN, URLs), shelves, and a "More in series" strip in reading order. Opening the screen refreshes `/ajax/book` details and, for accounts with the edit role, identifiers, without blocking what is stored. Action area: only **Download** (EPUB first; a menu when there are several formats), streamed with progress and cancel, then the system share sheet; the temporary file is deleted when the sheet closes.
- **Recently Added tab**: grouped by day (Today, Yesterday, weekday, date), a blue dot on books added since the last visit and a tab badge with their count, orange icons for missing cover, description, tags, series and identifiers (identifiers only once loaded), with a legend. Grows in steps of 150 as you scroll.
- **Shelves tab**: regular shelves with counts from the store (open with the same collection screen and controls); magic shelves listed and marked, contents fetched live from the OPDS feed when opened, with "Contents Not Available … reason" and Try Again when that fails.
- **Offline**: everything above except covers not yet cached, the detail refresh, downloads and magic shelves works from the index. Failures are non-blocking messages ("The server could not be reached. The library is still available.").
- **Accessibility**: VoiceOver labels on cells ("Title, by Author, Series, book 5, read, archived"), cover buttons, ratings and missing-metadata icons; Dynamic Type through the accessibility sizes (rows wrap instead of truncating, the detail header and fact rows stack); dark mode; empty states for no books, no results and no shelves; portrait and landscape.
- **Debug stress mode**: launch argument `-ColophonSyntheticBooks 5000` (DEBUG builds) opens a temporary database with deterministic synthetic books, an offline account and separate preferences; the real library and account are untouched.

Tests at hand-off: CWAClient 83 unit + 7 contract (live), LibraryStore 42, LibrarySync 17, app unit 52, UI 4 (browsing tour, two 5,000-book scroll measurements, sign-in smoke).

### Performance with 5,000 books

Store queries (`LargeLibraryPerformanceTests`, file database, debug build on the Mac host; median of runs):

| Operation | Time |
|---|---|
| Insert 5,000 books (with formats) | 1.47 s |
| Ordered ids, date added | 0.70 ms |
| Ordered ids, title / author / series | 13.0 / 15.6 / 12.5 ms |
| One page of 60 rows by id | 0.55 ms |
| Search "gard" | 0.32 ms |
| Search + tag + unread, sorted by author | 0.32 ms |
| Author facet values with counts | 3.46 ms |
| Count | 0.14 ms |
| Recently Added, 300 books with metadata facts | 4.80 ms |

Scrolling (`LargeLibraryScrollTests`, simulator, debug build): 3 iterations of four fast flings each in grid and list completed, with scroll-deceleration durations of 2.43 s per iteration in both layouts (that is the animation length, not a cost). The simulator does not report hitch metrics (hitch time ratio), so smoothness was not measured numerically; it should be re-run on a device with Instruments before Phase 4. Manually in the simulator the 5,000-book grid and list scrolled without visible stalls and rows past book 400 filled in as expected.

### Decisions made (Phase 2)

1. **Identifiers load only for accounts with the edit role**: they come from the edit form, which other roles cannot open. Other accounts see "Identifiers need the edit permission on the server." instead of an empty list.
2. **Magic-shelf contents are fetched live** each time one is opened (OPDS, Basic auth) and mapped to stored books by id or uuid; nothing about them is stored. Offline, the screen says so.
3. **Cover cache key** is `cover/<host>/<book id>/<resolution>/<last-modified>`, so a cover changes when `/ajax/book` reports a new modification time. Books without a known modification time use 0 and refresh only when the cache evicts them.
4. **Persisted**: layout, sort and direction (Library tab only; collections opened from a book or shelf use their own sort and do not change the library's). **Not persisted**: search text and filters.
5. **Pull to refresh = the foreground sync** (quick sync, or a full sync when one is due); it joins a sync already running. Settings keeps "Sync Now" as the full sync.
6. **Recently Added "new"** means added after the previous visit to the tab. The first run of the app marks nothing as new (it starts the clock). Sign-out clears it.
7. **Rate-limit fast-fail**: after a silent re-login is refused by a rate limit (local guard or server), the session fails other requests at once until the retry time instead of each attempting a login. With 20 covers loading after a session expiry, exactly one login happens (unit-tested).
8. **Downloads stream to a file** (`HTTPTransport.download`, progress from the task's `Progress`), named from `Content-Disposition` or "Title.ext", sanitised to one path component, in `tmp/Downloads/<UUID>/`.
9. **Description rendering** is a SwiftSoup tree walk that copies text with a small set of styles (bold, italic, code, quote, headings, lists, line breaks) and keeps only absolute http(s) links. Scripts, styles, images, frames, objects, SVG and forms are dropped with their content. Input is capped at 200,000 characters and nesting at 64 levels; input SwiftSoup rejects is shown with tags stripped (never as markup).
10. **Missing series** counts as a gap in Recently Added, as the plan lists it, although many books are legitimately standalone.
11. **Dependencies**: Nuke and NukeUI pinned exactly at 13.2.3 (not 14.0.0; moving to 14 is a deliberate later upgrade). SwiftSoup is now also a direct dependency of the app (it was already used by CWAClient). No other dependencies.
12. **The Phase 1 placeholder views were deleted**; the smoke test now reads `library.resultCount`.

### Phase 1 problems fixed

- Concurrent requests after a refused silent re-login each tried to log in again (a login storm against the rate limit); now one shared attempt and a fast failure (decision 7).
- `RecentlyAddedSection` gained per-book metadata facts (`entries: [RecentlyAddedEntry]`; `books` is now computed), and `BookListItem` gained `lastModified`, both needed by the new screens.
- `FacetValue` and `ShelfSummary` had no public initialisers, so app code and tests could not build them.

### Deviations from the plan (Phase 2)

- Scroll smoothness has no numeric result (simulator limitation above).
- Filters are not remembered across launches (decision 4).
- The grid has no section index or fast-scroll handle; at 5,000 books scrolling to the far end takes many flings. Search, sort direction and filters are the ways to jump.

### What Phase 3 must know

- **One collection component**: `BookCollectionView` (list or grid) over a `BookCollectionModel` (windowed ids + resident rows). Every library-like screen goes through `CollectionScreen` + `LibraryViewModel` with a base `BookFilter` (shelf id, explicit `bookIDs`, or a preset). Bulk edit should add selection there (see `docs/ARCHITECTURE.md`, "Adding selection mode").
- **Detail actions**: `BookActionBar` in `BookDetailScreen.swift` is the place for Edit, Read/Archive, Add to Shelf and Send. Network actions go through `BookDetailActions` (closures; `.live(client:engine:)`), so view-model tests stay offline. After a write, call the matching `SyncEngine.apply…` write-through; the screen follows the store and updates itself.
- **Read/archive toggles**: the store's `isRead`/`isArchived` are per-account; remember the toggle bug (Known issues) when adding the buttons.
- **Edit role**: `AppModel.serverInfo?.permissions.canEdit` gates identifier loading; use the same for edit UI and still handle 403.
- **Covers after edits**: when a cover or metadata changes, write the new `lastModified` from `/ajax/book` so the cover cache key changes.
- **UI tests**: `BrowsingTourTests` reuses the stored session (no login unless the connection screen appears); `SignInSmokeTests` resets and logs in. One `make test-ui` run costs at most two logins; leave a minute between runs. Helpers are in `AppUITests/UITestSupport.swift`. Searches in UI tests must end with the field's Close button before tapping navigation-bar buttons.
- Test helpers for app unit tests: `AppTests/Support/TestSupport.swift` (`ManualSleeper` for debounce/timeouts without real sleeps, `waitUntil`, `freshDefaults`).

### Known issues and risks (Phase 2)

- **Hitch metrics unmeasured** (simulator). Risk: very long titles at accessibility sizes make tall list rows; fine in the simulator, untested on device.
- **Cover cache and edits**: books whose `/ajax/book` details have never been fetched have no modification time, so a cover replaced on the server keeps showing the cached one until eviction or a detail refresh.
- **Magic shelves for other users** (e.g. admin's private "Doyle (magic)") are not listed for the editor; only the shelves the server lists for the account appear, as intended.
- **Download temp files** are removed when the share sheet closes; if the app is killed while it is open they stay in `tmp/` until iOS purges it.
- **Facet picker** moves a value to the top when chosen (chosen values first); a quick second tap can land on a different row. Searching the picker avoids it.
- `CWASession`'s rate-limit fast-fail is in memory only; a relaunch tries once more (as the Phase 1 guard intends).

## Phase 3: Editing and organising

Built:

- **Write routes in `CWAClient`** (`CWAClient+Editing.swift`, `Editing/`): single-field edits for every `BookField` and custom columns, the full edit form (read, plan, multipart post), cover upload and cover from URL, read/archive toggles, shelf add/remove/create/rename/delete, the session's CSRF token on every write (renewed once and the write sent again when the server rejects the token, which it does before acting), and typed errors (`.forbidden` for 403, `.rejected(message)` for validation failures and plain-400 answers).
- **Save pipeline** (`LibrarySync/BookEditor.swift`, see `docs/ARCHITECTURE.md`): fresh snapshot, per-field conflict check, validation, single-field writes in a fixed order, the protected full form for publication date and identifiers, a final re-read that decides each field, a report of anything else that changed, write-through to the store. Writes are never retried.
- **Metadata editor** (Edit on book detail): title; authors (ordered, reorderable through the context menu or VoiceOver actions); series with a decimal number; tags; rating in half stars (stars plus a stepper; half stars go through the single-field route); publisher; publication date (picker with Clear); languages (from the languages in the library); identifiers (add, edit, remove, suggested types); description. Authors, tags, series and publisher autocomplete from the local index: prefix matches first, then word-prefix, then contains, each by book count, then an explicit "Create new “…”" row. Names that differ from an existing one only by case, spacing or punctuation show "Similar to existing …" with Use It. The field being typed in scrolls to the top so its suggestions stay above the keyboard. Per-field progress and messages; failed fields stay edited with the server's message and Save retries only them. Closing with unsaved changes asks first; the sheet cannot be swiped away while dirty.
- **Description**: edited as lightweight markup (paragraphs, `**bold**`, `*italic*`, links, headings, lists, quotes) when the stored HTML converts to markup and back without any change; otherwise as HTML, with a note. Untouched descriptions are never re-sent.
- **Cover replacement** (Cover on book detail): Photos, camera (a "Camera not available on this device" row in the Simulator), paste (image or address), typed URL; drag and pinch to frame a 2:3 crop or Keep Whole Image; downscaled to 1600 px on the long side and JPEG-encoded at 0.85 (with Keep Whole Image an original JPEG within the size limit is sent byte for byte, and a URL source is fetched by the server itself); current/new comparison; Replace. After the upload the book is re-read, its new modification time written through and every cached resolution of the old cover dropped.
- **Read/archive**: Mark Read/Unread and Archive/Unarchive on detail; leading swipe (read) and trailing swipe (archive) plus a context menu and VoiceOver actions on every book row (library, shelf, Recently Added, series, author lists). Optimistic: the row changes at once, filters update live (an archived book leaves the default library view), a failure rolls back with a message. Each change shows a toast with Undo.
- **Shelves**: Shelves sheet on detail and in row context menus (checkmarks, search, New Shelf…); remove from within a shelf by swipe or context menu; Shelves tab "+" to create (name, Share with Everyone only for accounts allowed to edit public shelves, Kobo sync only when the server offers it), rename and delete (confirmation) by swipe or context menu. Magic shelves stay read-only. Shelves the account may not change are left out of the picker (a footer says so); a refusal shows "Your account is not allowed to change this shelf." and rolls back. Shelf membership is verified from the shelf's OPDS feed after each change.
- **Permissions**: without the edit role, Edit and Cover are hidden and detail shows "Editing needs the edit permission on the server."; read/archive and private shelves stay available (they need no role).

Tests at hand-off: CWAClient 109 unit + 16 contract (live), LibraryStore 42, LibrarySync 42, app unit 76, UI 5 (browsing tour, editing tour, two 5,000-book scroll measurements, sign-in smoke). The test library matched its pre-phase snapshot after the contract and UI runs (`test-server/snapshot.py --compare`, 0 differences).

### Decisions made (Phase 3)

- **Single field first.** Every field except publication date and identifiers is saved through `/ajax/editbooks/<field>`; covers and those two use the full form, planned by `FullFormProtector` from a form fetched just before the post.
- **Order**: title, authors, series, series number, tags, publisher, languages, rating, description, then one full-form post for publication date and identifiers. Authors before author sort, series before its number (a new series carries its number; clearing the series drops it).
- **Conflicts**: before writing, each changed field is compared with the value the editor opened with; if the server changed it in the meantime the field fails with "Changed on the server since you started editing (it is now …)" and nothing is written for it.
- **Names that would rename others are refused.** The server matches author, series, tag and publisher names case-insensitively (SQL `LIKE`) and renames the existing entry on every book; typing "jazz age" when "Jazz Age" exists would rename it. The editor offers the existing spelling instead.
- **Verification decides.** A 500 from a write is not trusted either way: the final re-read decides. Fields the editor did not touch but which differ afterwards are listed in the editor ("These fields were not edited here but differ after saving") and adopted from the server. The author/title sort and series number are not reported when their parent field was saved (the server recomputes them).
- **Full-form repairs are verified.** After a full-form post the book is re-read, restorable damage (recomputed author sort, truncated half star, …) is repaired through single-field routes, and the book is read again; anything still different is reported, not assumed fixed.
- **Read/archive set-to-value**: read the current state, toggle only when it differs, read again to verify (the toggle routes cannot be told a value; API_NOTES §5.5).
- **Undo** replays the inverse through the same set-to-value path; it is offered for read, archive and shelf membership changes, not for metadata or covers (the editor shows exactly what was saved; Phase 4 can add history).
- **Optimistic list updates** write a placeholder listing hash so the next sync always rewrites the row; rollback restores the stored state.
- **Cover limits**: 2:3, 1600 px, JPEG 0.85. Cover URLs are fetched by the server, which refuses local and private addresses and redirects; its message is shown.
- **UI-test hooks**: `COLOPHON_UITEST_COVER=1` adds "Use Test Image" to the cover sources (a generated image, no Photos access). The UI tour's cover change is undone by `test-server/cover.py`, called from `scripts/test-ui.sh` before and after the run; it refuses books whose full-form round trip is not clean and checks nothing else changed.

### Deviations from the plan (Phase 3)

- "Send to" is not on detail (Phase 4).
- Cover replacement is its own sheet (Cover on detail) rather than part of the metadata editor, so a cover can be replaced without loading the form.
- Feedback for row actions is a toast at the bottom (with Undo) rather than inline row state; errors are repeated inside the Shelves sheet because the sheet covers the toast.
- Bulk edit is not in this phase (it was listed for "Phase 3+"); see below.

### What Phase 4 must know

- **Provider metadata fetch**: build the edited `BookMetadata` from the provider result on top of the editor's `base` (only the fields the user accepts), then call `BookEditor.save(bookID:base:edited:progress:)`; the returned `SaveReport` has per-field states, unexpected changes and the final snapshot. `MetadataEditorViewModel` can host it: set `draft` fields and call `save()`, so the user sees the usual per-field progress. A provider cover goes through `BookEditor.replaceCover(source: .url(…))` (server fetches it) or `.image` after `CoverImageProcessor.encode`.
- **Bulk edit**: call `BookEditor.save` per book, sequentially, with each book's own fresh base. Do not use `/ajax/editselectedbooks` for tags (it replaces each book's tags and cannot clear a field; API_NOTES §5.6). The rename and comma checks in `BookEditor.validate` apply per book. Selection mode belongs in `BookCollectionView` (ARCHITECTURE "Adding selection mode").
- **Fakes**: `EditingRemote` is the protocol the editor talks to; `FakeEditingServer` (LibrarySync tests) imitates the server's quirks (comma split, half-star truncation, author sort recompute, toggles, 500-but-saved descriptions) with `failures`/`saveThenFail` knobs. App view models take `MetadataEditorService`/`LibraryActionPerformer` closures.
- **Adding a field**: `docs/ARCHITECTURE.md`, "How to add an editable field".
- **Login budget**: the UI suite now has two tours that reuse the session; still leave a minute between runs.

### Known issues and risks (Phase 3)

- **Books with a comma tag** (e.g. "Holmes, Sherlock" on The Hound of the Baskervilles) cannot have their publication date, identifiers or cover changed: the full form would split the tag and nothing can rejoin it. The editor explains this and points to renaming the tag first. Likewise for descriptions with markup the server's sanitiser would change.
- **Repairs are not atomic**: between a full-form post and its single-field repairs (well under a second) the server shows the recomputed author sort / truncated rating; a sync in that window could store it until the next sync.
- **Full-form writes drop a time-zone suffix** from the stored publication date (`…+00:00` becomes `….000000`; same date, invisible through every route the app uses).
- **Toasts sit under sheets**: a failure while another sheet is open (other than the Shelves sheet) is seen after the sheet closes.
- **Delete-shelf confirmation** appears as a popover anchored to the list rather than the row on some layouts.
- **Undo after the app is killed** is lost (toasts are in memory).
- The cover crop is applied by the app; with Keep Whole Image the server stores the image as sent (JPEGs byte-identical, confirmed by the contract test).

## Phase 4: Differentiators

### 4a Fetch metadata from providers: done

- **Client** (`CWAClient+Metadata.swift`): `metadataProviders()` (`GET /metadata/provider`), `searchMetadata(query:)` (`POST /metadata/search`, all providers, 90 s timeout) and `searchMetadata(query:providerID:)` (`POST /metadata/provider/<id>`, one provider, 45 s). Requests can now carry their own timeout (`HTTPRequest.timeout`).
- **Normalisation and ranking** (`LibrarySync/ProviderMetadata.swift`): whitespace trimmed and collapsed; language codes and names mapped to the server's English display names (ISO 639-2/B codes fixed up); "Last, First" authors turned round when the library writes "First Last" (decided from the library's own authors); names reuse the library's existing spelling when they differ only by case/spacing/punctuation (so a fetch never renames an existing author/tag/series/publisher); cover URLs lose `utm_*`, `pd_rd_*`, `pf_rd_*`, `ref`, `fbclid`, `gclid` and similar; generic placeholder covers and non-http(s) URLs dropped; ISBNs reduced to digits/X; provider ratings (0–5) become the library's 0–10; descriptions kept as HTML only when the server's sanitiser leaves them unchanged, otherwise converted to escaped `<p>` paragraphs. Ranking: title similarity (Dice over significant words, exact match = 1) weighted 0.6, author similarity weighted by how well the title matches, small bonus for completeness; stable for ties.
- **Comparison** (`ProposalComparison`): fields title, authors, series + number, description, publisher, publication date, languages, rating, identifiers, tags, cover. Identical fields (after the server's equivalences) collapse under "No Change". Defaults: on when the book's field is empty (the placeholder "Unknown" author counts as empty), off otherwise; tag items on only when the book has no tags; identifier items on when the type is new, off when they would replace a value. Fields that would go through the full form (publication date, identifiers, cover) are shown unavailable with the reason when `FullFormProtector` would refuse (comma tags, description hazards); names that would rename another entry are unavailable too.
- **Screens**: Fetch Metadata on book detail (edit permission) and in the editor's bottom toolbar. The search screen has the query (title + first author, editable), quick alternatives (Title and Author / Title Only / ISBN …), provider chips with live progress and counts that double as a filter, results with cover, title, authors, year, publisher, series and the provider. The comparison screen shows each changed field as a card with its switch on the right edge (the whole card toggles), description excerpts with Show Full Text, both covers with pixel sizes, tag/identifier items with their own switches, and a bottom bar with the chosen count, Apply and Review, and Apply and Save.
- **Apply and Save** from detail runs `BookEditor.save` from a fresh base (per-field progress on the cards, verified, never retried), then the cover through `replaceCover(.url)`. From the editor, both actions put the choices into the draft (tags and identifiers merge into what is being edited) and Apply and Save then runs the editor's own save. A chosen cover waits in the editor ("New cover … Uploaded after the fields save", removable) and is uploaded after the fields; the editor can save a cover alone.

Decisions (4a):

- **One request per provider** (`/metadata/provider/<id>`), four at a time, instead of `/metadata/search` (which waits for every provider, 10–16 s on the test server): results appear as each provider answers and a slow or failing provider never blocks the rest; its chip shows the failure. The route also stores the provider's on/off switch for the account (it is the same handler as the switch), so the app only calls it for providers that are already on and always sends `value: true` — it never changes the account's provider choice. Switched-off providers are listed as "not searched".
- `POST /metadata/provider` without an id (the documented "set all" route) crashes on CWA 4.0.8 (the handler requires the provider name); not used.
- Tag names from providers that contain commas get ";" instead (a comma would split them on the server).
- Covers in the comparison are loaded directly from the provider's public URL by the app for the preview (pixel sizes); the actual replacement is fetched by the server (cover-from-URL path), as in Phase 3.
- UI tests stub the providers with `COLOPHON_UITEST_METADATA=<json>` (the server's result format; debug builds only); saving still goes to the test server. `test-server/uitest_cleanup.py` (run by `scripts/test-ui.sh` after every run) removes the stub publisher if a run is interrupted.

### 4b Needs-attention queue: done

- **Rules** (`LibraryStore/Attention.swift`, SQL over the local index, so counts work offline and stay live): no cover; no description (empty, or only empty paragraphs/line breaks); no tags; no series; no identifiers; no language; no publisher; no publication date (missing or calibre's placeholder year 101); unknown author (none, or "Unknown", "Unknown Author", "Anonymous Author", "N/A"); title looks like a file name (ends in a book extension, or words joined by underscores with no spaces).
- **Unknown is not missing.** Identifiers load on demand: a book counts as missing identifiers only when `bookEnrichment.identifiersAt` is set and it has none (an ISBN from the listing counts as an identifier). Publication dates arrive with the details enrichment: a book counts only when `detailsAt` is set. Books not loaded yet are counted separately ("25 not loaded yet" under the rule) and never listed as missing.
- **Screen** (Settings → Needs Attention, and the top of Recently Added): rules with live counts, dismissed and not-loaded counts; Choose Rules switches rules on or off and includes archived books (off by default), per device in `UserDefaults`. "No series" and "no publisher" are off by default (many books are standalone or have no publisher on purpose).
- **Inside a rule**: the shared collection screen (search, sort, filters, layout, row actions) with Fix One by One and Dismissed (n). The fix flow shows one book with what is missing (and its other problems), Fetch Metadata, Edit, Cover (for the cover rule), Skip, Dismiss and Open Book. The queue is the rule's books when the flow starts, newest first; books that start matching later join the end. The live query decides what is still open, so a book fixed anywhere (editor, Fetch Metadata, a sync) leaves the flow and it moves on with a "Fixed" note. Skip lasts for the flow; Dismiss is stored (table `attentionDismissal`, schema v2) and undone from the rule's Dismissed list (Restore, or swipe). Dismissals are per rule, survive syncs, are dropped with the book and on sign-out.
- **Placement**: four tabs kept. Recently Added starts with a "Needs Attention · N books to look at" row (distinct books under the enabled rules) and its missing-metadata legend became links to the matching rules; Settings has a Library → Needs Attention row. Chosen because Recently Added is where new uploads with gaps show up, and Settings is where people look for maintenance tools.
- Book detail and the fix flow share `EditingPresenter` (editor, Fetch Metadata and cover sheets, with Apply and Review chaining into the editor).

### 4c Bulk edit: done

- **Selection** (`BookSelection`, Library and Recently Added): enter with the Select toolbar button or Select in a row's context menu; tap toggles; "Select Through Here" in a row's context menu selects the range from the last tapped book in the current order; Select All takes the ids of the whole current query (search, filters, sort) from the local index without loading rows. Rows that leave the query (a sync, a filter change) leave the selection. The bottom bar shows the count, Select All / Deselect All, Actions and Done; the tab bar hides while selecting.
- **Actions**: add tags, remove tags, set series (optionally numbered 1, 2, 3 … in selection order), set author, publisher, language, add to / remove from a shelf, mark read/unread, archive/unarchive, Send To (4e). Each asks for its value, then confirms exactly what will change ("Add tag "X" — 34 Books", with an explanation of what is replaced and what is kept).
- **Jobs** (`LibrarySync/BulkJob.swift`, `App/Features/Bulk/BulkJobCenter.swift`): one book at a time through the Phase 3 pipelines, bounded concurrency, continuing past failures. Metadata: a fresh snapshot of the book (`/ajax/book/<uuid>` + listing, no form), the change applied, `FullFormProtector`-style preflight, then `BookEditor.save` (single-field routes, verified by re-reading, never retried). Read/archive: `BookEditor.set` (toggle-aware, verified). Shelves: `ShelfEditor.add/remove` (verified via the shelf feed). Outcomes: changed, already set (nothing to do), refused with the reason (the pipeline would damage data, e.g. a comma tag), failed with the message. The job sheet shows progress, Cancel (stops dispatching; books in flight finish), and a summary grouped as "Not Changed, to Protect Data", "Failed" and "Changed", with Retry Failed (failed books only; refused ones are not retried).
- **Survival**: each job is journaled after every book (App Group `Library/Application Support/Colophon/BulkJobs`, the last 20 seen jobs kept). Hiding the sheet leaves the job running (a background task asks for time when the app goes to the background). A finished job the user has not seen is shown on the next foreground; a job found running at launch (the app was killed) is reported as interrupted with what completed and can be resumed for the books not done.

Decisions (4c):

- **No server bulk routes.** `/ajax/editselectedbooks` replaces tags and cannot clear fields (forbidden for metadata), and the bulk read/archive routes toggle (Phase 0); every action is per book.
- **Concurrency 2** for metadata and read/archive, **1** for shelves (shelf add/remove re-reads the shelf feed; parallel writes to one shelf would make verification race). Measured on the local test server (Simulator, iPhone 18 Pro): 34 books add tag 9.9 s (3.4 books/s), remove tag 9.2 s (3.7 books/s); 2 books ≈ 0.65 s. Logged under subsystem `com.jackabee.colophon`, category `BulkJob`. Higher concurrency was not tried against the owner's server; 2 keeps the single-worker CWA responsive for other clients.
- **Remove tag on a book without it** is "already set", not a refusal. Adding a tag to a book with a comma tag is refused (a tags save would split it).
- **Range selection** is "Select Through Here" in the context menu rather than a drag gesture: dragging conflicts with scrolling in a lazy grid, and the menu works the same in grid and list and with VoiceOver.
- **Select** sits at the leading edge of the Library toolbar (only when the query has books); Recently Added has its own.
- UI tests dismiss a job report left by an earlier interrupted run (`openLibraryList`). `uitest_cleanup.py` removes the bulk test tag using the exact tag list and leaves (and reports) any book with a comma tag.

### 4e Send To: done

- **Where**: book detail (Send), every book row's context menu (Send To…), and the bulk Actions menu (first item). One sheet lists the destinations; those that cannot be used are shown disabled with the reason; Kobo is hidden when the server has no Kobo sync.
- **Apple Books or another app**: downloads the best format (EPUB, then PDF, then the rest in a fixed order) and opens the system share sheet (Apple Books is one of its targets). Several books: at most 10 at a time ("Share up to 10 books at a time" otherwise), and a confirmation when the total is over 100 MB. Temporary files are removed when the share sheet closes; a completed share is recorded.
- **E-reader** (e-mail through the server): `POST /send/<id>/<format>/<convert>` with the best option the book page offers (a file as it is before a conversion; EPUB first). The server either refuses at once (reason shown: SMTP not set up, no e-reader address) or queues a task; the app then follows `/ajax/emailstat` (every 3 s for up to 3 minutes, and again on each foreground) and shows "Queued…", "Sent by the server" or "Failed: <server error>". Never retried. Several books run as a bulk job (one at a time) with the usual confirmation, progress and summary.
- **Kobo**: adding to a shelf that syncs to Kobo (`ShelfEditor.add`). The profile (`/me`) says whether Kobo sync exists and whether it is for the whole library ("Your whole library already syncs to your Kobo", disabled) or selected shelves (each own shelf's edit form says whether it syncs; none → disabled with how to turn it on; one → that shelf; several → a menu). **Unverified**: the test server has Kobo sync off; covered by stubbed app tests and parser tests only.
- **Recent Sends**: a local history (newest 50, JSON file in the App Group, erased at sign-out), the latest five in the sheet and all in Settings → Recent Sends.

Decisions (4e):

- **SMTP state is learned from a refusal.** CWA 4.0.8 shows the send dialog (and its formats) whether or not SMTP is configured (checked with fake SMTP on and off), and a non-admin cannot read the mail settings. A send with SMTP unset is refused at once and queues nothing, so the first attempt is harmless; after it the e-reader destination is disabled with the reason for the session, with "Check Again". A bulk send stops contacting the server after the first such refusal (the remaining books are reported refused with the same reason).
- The format is chosen automatically; a menu of the server's options appears only when there is a real choice (no EPUB as-is, and more than one option, e.g. PDF or a MOBI conversion).
- The plain `/send/…` route sends to every address on the profile; `/send_selected` (choose addresses, add one-off addresses) is not used.
- E-mail tasks are matched to sends by book id and account, excluding tasks already on the list before the send and tasks claimed by another send (oldest first).

### 4d Upload from the share sheet and Files: done

- **App**: Library toolbar Add Books (shown when the account has the upload role): choose files (EPUB, PDF, MOBI, AZW/AZW3, KEPUB, FB2, CBZ/CBR/CB7, DOCX, ODT, DJVU, LIT, PRC, TXT, RTF; the server decides what it accepts) from Files; book detail Add Format adds a file to that book. Settings → Uploads lists uploads with their state: waiting, uploading (progress), accepted, "In your library as <title>", format added, or failed with the server's reason (Retry for failed uploads while the staged file exists; Clear Finished). The list also appears in the Add Books sheet.
- **Share extension** "Add to Colophon" (`ShareUpload`, up to 20 files): signs in with the account the app stored in the shared Keychain group and the App Group cookie storage (no separate login when the session is alive), stages the files in the shared inbox, starts background uploads and closes. The app picks up the results on the next foreground.
- **Transport**: `UploadKit` writes the multipart body to a file (1 MB chunks, so large files never sit in memory) and uploads it with a background `URLSession` (continues when the app or extension is suspended). The answer is parsed into accepted / format added / refused; a refusal fetches the flashed reason from `/me`. After an accepted upload the app runs quick syncs every 2 s (up to 90 s) and pairs each upload with the lowest new book id above the highest id it knew when the upload started.
- Measured on the test server: a generated EPUB was in the library about 1 s after the upload answered; the UI test (choose, upload, wait for "In your library as", search for it) takes about 25 s including launch and sign-in.

Decisions (4d):

- **One background session per process** (`…upload.app`, `…upload.extension`), sharing the App Group container. Two processes must not own one session identifier; the app reconnects to both through `handleEventsForBackgroundURLSession`.
- **The inbox is plain files in the App Group** (`Colophon/Uploads`: a JSON item, the staged file and the body), not GRDB: the extension never opens the library database (avoids two-process SQLite locking and the 0xdead10cc termination for a suspended process holding a lock).
- **Never retried automatically.** An upload is a write that creates a book; a timeout or lost answer may still have created it. Retry is the user's choice and is offered only for failures.
- **A fresh CSRF token right before each upload** (a background upload may start long after the last page; a stale token is a 400 that a background task cannot recover from).
- **Matching by id, not title**: CWA may rename the book from the file's metadata and converts on ingest, so the title of the file is not reliable; ids are increasing. If two clients upload at the same moment the pairing can be wrong, so the row says "In your library as <title>" from the server's listing, which the user can check.
- **Quick sync now notices deletions made elsewhere.** The full UI suite showed that a book deleted on the server (the upload test's clean-up) stayed in the local index until the daily full sync, and a later bulk job reported it "no longer on the server". Quick sync still never deletes, but when the server lists fewer books than are stored it asks for a full sync, whose complete pass removes them (`quickSyncAsksForFullSyncWhenBooksWereDeletedElsewhere`). A deletion and an addition between two syncs cancel out and are still left to the daily full sync. UI tests now wait for the launch sync before acting and close a job report left by an earlier failed run in every tour.
- Test uploads are deleted with the admin account (`/ajax/delete` needs admin); the editor account the app uses cannot delete, and the app has no delete feature (no bulk delete, as required). UI tests use a generated EPUB (`COLOPHON_UITEST_UPLOAD=1`, debug builds) because XCUITest cannot drive the Files picker reliably.
- **Unverified**: the share extension end to end (it builds, is embedded at `Colophon.app/PlugIns/ShareUpload.appex` with the App Group and Keychain entitlements, and shares all upload code with the app path that is tested); a real device with the app suspended in the background; files over ~100 MB.

## Phase 4 summary

Order built: 4a, 4b, 4c, 4e, 4d (as prioritised). Visual review of the comparison screen, Send To and Add Books in light, dark and accessibility text sizes; fixes: card backgrounds that vanished in light mode, switches misaligned with two-line headers, raw HTML in description previews, bottom-bar buttons wrapping word by word at accessibility sizes (now stacked). Screenshots: `~/Library/Mobile Documents/com~apple~CloudDocs/Agents/Screenshots/colophon/phase4-*.png`.

### What Phase 5 must know

- Every write still goes per book through `BookEditor` / `ShelfEditor`; new bulk actions are a `BulkAction` case plus an operation in `BulkJobCenter.operations`.
- Shared state between app and extension lives in the App Group (cookies, login attempts, upload inbox, bulk journal, send history); the Keychain account is in the shared group. Anything new the extension needs must go there, never into GRDB.
- UI tests rely on debug-only stubs (`COLOPHON_UITEST_METADATA`, `COLOPHON_UITEST_UPLOAD`) and on `test-server/uitest_cleanup.py` after every run.

### Risks for Phase 5

- **Real server unknowns**: SMTP, Kobo sync, reverse proxy/session protection and comma tags on the owner's server are unanswered (open questions below); e-mail delivery and Kobo are tested only with stubs.
- **Background uploads on a device**: background session scheduling, launch-for-events and the extension's memory limit are only exercised in the simulator; very large files and slow networks are untested.
- **Concurrent writers**: bulk jobs and uploads assume nobody else edits the same books at the same time; the pipeline detects conflicts per field but upload-to-book pairing by id can mis-pair with simultaneous uploads from other clients.
- **Login rate limit**: each extension launch with an expired session spends a login; many shares in a short time could hit 3 per minute.
- **CWA can get into a state where edits are partly lost.** Twice, after a full UI run, the test server logged `ERROR {cps.services.worker} This session is in 'prepared' state` (with SQLAlchemy flush warnings in `editbooks.py`) a few seconds after the upload test's admin delete; from then on, until a restart, `checkT=false` title edits recomputed the sort and removing an identifier through the edit form was ignored. The contract tests caught every difference (the re-read verification works as intended) and their restore left one stray identifier, fixed by hand (snapshot back to 0 differences). Not reproduced in isolation (upload, then delete at 0 s and 20 s) or in the final full run. The app never deletes, but the owner's other clients and CWA's own background tasks can trigger it; Phase 5 should treat repeated "saved but not as sent" results as a sign of a server needing a restart and say so.
- **CWA upgrades**: the send-dialog markup, `/ajax/emailstat` codes and the upload flash are HTML scraping; a CWA update could change them (fixtures pin 4.0.8).

## Phase 5: Later

Built in the listed order; one commit (or two) per item. Every item: done.

| Item | State | Verified by |
|---|---|---|
| 1 Offline hardening | done | unit tests (reachability machine, transport, cover store/job, cold offline launch, gated bulk jobs); UI test `OfflineLaunchTests` |
| 2 Custom columns | done | unit tests (rules, store, editor pipeline); contract tests round-trip and clear every type; UI test `CustomColumnEditTests` |
| 3 Admin panel | done; duplicate resolution **preview-only** | parser tests on recorded fixtures; contract test (`AdminContractTests`, admin account); UI test `AdminPanelTests` (admin sees it, editor does not) |
| 4 ISBN scan and wishlist | done | ISBN and wishlist store tests, lookup model tests; UI test `ScanWishlistTests` (simulated scan); manual lookups on the simulator |
| 5 iPad | done | navigator tests; UI test `IPadTourTests` on iPad Pro 13-inch (M5) |
| 6 System integration | done | unit tests (deep links, Spotlight with a fake index, widget snapshot writer, book search); widget, deep links and widget tap checked on the simulator |

### 1 Offline hardening

- **Server unavailable is its own state**, distinct from signed out. `ReachabilityMachine` (pure, tested) drives `ServerReachability`: after a connection failure requests fail fast, a `/health` probe with backoff recovers on its own, and **no login is attempted** while the server cannot be reached (logins are rate limited). "You're offline" (no network) and "Server unavailable" (network, no answer) are worded differently.
- **Banner** (`ServerUnavailableBanner`: "Checking the server…", "You're offline" or "Server unavailable", what still works, and Retry for an unavailable server), pinned below the navigation bar of each tab root. It sits inside each navigation stack, not over the `TabView`, because an overlay covered an active search field. It is not shown on pushed screens; there, each write control carries the reason it is disabled. The "Sync failed" line is hidden while the server is unavailable (the banner says it).
- **Writes are gated, never queued.** Edit, cover, read/archive, shelves, Send To, uploads and Fetch Metadata are disabled with the reason. A running bulk job pauses at a gate and resumes on recovery; uploads are held and start on recovery. There are still **no queued offline metadata edits**.
- **Keep Covers Offline** (Settings → Offline, off by default): pre-caches list-size thumbnails with an estimate first, Wi-Fi only by default, resumable; usage and Clear Caches in Settings.

### 2 Custom columns

- Every kind CWA exposes (enumeration, integer, decimal, yes/no, rating, date, long text/HTML, text, multi-value text) is read from the edit form, shown on detail by its definition, edited with a control per type and saved in the same verified pipeline as the built-in fields (conflict check, validation, route, re-read, write-through). Failed columns stay dirty and are named in the summary.
- Filters for enumeration, yes/no, text and rating columns. Definitions are stored (schema v3) and ordered by column number. Nothing appears when the server has no custom columns.

Decisions (2):

- **Series-like custom columns are not supported**: CWA 4.0.8 excludes them from the edit routes (`cc_exceptions`).
- **Multi-value text columns are inferred** from the listing join (a bare comma), because the listing does not say which columns are multi-value.
- **Definitions come from one edit form**, which needs the edit role. Viewers see values with their labels but cannot filter or edit by type.
- **The route stores invalid values** (bad enum values, non-numbers, unknown columns all "succeed"; contract tests show it), so the app validates first and the re-read verifies.
- A needs-attention rule per custom column was not built: `AttentionRule` is a closed, persisted enum, and opening it up is a migration for a later phase.
- UI test note: the first tap on a segmented control while a number field is editing may only end the editing; the test taps again.

### 3 Admin panel

Settings → Server Administration (and in the iPad sidebar), shown only when the account has the admin role: library refresh with its messages, server tasks with progress, ingest/convert/EPUB-fixer status, server version and counts, CWA's own HTML admin pages in an in-app Safari view, and duplicates (status, scan, side-by-side groups, dismiss and restore, and a resolution preview for each strategy).

Decisions (3):

- **Duplicate resolution is preview-only, as allowed by the brief.** `POST /duplicates/execute-resolution` has no group parameter: it resolves **every** undismissed group at once and deletes books. Resolving a single group would need temporary dismissals of all the others, which races with scans and ingest, and that cannot be made safe. The behaviour was read from the source and the preview, never called; the app has no path that calls it.
- Dismissals are per user and the server does not list them, so the app remembers what it dismissed (UserDefaults) in order to offer Restore.
- The statistics and settings pages open in `SFSafariViewController`, which shares no cookies with the app, so the user signs in again there. Re-implementing them natively was not worth the scraping.
- UI test: a late iOS "Save Password?" prompt swallowed a tap, and a lazy Form had not created off-screen rows. The test waits for the prompt and checks visible elements.

### 4 ISBN scan and wishlist

- **Scan** with VisionKit's `DataScannerViewController` (EAN-13) or type the ISBN (ISBN-10 or 13, validated, normalised to ISBN-13; codes outside 978/979 are rejected as not books). The simulator has no camera; the sheet says so and offers the field.
- **Lookup**: if the library has the ISBN, the book is shown ("In Your Library"). A same-title, same-author book with another or unknown ISBN is shown as "Possibly In Your Library (another edition?)". Otherwise the server's active metadata providers are queried in parallel with the ISBN-13 and the first record that carries the ISBN wins. If the lookup fails, the title can be typed.
- **Wishlist tab** (a fifth iPhone tab; a sidebar place on iPad): Wanted and In Your Library sections, search (title, author, ISBN, note), note per item, share as text, remove (swipe, context menu, detail). Stored in the App Group database (schema v4), **kept across sign-out** (it is the user's own data; links to library books are dropped).
- **Acquisition**: after each sync, wanted items whose book has arrived are marked acquired.

Decisions (4):

- **Acquisition rule (changed during the visual review).** An ISBN match always counts. A title-and-author match counts for a wish without an ISBN. For a wish with an ISBN, it counts only when the book entered the library after the wish was made. Before this change, adding a wish after the "possibly in your library" warning marked it acquired at once, although the user had just said they want another edition. ISBN identifiers are stored only for books whose detail an editor has opened, so new arrivals still need the title match.
- ISBN hyphenation adds only the prefix ("978-…"): full range tables are a data file the app does not need.
- Provider covers load from https URLs only.
- UI tests use a simulated scan (`COLOPHON_UITEST_SCAN=<isbn>`, or `-ColophonSimulatedScan`, debug only) and stubbed provider results.

### 5 iPad

- **Regular width** uses `NavigationSplitView` (`AdaptiveRootView`; compact width keeps the tabs). Sidebar: Library, Recently Added (badge), Needs Attention, Wishlist (badge), Uploads; Shelves with each shelf inline (counts, drop target), magic shelves, New Shelf and Manage Shelves; Server Administration (admins); Settings.
- **Drag and drop**: drag books (exported type `com.jackabee.colophon.book`, with the title as text) onto a sidebar shelf to add them, using the verified `ShelfEditor.add`. Book files dropped on the window are uploaded.
- **Keyboard**: ⌘1–6 places, ⌘, Settings, ⌘R Sync, ⌘O Add Books, ⇧⌘N New Shelf, ⇧⌘B Scan ISBN. Pointer hover lifts grid cells. Sheets use form or page sizing. Book detail shows two columns (actions and description | details, formats, identifiers) when the width is at least 860 points and the text size is not an accessibility size.
- `AppNavigator` holds the current place for the tabs, the sidebar and deep links.

Decisions (5):

- **One navigation stack in the detail column.** Tab roots take `embedsStack: false` in the sidebar; nested stacks in the detail column failed to switch places.
- **Keyboard shortcuts are hidden view-level buttons**: SwiftUI `Commands` shortcuts did not fire on the iPadOS 27 simulator, even without a disabled state.
- The file-drop delegate ignores in-app book drags; otherwise a book's text representation matched and left the drop overlay stuck.
- Sidebar badges must come before `.tag` (after it, selection broke).

### 6 System integration

- **Widget** "Recently Added" (`com.jackabee.colophon.Widgets`; small: newest book; medium: three; large: six with covers). After each sync the app writes a JSON snapshot and small JPEG covers (at most 300 px, from the server's small cover) to the App Group (`Colophon/Widget`). It reloads the timelines only when the snapshot changed. Tapping opens the book. Signing out writes a signed-out snapshot (no titles left on the home screen).
- **Spotlight**: unarchived books (title, authors, series, tags), domain `com.jackabee.colophon.books`, indexed in batches of 500. It is skipped when a fingerprint of the indexed fields is unchanged, and deleted on sign-out. A result opens the book.
- **App Intents** (run in the app process through `IntentContext.model`): Search Library, Get Recently Added, Open Book, Mark as Read, Mark as Unread, Add to Shelf, Send to E-reader, Upload File. There is a Book entity (search by title or author) and a Shelf entity, and App Shortcuts phrases. Writes go through the same verified pipelines and need a signed-in account and a reachable server.
- **Deep links** `colophon://`: `book/<id>`, `shelf/<serverID>`, `shelf/magic/<id>`, `library`, `recently-added`, `needs-attention`, `wishlist`, `shelves`, `uploads`, `settings`. Links only navigate; none of them writes.

Decisions (6):

- **Send to E-reader asks for confirmation** every time (each run e-mails a book); the other write intents do not, because they are reversible.
- Mark as Read and Mark as Unread are two intents (clearer Siri phrases than one with a parameter).
- Shelf links use the server's shelf id, which is stable across re-syncs.
- On iPhone, a book link opens over the current tab when that tab is Library, Recently Added, Wishlist or Shelves. From a place pushed inside another tab (for example Needs Attention under Settings), it switches to Library, because two item-driven destinations on one stack did not show the book. On iPad it opens over the current place. Signing out resets the navigator to Library.
- Spotlight items carry no thumbnails, which keeps the index small and fast; the widget has its own covers.
- Widget and Spotlight updates are skipped in unit-test hosts and for synthetic libraries.

### Visual review

Reviewed iPhone light and dark, the largest accessibility text size, iPad portrait and landscape (light and dark), the scan sheet and lookup result, and the widget (gallery sizes, home screen light and dark). Fixed during the review:

- the cramped large widget;
- the wide gap in the wishlist's "In library" badge;
- the acquisition rule above;
- from the full UI run: `LargeLibraryScrollTests.testScrollGrid` failed once. A fast scroll that started while the grid was loading landed as a tap and opened a book. The test passed 4 of 4 times on its own. The likely cause was the Phase 5 drag modifier: it switched on when a row loaded, which replaced the cell under the finger. It is now always attached, keyed by id. The scroll tests then passed 2 of 2, the iPad drag tour passed and the full suite was re-run (results below).

Screenshots are in `~/Library/Mobile Documents/com~apple~CloudDocs/Agents/Screenshots/colophon/phase5-*.png`.

### Test results (end of Phase 5)

- `make test`: passes.

  | Suite | Tests |
  |---|---|
  | App unit tests | 147 |
  | CWAClient | 138 |
  | LibraryStore | 82 |
  | LibrarySync | 67 |
  | UploadKit | 4 |

  The package suites also pass on the simulator. The 23 CWAClient contract tests compile into the host run and skip without the test server's settings.
- `make test-contract`: 23 CWAClient and 3 UploadKit/admin tests pass, run before and after a server restart.
  - The library snapshot (`test-server/snapshot.py`) shows 0 differences from the baseline before the run, after the full UI suite and after the final contract run.
  - One `This session is in 'prepared' state` worker error appeared after the upload contract test's admin delete. It is the known Phase 4 pattern; no edit was affected and the snapshot was clean. The server was restarted and the contract tests re-run cleanly.
- `make test-ui` (iPhone 18 Pro): 16 tests, 0 failures, 1 skipped (the iPad tour, which skips on iPhone); 22 minutes.
- iPad: `IPadTourTests` passes on iPad Pro 13-inch (M5).
- Extensions: `Colophon.app/PlugIns` contains `ShareUpload.appex` and `Widgets.appex`.

### Deviations from the brief (Phase 5)

- Duplicate resolution is preview-only (allowed by the brief when the route cannot be verified safely; it cannot be scoped to one group).
- Keyboard shortcuts are view-level buttons, not a menu-bar `Commands` group, so they do not appear in the iPad ⌘ shortcut overlay.
- No needs-attention rules per custom column.

### Unverified (Phase 5)

- **The camera scanner**: the simulator has no camera; scanning is covered with a simulated scan, and VisionKit's scanner itself has not run on a device.
- **App Intents from Siri or Shortcuts**: the intents build, their logic is unit-tested and the entities are tested, but they were not run from the Shortcuts app or Siri.
- **Spotlight results in the system search UI**: indexing is unit-tested with a fake index; continuing from a result uses the same path as a deep link but was not tapped in Spotlight.
- **Widget on a device** and its refresh budget (the timeline asks for hourly reloads; the app reloads after a sync that changed the list).
- **Drag and drop with a real pointer and keyboard**: covered by the iPad UI test (touch drag) and simulator keyboard.
- **Admin pages in Safari**: open, but signing in there was not exercised.
- **Duplicate resolution**: never executed (by design).

### Known issues (Phase 5)

- The wishlist lives on one device. It is in the App Group database, not synced through iCloud or the server.
- In a ranked lookup, a provider can return a record whose title is in another script (the test server's Douban provider answered one lookup). The first record that carries the ISBN wins, whatever its language.
- At the largest accessibility text sizes, wishlist and library rows keep the cover beside the text, so long titles wrap word by word. This is readable but long.

### What Phase 6 must know

- **Wishlist extension point**: `App/Features/Wishlist/WishlistExtensionPoint.swift`, marked "PHASE 6 EXTENSION POINT". Implement `WishlistFinder` (id, title, image, `isAvailable`, `find(WishlistQuery)`) and append it to `WishlistFinders.registered` (e.g. from `AppModel` once a Shelfmark connection exists). Every finder then appears as a button on the ISBN result screen and on a wishlist item, with the ISBN, title and authors. When a requested book arrives in CWA, the normal sync marks the wish acquired. A newly added book matches by ISBN or by title, because its `dateAdded` is after the wish.
- **Settings and admin structure**: `SettingsView` is one `Form` with these sections:
  - Account (server, user, version, permissions)
  - Library (Needs Attention, Recent Sends, Uploads)
  - Server Administration (admins only; `AdminView` + `AdminModel`, made by `AppModel.makeAdminModel()`)
  - Offline (`OfflineSettingsSection`)
  - Sync
  - Sign Out

  A Shelfmark section belongs between Library and Server Administration, as a "Connections" or "Shelfmark" section with its own sign-in screen. On iPad the same places are sidebar rows, and `pushesPlaces` lets the iPhone push them from Settings.
- **A second server connection**: everything is single-server today. The pieces are:
  - `AppModel.session` (client + sync engine)
  - `AccountStore` (one Keychain item in the shared access group)
  - App Group cookie storage shared with the share extension
  - `ServerReachability` (probes CWA's `/health`)
  - `LoginRateLimiter` (per username)

  Shelfmark needs its own Keychain item (a different `account` key), its **own cookie storage** (never the CWA one: different session protection), its own reachability instance and its own transport and User-Agent rules. Signing out of CWA must not sign out of Shelfmark unless the user asks. Keep it out of the GRDB library database except for wishlist links.
- **Sidebar place for Shelfmark**:
  1. Add `AppNavigator.Destination.shelfmark`, with a sidebar row in the first section after Wishlist (`SidebarRootView`; give it the id `sidebar.shelfmark`), and keyboard shortcut ⌘7.
  2. Add a `DeepLink` case `shelfmark`.
  3. On iPhone there is no room for a sixth tab. Reach it from the Wishlist tab's toolbar and from Settings (`pushesPlaces`).
- Navigation: always go through `AppNavigator.open(_:)` / `openBook(_:)`; deep links, Spotlight, intents and the widget already do.

## Phase 6: Shelfmark

**Removed from the app on 2026-12-10** ([Shelfmark removed](#shelfmark-removed-optional-tabs-and-swiping-between-tabs-2026-12-10)). This section, and what Phase 7 and the later sections say about Shelfmark, the `SHELFMARK` flag, the Store build and `make build-store`, describe code that is now only in git history (up to commit `e877aea`).

Built against a disposable **Shelfmark v1.8.0** server (`colophon-shelfmark-test`, lite image, `127.0.0.1:18084`, devctl-managed; `docs/TEST_SERVER.md`). Not against the owner's server. **No release source was ever enabled** and no book was downloaded: the test server has Open Library metadata only.

| Item | State | Verified by |
|---|---|---|
| 1 Spike, fixtures, API notes | done | `spike/shelfmark_spike.py` (live, redacted) → `Fixtures/shelfmark-1.8.0/live/`; `spike/shelfmark_synthetic.py` → `source-derived/` (26 files built from the v1.8.0 source); `docs/SHELFMARK_API_NOTES.md` tags every fact [live] or [source] |
| 2 `ShelfmarkClient` package | done | 69 unit tests (decoders on both fixture kinds, request builders, auth, HTTPS rule, policy, ordering, polling, tracker); 5 contract tests live (key and session auth, roles, metadata, request lifecycle restored) |
| 3 Settings connection | done | app tests (HTTPS rule, store, connect, remove); UI test `testConnectionSetupAndSearchMarksLibraryBooks` (live, API key) |
| 4 Search and get | done | app tests (matcher, In Library, ISBN fallback); UI tests (live search marks Pride and Prejudice; stub: releases grouped EPUB first → confirm → queue) |
| 5 Downloads and requests | done | app tests (poll only while visible or in flight, background pause, backoff 2 → 3 → 4.5 → 6.75 → 10.125 s; requester flow); requests list and admin actions on the stub; package tests on source-derived queue fixtures |
| 6 Hand-off into the library | done | app test (queue → complete → sync → arrived notice → highlight → Open Book; still-processing; failed with reason); UI test `testReleaseQueueCompletionOpensTheBook` (stub queue, **real** quick sync against the CWA test server, opens Frankenstein) |
| 7 Integrations | done | app tests (wishlist finder registered only while connected, scan offers it only for books not in the library, deep links); series button gated on `view_series` (absent on the test server, so not shown); `SearchShelfmarkIntent` builds, not run from Shortcuts |
| 8 Notices and distribution | done | entitlement note in Settings and in the download confirmation; `docs/DISTRIBUTION.md`; `make build-store` passes ("no Shelfmark symbols or strings", the Debug build has thousands) |

### Decisions (Phase 6)

- **Live vs fixtures.** v1.8.0 has no source that queues a plain direct URL, and every other source is a piracy-capable one the brief forbids. So release search → queue → download → ingest is covered by source-derived fixtures (package) and a DEBUG stub server (app and UI tests). Everything else (auth, config, policy, metadata, requests, activity, cancel/retry errors) was recorded live.
- **Lite image** (`shelfmark-lite`): no bundled browser, which only the Cloudflare bypasser for direct downloads needs.
- **Auth.** API key or username/password (built-in or CWA auth modes; OIDC/proxy modes are refused with a reason). The **API key needs https except on loopback** (localhost, 127/8, ::1); a password follows the app's CWA rule (plain http allowed, as ATS local networking allows). The connection screen says the key grants full admin. One Keychain item (`com.jackabee.colophon.shelfmark`, this device only, after first unlock) holds URL, method, key, password and custom headers.
- **Identity with the key**: `/api/auth/check` ignores the API key, so validation reads `/api/users/me/edit-context`. The key always acts as an admin.
- **Separate in-memory cookie storage per Shelfmark client**, never the CWA jar. The session cookie is re-issued on every response; the client re-logs in once on a 401.
- **What the account may do is decided up front** from `/api/request-policy` (`source_modes`, already resolved by the server) and enabled sources, because a release search returns 200 with empty lists even when the user may not download. Modes, most permissive first: download > request release > request book > blocked; admins bypass. If the server refuses a download with a policy error anyway, Colophon creates the request the server asks for and says so.
- **Compile-time exclusion.** The package's sources are compiled into the app under `#if SHELFMARK` (not linked), model types are prefixed `Shelfmark*` (they clashed with CWAClient names), and `Debug`/`Release` define `SHELFMARK`, `Store` does not.
- **Polling**: `/api/activity/snapshot` (queue and requests in one call) only while Downloads is visible or a download this device started is in flight, never in the background; 2 s ×1.5 to 30 s while nothing changes, longer after errors. Speed and ETA exist only in `status_message`, which is shown as sent. Watched downloads persist (UserDefaults) so a relaunch keeps following them; failed ones stay watched so a retry is followed.
- **Task ids**: the queued id is the release's `source_id`. Requesters see opaque `dl_…` ids for downloads that fulfil their requests; the tracker matches those by title when unique.
- **Hand-off**: on completion, a quick sync, then look for the book for 180 s with backoff (ISBN, then title and author; only books added since 10 minutes before the download started). Found → notice with Open Book (and Fetch Metadata when it scores on an enabled needs-attention rule) and a "Just arrived" highlight in Recently Added. Not found → "the server may still be processing it". Requests approved later are **not** followed by the hand-off; the normal sync and the wishlist pick them up.
- **Title matching** (shared with the Phase 5 wishlist): a semicolon now also starts a subtitle, so "Frankenstein" matches "Frankenstein; or, The Modern Prometheus".
- **Destination**: iPad sidebar row "Shelfmark" (⌘7, badge = active downloads); iPhone through the Wishlist toolbar and Settings (no sixth tab). Hidden unless connected. The Settings section sits **after** Server Administration so the admin row stays just below Library.
- **CWA sign-out also removes the Shelfmark connection.** Phase 5 suggested keeping it; but the Shelfmark UI hangs off the signed-in app, its hand-off needs the CWA library, and sign-out is how a device is handed over. Re-adding it is one form.
- **Series "Find Missing Books"** only when the provider has the `view_series` capability (Hardcover in v1.8.0). Free-text series searches were not reliable enough. Not shown on the test server (Open Library).
- **App Intent "Search Shelfmark"** opens the app on the search (no App Shortcut phrase, to keep the Store build's shortcut list identical); deep link `colophon://shelfmark/search?q=…`.
- UI-test stub mode (`COLOPHON_UITEST_SHELFMARK=1|requester`, or `-ColophonShelfmarkStub` for screenshots): the hand-off does not require a new arrival (its books are already in the test library) and the window is 20 s.
- Device tools: the iPad simulator was held by a stale `ipad` agent-device session from Phase 5 (idle since 05:40); it was closed to take the iPad screenshots.

### Fixed during Phase 6 testing and review

- The search field was hidden in the pushed Shelfmark screen on iPhone (now always shown).
- Toolbars read the connection state inside the toolbar builder and did not update after connecting; they now read it in the view body.
- The connection form now drops the keyboard when checking (it covered the tab bar after saving).
- Release rows were tinted entirely blue (now plain, with only the action word tinted); the In Library mark sat on top of placeholder cover titles (now below the cover); the book header stacks at accessibility text sizes; "Request This Book" is hidden after requesting.

Screenshots: `~/Library/Mobile Documents/com~apple~CloudDocs/Agents/Screenshots/colophon/2026-12-09-*-shelfmark-*.png` (iPhone light, dark and accessibility XL; iPad light and dark; admin and requester flows).

### Test results (end of Phase 6)

- `make test`: app unit 167 tests in 40 suites (20 of them Shelfmark), CWAClient 138, **ShelfmarkClient 69** (+5 contract tests that skip without the server), LibraryStore 82, LibrarySync 67, UploadKit 4; then the flag-off check (`make build-store`: Store configuration builds, no Shelfmark symbols or strings).
- `make test-contract`: CWAClient 23, UploadKit/admin 3, **Shelfmark 5** (key and session auth, roles, metadata, request create → list → cancel), all live against the local test servers.
- `make test-ui` (iPhone 18 Pro, iOS 27.2): 18 tests including the **2 Shelfmark tests** (live connection and search; stub queue → real sync → Open Book). The first full run had 3 failures: AdminPanelTests (the new Settings section pushed the admin row off-screen), and the editing tour and Send To, which inherited the admin session that failed test left behind. After moving the section, all three and both Shelfmark tests pass. iPad tour (`IPadTourTests`, iPad Pro 13-inch (M5)): passes.
- CWA test library: `test-server/snapshot.py --compare` against the end-of-Phase-5 snapshot: 0 differences after the full UI run and again after the final reruns (`.cache/phase6/after-all.json`). Shelfmark test server: no pending requests or queued downloads; 3 cancelled requests (they cannot be deleted in v1.8.0).

### Unverified (Phase 6)

- **A real download through Shelfmark into CWA's ingest folder**, and how long CWA takes to ingest it (the hand-off waits 180 s, then says it may still be processing).
- **Queue JSON from a real download** (`status_message` wording, progress values, `dl_` ids for request fulfilment): source-derived only.
- **Release results from real sources** (field shapes per source, `extra`, sizes, languages): source-derived only.
- **OIDC / proxy auth modes**: refused by design, not tested.
- **Hardcover series** ("Find Missing Books"): `view_series` is source-derived; the button has never been shown.
- **Search Shelfmark from Siri/Shortcuts**: builds, not run.
- **Admin "Choose a Release…" fulfilment**: built on the fulfil route ([source]); with no sources on the test server it could only be checked on the stub (approve as requested / without download / decline).

### Known issues (Phase 6)

- Requests cannot be deleted in v1.8.0; the test server keeps 3 cancelled requests from the spike and the contract runs.
- The release list's text filter lives in the navigation-bar search field; on iPhone it appears after a pull-down.
- Downloads started on another device are listed but not handed off on this one (only this device's watched downloads are followed).

## Phase 7: Real-server alignment and connection flexibility

The owner answered the open questions (below, described generically; no host, address or account name is recorded anywhere in the repository). Phase 7 makes the test servers match that configuration, closes the gaps it exposed (part A), then extends how Colophon connects (part B). Nothing in this phase contacted the owner's servers.

### Answered questions (owner's configuration)

- **CWA v4.0.8**: session protection **strong**; no reverse proxy or SSO; HTTPS through a Tailscale sidecar; standard form login. OAuth providers (GitHub, Google, generic OIDC) are configured but inactive; LDAP, reverse-proxy header login and magic link off; login rate limiter on; uploads on; anonymous browsing off.
- **Library**: 33 EPUB books, all English; 1 series; 15 tags, none with a comma; no custom columns; no half-star ratings. Two author names contain a comma. 27 books have no tags, 11 no description, 18 no identifiers, 32 no series; every book has a cover. Identifier types in use: isbn, amazon, mobi-asin, url, urn, guid.
- **Send to e-reader**: SMTP is not configured and the account has no e-reader address.
- **Kobo**: sync on server-wide; the admin syncs selected shelves only (one private Kobo shelf with one book); kepubify installed. Five magic shelves.
- **Shelfmark v1.8.0**: `AUTH_METHOD=cwa` with CWA's `app.db` mounted read-only; no API key; requests disabled; Open Library the only metadata provider; library check off. Downloads go to an incoming folder, then a ClamAV scanning gate, then CWA ingest: minutes, not seconds.

### A1 Shelfmark on Calibre-Web sign-in: done

- Test server: `AUTH_METHOD=cwa`, `CWA_DB_PATH=/auth/app.db`, the `colophon-cwa-config` volume mounted **read-only** at `/auth` (`test-server/create-shelfmark-container.sh --recreate` keeps volumes; the devctl start script refuses a writable mount). The API key stays set on the test server so the admin/key paths remain testable; the owner has none.
- Verified from source and live: `POST /api/auth/login` checks the CWA password hash in `app.db`; Shelfmark admin = CWA admin role; users are mirrored with `auth_source: "cwa"`; `/api/auth/check` reports `auth_mode: "cwa"`. Built-in Shelfmark accounts are refused. CWA's login rate limiter is not involved (Shelfmark has its own 10-failure lockout). With no key configured, `Authorization: Bearer` and `X-Api-Key` get 401 (throwaway container).
- App: the connection screen reads the auth mode and, for `cwa`, suggests **My Library Sign-In**: the CWA username and password are read from the Keychain each time the Shelfmark client is built (no copy stored, no cookies shared between servers). Without a stored CWA password (a future web or header sign-in) it falls back to a Shelfmark password.
- Decision: the API key method stays available (OIDC/proxy servers need it) but is no longer the default.

### A2 Author names with a comma: done

- Found: `/ajax/listbooks` and OPDS send calibre's stored form (`Martin Luther King| Jr.`), so the app showed and indexed `|`, and its save verification saw a mismatch after every author edit on such a book. Fixed in the parsers (`ListSplitting.authorName`); the edit routes already receive commas and split on `&` only, which the app respects.
- Test library: two generated EPUBs with comma authors, one sharing an author with the other (seed step 6b; snapshot `.cache/phase7/baseline-a2.json`, 36 books).
- Verified: list parsing, OPDS, `/ajax/book`, the edit form, autocomplete (local facet values; CWA's `/get_authors_json` also uses commas), filters (one facet value across two books), the single-field and full-form round trips (live contract test), the bulk "set author" job and the editor pipeline (fake server that stores `|` like CWA), and wishlist matching ("Du Bois, W. E. B." ≙ "W. E. B. Du Bois"; "King, Jr." ≙ "King Jr.").
- Decision: no store migration. A local library synced before the fix rewrites the affected books on the next sync (the listing hash covers the parsed author names) and prunes the `|` author.

### A3 Kobo: done

- Test server: Kobo sync on; the editor syncs selected shelves only, with one private "Kobo Reading" shelf holding one book (the owner's arrangement); admin and probe sync the whole library. Persisted in `seed.py` and tracked by `snapshot.py`.
- Verified live: shelf discovery (only the Kobo shelf reports the flag), "Send to Kobo" adds to that shelf (contract and UI test, restored), the option's visibility per mode (selected shelves → shown; whole library → shown disabled with the reason; server Kobo off → hidden, unit-tested), creating a shelf with the Kobo flag (contract and UI test), and the device side: the Kobo sync endpoint, called with the editor's device token, offers the added book as a new entitlement and withdraws it after removal (`test-server/kobo_sync_check.py`, part of `make test-contract`).
- Fixed: Send To kept a stale Kobo shelf list after a Kobo shelf was created or deleted in the app (now re-read on the next open). The shelf form's Kobo switch has an identifier and an explanation.
- The seed's admin "Favourites" Kobo flag never took effect (CWA ignores it while Kobo sync is off); it is now declared off.

### A4 Send to e-reader without mail settings or address: done

- The server refuses for missing SMTP before it looks at the address, so a refusal can never reveal both. The app now reads the login page without cookies: the "Forgot Password?" button appears only when mail is configured (and the login type is standard). With the profile's address list, the menu names exactly what is missing: mail settings, the address, or both ("Two things are missing …", the owner's case). Live-verified on the test server (no SMTP; probe has no address) and unit-tested for every combination; the bulk e-reader job refuses with the same reason.
- Decision: when only the login page suggests missing mail (the address is present), sending stays allowed with a caution, because LDAP login hides the same button; the server's refusal then makes it certain and disables the option until "Check Again".

### A5 Hand-off measured in minutes: done

- The fixed 180 s window is replaced by a persisted watch (`ShelfmarkImportWatch`): first check at once, then 20 s growing ×1.6 to 5 min; give up after a configurable time (Settings → Shelfmark → Wait for Import: 15 min to 4 h, default 45 min, chosen for a scanning gate plus ingest). It pauses in the background, resumes in the foreground (an overdue check runs at once), survives a relaunch, and resolves as soon as any library sync finds the book. The item stays visible as "Downloaded, waiting for the library to import" (notice and Downloads row); hiding the notice keeps the watch. The final message names the likely places to look (Shelfmark's incoming folder, the import log) and offers Check Again.
- Tests: pure schedule tests (ShelfmarkClient) and app tests with an injected clock for give-up timing, Check Again, background pause/foreground resume, relaunch and resolution by an ordinary sync.
- Decision: 45 minutes default. The owner said "minutes"; a scan of a large EPUB plus CWA's ingest and metadata fetch rarely exceeds a quarter of an hour, and 45 min leaves room without polling all afternoon (at most about 15 checks).

### A6 Strong session protection: done

- Found (live, `test-server/session_drop_check.py`, part of `make test-contract`): CWA treats a *remembered* session like "basic" even in strong mode, and Colophon always signs in with "remember me", so a change of network keeps its session. Without remember-me, a write from a changed client is answered with a redirect to the login page and never runs. Sessions still end for other reasons (expiry, logout elsewhere, a server whose secret changed), so the handling below stays. API_NOTES §2.2 is corrected and §2.2.1 describes the handling.
- Client: a lost session is detected on every route, including background uploads. One silent sign-in is shared by every request that hit the loss, only with a stored password and inside the login guard. Reads are sent again once. Writes are never replayed (`CWAError.sessionRenewed`), even when a rejected CSRF token was the symptom:
  - the editor's fresh re-read decides each field;
  - read/archived toggles are re-read;
  - a bulk job reports that book and goes on;
  - an upload is reported as "not sent; tap Retry".
- Fixed: a failed background upload used to delete its staged file, so Retry never appeared. Now only the request body is removed.
- Settings → Sign-In shows the sign-ins left (this minute and today) and the automatic renewals in the last 24 hours, with a calm explanation. Only from 3 renewals in 24 hours does it point to Session protection → Basic.
- Tests: drops mid-sync (a listing page read again after one login), mid-bulk-job, mid-save, on a toggle, mid-upload (in-process and the background request), concurrent reads and writes sharing one login, the stale-token path, the budget arithmetic and the decoding of attempts saved before the kind existed.
- Decision: no re-login is spent when a write meets an ended session beyond the one shared sign-in; the user repeats the change once the app says so. Replaying would be safe for most routes, but not for toggles, and the brief asks for verification over replay.

### B1 Several addresses per profile: done

- A profile has an ordered list of addresses, each with a label and its own headers. The first address that answers a quick unauthenticated probe (`/health`, 4 s, all addresses in parallel) is used. The choice is made again at launch (before the first sync), on every network path change, and whenever a request fails at the network level (through the reachability probe). See ARCHITECTURE "Connection model".
- Same-server check: before an address is first used, the app signs in there once and compares the version and the uuids of books it already knows. An address that leads to another library is never used; one whose server was upgraded is accepted and recorded. Checked addresses are remembered in the profile.
- Everything follows the active address: covers, downloads, uploads (including the background session's request), the share extension (it starts with the address the app last used), the widget snapshot and App Intents. Cover caches stay keyed by the profile's fixed host, so a switch does not refetch them.
- A switch is handled like a session that ended (A6): one shared silent sign-in, reads retried, writes not replayed. Logins clear only their own host's cookies, so returning to an address where a session already exists costs no login.
- Migration: the single URL and headers become the first, already-checked address. Legacy keys are still written. Shelfmark connections gained the same list (main URL plus alternates). There the identity is the sign-in mode and account, because Shelfmark has no library identity.
- Settings → Account shows the address in use. When it is not the first, a branch symbol and a note say so.
- Tests: the failover state machine (10), same-server decisions (5), probe classification and switching (6), migration and Keychain round trip, and the coordinator against hosts that are down or serve another library. The app also syncs end to end through the second address while the first is down, and Shelfmark chooses between addresses.
- Decisions:
  - The check needs one sign-in at the new address; it happens once per address.
  - With a browser or header sign-in (B3), an address without a session there needs the user. See B3.
  - A profile whose primary address was never checked is the sign-in address by definition.

### B2 Connection screen: done

- First sign-in: the main address (URL, username, password, its headers) gains **Test Address**. Below it, an **Other addresses** list: add, edit (URL, label, headers), remove, reorder (drag in edit mode), and "Use as Main Address" from the context menu. The account is created with every address; only the main one counts as checked.
- Settings → Account → Server opens **Server Addresses**:
  - the whole list in order, with "In use" on the active address and what the last round found for each (answers in N ms, name not found on this network, certificate not accepted, sent to sign in at a host, gateway refused, not CWA, leads to a different library);
  - add, edit and test, drag to reorder, swipe to delete (not the last address), and Check Addresses Now;
  - every change is saved and the choice is made again at once.
- Test (`AddressTester`, diagnosis in the pure `AddressDiagnosis`, unit-tested):
  - reachability, with latency;
  - security: HTTPS, or a plain-HTTP warning;
  - the CWA version: tested, untested or unsupported;
  - sign-in: an existing session is reused, otherwise one explicit login.
- Diagnoses named in plain words:
  - a name that does not resolve ("Turn Tailscale on" for `*.ts.net` and 100.64/10 addresses);
  - no answer;
  - an offline device;
  - a certificate that was not accepted;
  - a redirect to a sign-in host (SSO);
  - a gateway's 401/403;
  - a wrong path prefix (when CWA answers at the root, it says which part to remove);
  - not CWA;
  - wrong credentials;
  - too many sign-ins (with the time to retry);
  - password sign-in turned off on the server (naming the OAuth buttons and magic link it offers).
- UI test (`AddressTests`, live):
  - launches with an account stored in the Phase 6 format (migration, no sign-in screen);
  - adds `localhost` as a second address and tests it (signed in, plain HTTP pointed out);
  - breaks the first address, after which localhost is used, the library syncs through it and Settings says the first address didn't answer;
  - restores the first address (it is used again) and deletes localhost.

### B3 Sign-in with a web page or headers only: done

- Profiles have a **sign-in method**: Password (as before), **Web Page** or **Headers Only**. Stored as `signIn` in the Keychain item; profiles from earlier builds decode as Password. Only a Password profile hands credentials to the client (`StoredCredentialProvider` returns none otherwise), so the app never posts a login form for the others.
- **Web Page** (`BrowserSignIn.swift`): a sheet with a `WKWebView` on a **non-persistent** data store and the app's exact User-Agent (CWA's strong session protection ties the session to it). It opens the address; a gateway in front of it sends the page to its own sign-in host first. After each page load on the server's host, the page is checked for CWA's account link; then the cookies that apply to the host (CWA's session and the gateway's) are copied into the app's cookie storage and accepted only if the app's own `/me` request is signed in with them. No password is seen or kept. The cookies are also kept in the Keychain item and put back at launch when the cookie storage dropped them (cookies without an expiry date). Because covers, downloads, uploads (including the background session and the share extension) all use that one storage, the gateway's cookies go everywhere.
- **Expiry**: a web-page profile has no password to sign in with again. A lost session (CWA's, or a gateway redirect to another host, now classified as a lost session) makes the next sync ask: a "Sign In Again" sheet opens with the app's remaining cookies already in the page, so only what ended needs signing in (UI test: only the gateway step). Another account's session is refused.
- What a web-page profile cannot use, and the replacement: the OPDS feeds and `/ajax/book` need HTTP Basic (API_NOTES §2.4). Shelves come from the sidebar and shelf pages, and formats, sizes, rating and tags from each book's HTML page (`ShelfPageParser`, `BookPageParser`; the details pass uses them instead of `/ajax/book`; the OPDS pass is skipped). Publication dates stay as the listing gives them. Checked live against the feeds by a contract test.
- **Headers Only**: the address's headers sign every request in (CWA's "Allow Reverse Proxy Authentication" behind a gateway). Validated by fetching the account page (`/me`), whose account name becomes the profile's username. HTTP Basic routes are sent without an `Authorization` header, which CWA accepts with the header (verified live).
- **Detection**: Test Address suggests a method and the connection screen offers "Use …": an SSO redirect to another host → Web Page; a gateway's 401/403 → Headers Only; no password form on CWA's login page → Web Page; OAuth/OIDC buttons next to the form → Web Page is offered (the password still works). The address editor (Settings and the connection screen) tests with the profile's method.
- Tests:
  - unit: sign-in policies, cookie transfer into the storage covers and uploads use, other-host redirect = lost session, sidebar/shelf/book page parsers (CWAClient, 6); browser-mode sync enrichment (LibraryStore, 1); profile decoding, credentials per method, a web session syncing with no login and no Basic route, expiry → sign in again, another account refused, the browser check, header validation and the suggestions (app, 6).
  - contract (live): `test-server/header_login.py check` switches CWA's reverse-proxy header login on, checks pages, OPDS and an unknown name, and restores it; a Swift contract test signs in with the header alone while it is on; the HTML fallbacks match the OPDS feeds and `/ajax/book`. All part of `make test-contract`; the setting is restored even on failure (trap), and the test server keeps it off.
  - UI (live): `SignInMethodTests` — through `test-server/gateway_fixture.py` (a loopback stand-in for an SSO gateway: redirect to another host name, its own sign-in form, a cookie gate on every path including covers and downloads), the address test suggests Web Page, the user signs in at the gateway and on CWA's form, the library syncs; the gateway ends its sessions, the next sync asks, only the gateway step is repeated and the sync recovers. Header-only sign-in with CWA's header login switched on for the run. `scripts/test-ui.sh` starts and stops the fixture and restores the header setting.
- Decisions:
  - A web-page profile never posts the login form, even if the page it used was CWA's own form: there is no password to post.
  - Google refuses sign-in inside embedded web views; the footer says so. GitHub and generic OIDC work in the sheet (not verified against real providers).
  - A second address of a web-page profile needs its own session: the cookies are per host, so failover to an address the user has not signed in at ends in the "Sign In Again" sheet for that address. Header-only profiles fail over freely (each address has its own headers).
  - Header values are kept in the Keychain item (they may be gateway secrets), as before.
  - The fixture is started by the UI test script, not registered in devctl: it lives only for the run.

### B4 TLS: trust on first use, plain HTTP by acceptance: done (mTLS not done)

- **Trust on first use** (`CertificateTrustStore`, CWAClient): a certificate the system trusts is used as before and never pinned (public certificates renew every few months). One it does not trust is refused as `untrustedCertificate` until the user trusts it **for that address** (`host:port`) after seeing its subject and SHA-256 fingerprint in Test Address ("Trust This Certificate"). A different certificate later at the same address is refused as `certificateChanged`, with both fingerprints and a warning that someone may be intercepting; only "Trust the New Certificate…" behind a confirmation replaces the pin. Syncs, covers and downloads fail with that message meanwhile; the address list marks it.
- The pins are in the App Group's defaults (`CertificatePins.shared`), used by the app's transport (requests and downloads), the background upload session, the share extension and the web sign-in sheet.
- **Plain HTTP** to another machine needs "Use Plain HTTP" per address (connection screen and address editor), with what travels unencrypted. Loopback is exempt. An address without the acceptance is never probed or used (`plainHTTPNotAllowed`). Addresses stored by earlier builds count as accepted.
- **ATS**: `NSAllowsLocalNetworking` (as before) plus one exception domain, `ts.net` with subdomains, for plain HTTP inside Tailscale. No arbitrary loads. Explained in DISTRIBUTION.md.
- Tests: trust decisions with a real self-signed certificate (unknown → pinned, per address, changed with both fingerprints, forget, persistence) and the probe's mapping (CWAClient, 4); plain-HTTP rules, the connection screen's gating, failover skipping an unaccepted address, the diagnoses and notes (app, 4). Live: `test-server/tls_fixture.py` serves HTTPS with a throwaway self-signed certificate in front of the test server and can switch to a second one; a contract test sees the first contact refused with the certificate, trusts it, sends a request and a download, then is blocked after the switch until the new certificate is trusted (`make test-contract` starts and stops the fixture).
- **mTLS (.p12 client certificates): not done.** The brief puts it last and only if everything else is complete; visual review and the full runs come first. The trust store's challenge handler is where a client-certificate answer (`NSURLAuthenticationMethodClientCertificate` with an identity from an imported .p12 in the Keychain) would go.
- Decisions:
  - System-trusted certificates are not pinned. A pin would block every Let's Encrypt renewal (Tailscale's HTTPS certificates included); the system's validation is the stronger check there.
  - Pins are per address, not per profile: two profiles reaching the same `host:port` would share the decision, which is the same server.
  - Shelfmark's transport does not use the pins yet (its servers in this project use a public certificate or plain HTTP inside Tailscale).

### B5 Several profiles: not done (stretch)

- One profile per installation, as before. What is already keyed so a later phase can add profiles: cover caches and offline thumbnails by the profile's fixed `cacheHost`; certificate pins by address; addresses by UUID; the active-address record by address id.
- What is not: the Keychain item (`account`), the library database file and the App Group defaults (sync state, preferences) are one per installation. Profiles would need a profile id in the Keychain account name, one database per profile, prefixed defaults keys and a switcher that tears down the session, Shelfmark and the upload sessions. Not started, to keep the rest verifiable.

### Visual review (Phase 7)

Reviewed with the device tools on iPhone 18 Pro and iPad Pro 13-inch (M5), in light, dark and the accessibility-large text size:

- the connection screen with the SSO stand-in detected and Web Page suggested;
- the Web Page method and its sign-in sheet at the gateway;
- the "Sign In Again" sheet;
- the plain-HTTP acceptance (Done stays disabled until it is switched on);
- trust on first use and the changed-certificate block, against the TLS stand-in;
- on iPad, the address editor's diagnosis.

Nothing needed fixing. Two observations, left as they are:

- the segmented sign-in method picker does not grow with Dynamic Type (system behaviour);
- the gateway stand-in's own page is light in dark mode (it is server content).

Screenshots are in `~/Library/Mobile Documents/com~apple~CloudDocs/Agents/Screenshots/colophon/2026-12-09-phase7-*.png`.

### Test results (end of Phase 7)

- `make test`: passes.

  | Suite | Tests |
  |---|---|
  | App unit tests | 209 |
  | CWAClient | 190 (+30 contract, skipped in this run) |
  | ShelfmarkClient | 73 (+6) |
  | LibraryStore | 88 |
  | LibrarySync | 69 |
  | UploadKit | 5 |

- `make test-contract`: passes.
  - 30 CWAClient contract tests, plus the header-login test and the TLS test.
  - Header-login check, Kobo check and session-protection check.
  - UploadKit 3 and Shelfmark 6.
  - The Phase 7 code it covers has not changed since.
- `make test-ui` (iPhone 18 Pro): not one clean run.
  - The full runs found that the shared sign-in helper no longer reached Connect: the connection form is longer now (method picker, footers) and lazy. The helper now scrolls to Connect and Continue the way `SignInMethodTests` does.
  - The next full run passed 20 tests, skipped 1 (the iPad tour) and failed the last 2 (`SignInSmokeTests`, `UploadTests`) with "Too many sign-in attempts".
  - The day's runs had used up CWA's 40-logins-a-day budget. That budget survives a restart of the test server, so no further full run was possible today.
  - Re-run `make test-ui` once the limit resets, about ten hours later.
- iPad: `IPadTourTests` passes on iPad Pro 13-inch (M5), reusing a stored session.
- `make build-store`: succeeds. "OK: no Shelfmark symbols or strings in the Store build."
- Library snapshot: 0 differences from `.cache/phase7/baseline-a3.json` after the UI runs.
- Test servers: `colophon-cwa-test` and `colophon-shelfmark-test` are Ready in `devctl status`. The CWA one was restarted once through devctl; its volumes are kept.
- CWA's header-login setting is back to off.

## TestFlight 0.1 (1): crash on Fetch Metadata (fixed 2026-12-09)

- **Symptom**: the app closed as soon as Fetch Metadata started searching. Crash log: `SIGABRT`, `__cxa_pure_virtual` under `swift::AsyncTask::completeFuture`.
- **Cause**: a Swift 6.4.2 (Xcode 27.2) optimiser fault, so only Release and TestFlight builds had it. The provider search's child task was written inline as `do { return (id, .success(try await …)) } catch { return (id, .failure(error)) }`. Optimised, that closure loses its result: `group.next()` returns nil with providers still running, the task group is torn down, and the next provider to answer completes into the destroyed group.
- **Fix**: the child task calls a function that builds its result after the call (`MetadataSearchModel.answer`). It was the only child task of that shape; the other task groups (sync, bulk jobs, ISBN lookup, address probes, offline covers, Shelfmark) use shapes that were checked in an optimised build and return their results.
- **Why the tests missed it**: every test ran unoptimised. New: `make test-optimized` runs the app scheme's unit tests with `-O`. Before the fix, `searchesEachActiveProviderAndKeepsPartialResults` aborts there with "Pure virtual function called!"; after it, all suites pass. **Run it before `make testflight`.**
- **Verified**: Release build on the simulator against the local test server (admin account, The Time Machine): without the fix the app aborts on the tap with the same stack as the TestFlight log; with it the search finishes (11 providers, 42 results). `make test` passes. `make test-contract` and `make test-ui` were not re-run (the editor account's daily sign-in limit was already used up). Not verified on a device: that needs a new TestFlight build (`make testflight BUILD=2`).

## Fetch Metadata: few or no results, and how to trace a search (2026-12-09)

Reported by the owner after the crash fix: the search still does not work for their books. The owner's device and server were not looked at (hard rule), so the cause on their side is **not confirmed**; this is what the local test server shows and what was added to find out.

- **Where the metadata comes from.** The app never contacts a provider itself. It asks the CWA server (`GET /metadata/provider`, then one `POST /metadata/provider/<id>` per switched-on provider), and the server's own Python providers (`cps/metadata_provider/*.py`) call Google Books, Amazon, Kobo, IBDb and the rest from the server's network. The app only fetches the proposed cover image directly, for the preview.
- **The server hides provider failures.** Every provider catches its own errors and returns an empty list, and the route answers `200 []`. The app cannot tell "failed" from "no match"; both show as 0 results.
- **Measured on the local test server, 2026-12-09** ("Project Hail Mary Andy Weir", "The Way of Kings Brandon Sanderson"; reasons from the container log):

  | Provider | Answer | Reason in the server log |
  |---|---|---|
  | Google | 0 in 0.2 s | `429 Too Many Requests` from `googleapis.com/books/v1/volumes` (CWA sends no API key; the same request from this Mac gets 429 too) |
  | Amazon, AmazonJp | 0 in 0.1 s | `503 Service Unavailable` (Amazon refuses the scraper) |
  | ComicVine | 0 in 0.8 s | `420 Client Error` |
  | Hardcover | 0 in 0.0 s | "Hardcover token missing; set a user token or global token" |
  | DNB, Douban, LubimyCzytac | 0 | answered, no match (German, Chinese, Polish catalogues) |
  | Litres | 0–1 | answered (Russian shop) |
  | IBDb | 12–20 in 0.3 s | works |
  | Kobo | 5 in 5–8 s | works for title searches; 0 for an ISBN. On the owner's server it also failed three times with "no usable response (last status 403)" |

  So only IBDb and Kobo give useful answers for English books, and a search can come back empty while the screen says "No Results". **Confirmed on the owner's server** (its container log, read at the owner's request on 2026-12-09, 13:30–17:03): Google 429 on all 28 searches, Hardcover token missing on all 28, Amazon 503 or no results, Kobo 403 on three; IBDb is the only provider that answered every time.
- **Added**:
  - Log lines under subsystem `com.jackabee.colophon`, category `MetadataFetch`, at `notice` and above (kept on the device): the provider list with each switch, the query and the providers asked, each request (HTTP status, bytes, records), each provider's result count and time or its error, and a closing summary naming the providers with no results and the failed ones. The query (title and author) is logged in the clear.
  - **Search Details** at the bottom of the Fetch Metadata screen: every provider with "5 results · 5.6 s", "No results · 0.1 s" or "Failed after …: reason", the switched-off ones, a note that the server reports its own failures as no results, and Share Details (the same as text, with the book and query).
- **Reading the log**: Simulator: `xcrun simctl spawn booted log show --last 10m --predicate 'subsystem == "com.jackabee.colophon" AND category == "MetadataFetch"'`. iPhone: connect it to the Mac, open Console, pick the phone, filter on `category:MetadataFetch` and start streaming before searching; or use Share Details in the app, which needs no Mac.
- **Reading the server's side**: the CWA container log (`docker logs <container>`), lines from `cps.metadata_provider.<name>`, at the time of the search.
- **Verified**: `make test` and `make test-optimized` pass (new test `detailsSayWhatEachProviderAnswered`); the two live metadata contract tests pass and write the request lines. By hand in the Simulator (Debug, local test server, admin account, query "Project Hail Mary Andy Weir"): 26 results from 3 of 11 providers in 12.9 s, Search Details lists all eleven, and the log names the eight with no results. Screenshot: `~/Library/Mobile Documents/com~apple~CloudDocs/Agents/Screenshots/colophon/fetch-metadata-search-details-20261209-1705.png`.
- **Not verified**: `FetchMetadataTests` (UI) gained a Search Details step but could not run: the test server's editor account had used its daily sign-in limit ("Try again in 17276 seconds"). Share Details was not tapped. Nothing was checked on a device or against the owner's server; the new build is not on TestFlight (`make test-optimized`, then `make testflight BUILD=<next number>`; an archive numbered 2 exists in `.build`, whether it was uploaded is not recorded).
- **Seen in passing**: with all eleven providers on, the single-worker server answers the four parallel requests one after another, so a blocked provider that fails in 0.1 s alone shows 1–2 s here.

## First descriptions: "Not saved: Identifiers" and a half-saved description (fixed 2026-12-09)

- **Symptom** (owner's phone, Fetch Metadata → Apply and Save on books with no description): "Saved 3 of 4. Not saved: Identifiers", with "the server's edit form shows the description as “…” but the book has “”".
- **Cause**: a CWA 4.0.8 fault that the app walked into. `POST /ajax/editbooks/comments` for a book with no description raises IndexError before the commit. The new row stays pending in the server's shared database session: the edit form shows it, a listing may not, the disk does not have it. The app then read the book to post the identifiers, saw the form and the listing disagree, and refused (correctly). The final re-read happened to show the description, so it was reported as saved although it was not on disk. API_NOTES had this route down as "500, although the new value is saved"; that was wrong.
- **Worse than the message**: the pending description is committed only by the next write through the web app and is lost if the container restarts first. A second attempt on the same book while one is pending makes the next flush fail (`UNIQUE constraint failed: comments.book`), after which every request answers 500 until the container restarts. Reproduced on the local test server (it had to be restarted).
- **Evidence**: local test server, book with no `comments` row: route answers 500, `sqlite3` shows 0 rows right after and 2 s later, listing and form disagree on the first read. The owner's container log (read at their request; nothing else was touched) has the same `IndexError` nine times between 16:47 and 17:01 on 2026-12-09, each during a Fetch Metadata save. No `UNIQUE`/`PendingRollbackError` there.
- **Fix**: a first description is saved through the full edit form, in the same post as the publication date and identifiers when those change too (`FullFormChange.comments`; `BookEditor.save` routes `.comments` there when the server has none). The form commits. A description that fails to arrive is reported, never "repaired" through the single-field route. Changing an existing description still uses the single-field route. If the form cannot be used for the book (a tag with a comma, an author the server would rename), the description is refused with that reason and nothing is sent; Fetch Metadata shows the description as unavailable for such a book up front.
- **Half-saved state from an older build**: the form and listing still disagree, so the save is refused before anything is sent (test `aDescriptionTheServerLeftHalfSavedIsNotSentAgain`). Any other successful edit commits the pending text.
- **Verified**: unit tests (fake server now behaves like the real one: 500, uncommitted, form shows it, listing does not). `aFirstDescriptionIsSavedThroughTheFormWithTheIdentifiers` fails without the fix with the owner's symptom and passes with it. Live on the local test server: contract test `aFirstDescriptionIsSavedThroughTheForm` on a book with no `comments` row; polling the database on disk showed no row → 30 characters right after the post → empty after the restore; no IndexError in the server log.
- **Test runs on the final code**: `make test` passes (LibrarySync 92, app 210), `make test-contract` passes (CWAClient 30 live). `make test-optimized` passed before the last test was added (a test-only change).
- **Seen in passing**: `BulkJobRunnerTests.runsInOrderWithBoundedConcurrencyAndContinuesPastFailures` failed 2 runs in about 10 on "started in selection order" (`swift test` in `Packages/LibraryStore`). The bulk runner was not changed here; the probe records starts from concurrent tasks, so it looks like a race in the test. Not fixed.
- **Not verified**: on a device or against the owner's server (needs a new TestFlight build). The Fetch Metadata UI test was not run (editor sign-in limit).
- **Test server state**: the experiments left an empty `comments` row (text `''`) on books 4, 5, 7, 9, 13, 17, 27–31, 34, 6079 and 6080 (they had none). Listings and forms show them as before; the difference is that the single-field route now answers 200 for them. Books 8, 11, 12, 26, 32 and 33 still have no row.

## Tab bar: Library, Find Book, Settings (2026-12-09)

**Superseded on 2026-12-10**: Find Book is gone with Shelfmark, and Recently Added and Shelves can be tabs again ([Shelfmark removed](#shelfmark-removed-optional-tabs-and-swiping-between-tabs-2026-12-10)). What this section says about the Wishlist, the Filters rows and the navigation path still holds.

Asked for by the owner. This replaces what the phase sections above say about iPhone tabs (five tabs; Shelfmark reached from the Wishlist toolbar).

- **iPhone tabs**: Library, **Find Book** (only with a Shelfmark connection, and only while Settings → Shelfmark → Show Find Book Tab is on; on by default, badge = active downloads) and Settings. The Store build has Library and Settings.
- **Find Book** is the name of the Shelfmark place everywhere in the UI (tab, iPad sidebar row and ⌘7, screen title, Settings row). With the tab switched off it is pushed under Settings (Settings → Shelfmark → Find Book; deep links, the intent and "Find in Shelfmark" go there too). A search handed over from elsewhere (scan, wishlist, link, intent) restarts the tab's stack, so it is not hidden under a book page left open there.
- **Recently Added and Shelves** have no tab. They are a "Browse" section at the top of the Library's Filters sheet (`LibraryPlacesSection`; only on the Library itself, not on an author, series or shelf collection, and not on iPad). Recently Added carries the badge there (books added since the last visit). Choosing one closes the sheet and pushes the place on the Library tab. `colophon://recently-added`, `colophon://shelves`, `colophon://shelf/<id>` and the widget's link open the same way.
- **Wishlist** has no tab either: Settings → Library → Wishlist (`settings.wishlist`). The ISBN scanner is still on that screen. The wishlist's Shelfmark toolbar button is gone; "Find in Shelfmark" on a wishlist item and on a scan result remains.
- **iPad** is unchanged apart from the row name: the sidebar still lists Recently Added (badge), Wishlist, Shelves and Find Book.
- **Navigator**: `AppNavigator.Tab` is `library`, `findBook` (Shelfmark builds), `settings`; `tab(for:)` is an instance method because Find Book's tab depends on `hasFindBookTab` (set by `ShelfmarkCenter`). The Library tab owns a `NavigationPath`; `LibraryView.follow` turns the navigator's requests (a place, a pending book) into `BrowseRoute` values on it. A book opened from elsewhere (`openBook`) goes to the Library root with tabs. Only switching tabs does not reset the path (`tabRequestID`): coming back to the Library tab still shows Recently Added.
- **Found while testing**:
  - Pushing Recently Added or Shelves with `navigationDestination(item:)` (as Settings pushes its places) broke them: a shelf or book opened from inside landed *under* the place, and after a second tap on the Library tab (which pops the stack but leaves the item set) the next place asked for was not shown. Hence the path. Changing observable state inside the tab-selection setter on that second tap stopped the system's pop altogether, so nothing does that.
  - The Settings pusher keeps the item, so it now notes whether its place is on screen and clears the item first when it is not.
  - Switching Show Find Book Tab on right after visiting Find Book from Settings jumped to the new tab; the switch now stays in Settings.
  - The wishlist's search field hid when the list was pushed (now always shown, as on the Shelfmark screen).
  - `FetchMetadataTests`' Share Details check (added earlier, never run) needed a scroll to the row.
- **Not decided for the owner**: the "new books" badge is only on the Recently Added row inside Filters, as asked ("not in tab bar"); nothing on the Library tab or the Filters button says there are new books. The wishlist feature itself was kept, only moved.

Tests on the final code (iPhone 18 Pro and iPad Pro 13-inch (M5), iOS 27.2, local test servers only):

- `make test`: passes. App unit 214 tests in 48 suites, CWAClient 190, ShelfmarkClient 73 (+6), LibraryStore 69, LibrarySync 92, UploadKit 5; the Store build has no Shelfmark symbols or strings. `make test-optimized`: passes.
- UI, run in groups because the editor test account's sign-in budget (30 a day in the app's own limiter) was used up by the day's runs, and one refused sign-in leaves every later test signed out: BrowsingTour, EditingTour, NeedsAttention, OfflineLaunch, ScanWishlist and the four Shelfmark tests (one new: `testFindBookTabTakesSearchesAndCanBeSwitchedOff`) pass; Address, AdminPanel, both SignInMethod tests, SignInSmoke and Upload pass; `IPadTourTests` passes on the iPad.
- BulkEdit (2), CustomColumnEdit, FetchMetadata, LargeLibraryScroll (2) and SendTo passed on the build just before the last change (the Library handling each navigator request once); they were not run again after it.
- Checked by hand on the simulator: Filters → Recently Added and Shelves, repeatedly and after a second tap on the Library tab; a shelf opened from Shelves; a book opened from Recently Added; `colophon://book/32`, `colophon://recently-added` and `colophon://shelves` from the Settings tab.
- TestFlight: 0.1 (3) archived from commit `3012e56` and uploaded with `make testflight BUILD=3` on 2026-12-09; App Store Connect accepted the upload ("Upload succeeded", processing). The next build is 4.
- Not verified: on a device, and the Recently Added badge with a nonzero count (no book arrived during testing; the count uses the same query the tab badge used).

## Shelfmark removed, optional tabs and swiping between tabs (2026-12-10)

> The optional tabs described here were retired on 2026-12-11: see [Home, Library, Search and Settings tabs](#home-library-search-and-settings-tabs-one-menu-reader-controls-2026-12-11). Swiping between tabs stays.

Asked for by the owner after TestFlight 0.1 (3): "I actually hate the shelfmark in the app. It's too slow to make any actual changes."

**Shelfmark is gone from the app and the repository.** Do not bring it back unasked (`CLAUDE.md` says so too).

- Removed: `App/Features/Shelfmark/`, `AppModel+Shelfmark.swift`, the `ShelfmarkClient` package, its unit, contract and UI tests, `Fixtures/shelfmark-1.8.0/`, `docs/SHELFMARK_API_NOTES.md`, the spike scripts, the test-server scripts (`create-shelfmark-container.sh`, `reset-shelfmark.sh`, `shelfmark_setup.py`, `shelfmark.env`) and every `#if SHELFMARK` block (navigator destination and tab, deep link `colophon://shelfmark…`, sidebar row and ⌘7, Settings section, the series button on a book, the scene-phase hook).
- With it went things that existed only for it: the `SHELFMARK` compilation condition, the **Store configuration** and `make build-store` (the app is one variant now, `Debug` and `Release`; `docs/DISTRIBUTION.md`), the wishlist's "Find in …" extension point (`WishlistFinder`; Shelfmark was its only finder) and the "Just arrived" highlight in Recently Added (only the download hand-off set it).
- The last commit with Shelfmark is `e877aea` (TestFlight 0.1 (3) was built from `3012e56`).
- **Leftover data on devices**: the old builds kept the Shelfmark address with its API key or password in a Keychain item (service `com.jackabee.colophon.shelfmark`) and five `shelfmark.*` preferences. An update does not remove those, so the live app deletes them at launch (`RetiredData`, called from `AppDependencies.live()`). The Keychain deletion has no test (the test host has no such item); the preferences part has one.
- **Test server**: the scripts are gone from this repo. The devctl service `colophon-shelfmark-test` was stopped but is **still registered** in `mac-mini-dev` (`projects/colophon.yaml`, `bin/colophon-shelfmark.sh`, the README there), and its Docker container and the volume `colophon-shelfmark-config` still exist. They were left for the owner to decide: the registration is in another repository with other uncommitted work, and removing the container and volume cannot be undone. To remove the data: `docker rm colophon-shelfmark-test && docker volume rm colophon-shelfmark-config`. The `SHELFMARK_*` lines in the untracked `.env.test` are unused now.
- The wishlist stays (Settings → Library → Wishlist, with the ISBN scanner), now without any "find" action.

**Recently Added and Shelves are optional tabs.** Settings → **Tab Bar** has a switch for each (`settings.tabs.recentlyAdded`, `settings.tabs.shelves`; shown only where the app has tabs, so not in the iPad sidebar layout). Both are **off by default**, which is the layout of build 3.

- Off: the place is a row in the "Browse" section of the Library's Filters, as before. On: it is a tab between Library and Settings (Recently Added with the new-books badge) and its row leaves the Filters; with both on, the Browse section is gone.
- `AppNavigator.Tab` is `library`, `recentlyAdded`, `shelves`, `settings`; `showsRecentlyAddedTab` / `showsShelvesTab` (loaded from `BrowsingPreferences` in `AppModel.init`, changed through `AppModel.setTab(_:shown:)`) decide `visibleTabs` and where `tab(for:)` puts Recently Added, the shelf list and a shelf.
- The path handling that the Library tab got on 2026-12-09 is now `TabStack` (`App/Features/Navigation/TabStack.swift`), shared by the Library, Recently Added and Shelves tabs. A shelf asked for by a link opens on the Shelves tab when there is one, otherwise on the Library tab.
- Changed behaviour: a book opened from outside (link, Spotlight, intent) while Recently Added or a shelf is showing now opens over that place, on whichever tab shows it (before, with tabs, the Library popped to its root first). Over Needs Attention or the Wishlist (pushed under Settings) it still opens on the Library.
- `pendingBook()` without a tab is for the sidebar's detail column; with the tab-dependent mapping a fixed `.library` there would have stopped books opening over Recently Added on iPad when its iPhone tab is switched on.

**Swiping between tabs, and no swipe actions on grid cells.**

- A sideways swipe on the first screen of a tab moves to the tab beside it (left: next, right: previous; it stops at the ends). `TabSwipeInstaller` in `TabStack.swift`; why it is a UIKit recogniser and what it gives way to is in `docs/ARCHITECTURE.md` ("Swiping between tabs").
- **Grid**: cells take no swipe actions (`bookRowActions(_:swipes: false)`); read, archive, shelves and Send To are in the cell's context menu (touch and hold), as before. In fact SwiftUI never showed swipe actions on grid cells (they only work in a `List`), so nothing visible was lost; the code now says so.
- **List**: rows keep their swipe actions (read on the leading side, archive on the trailing side), so a swipe that starts on a book row does not change the tab. The tab changes where a row has no action for that direction: the header above the rows, Settings rows, a shelf row swiped right, the Needs Attention entry in Recently Added. In Recently Added a right swipe on a book row is still "Read" (a full swipe marks it read).
- Not on a pushed screen (the swipe there is the system's "back"), not while selecting books (the tab bar is hidden), not on the search field, a switch, the navigation or tab bar, or the filter chips row (it scrolls sideways).
- Found while building it: over a grid cell SwiftUI's own gesture recogniser has already begun (for the button) when the finger starts to move, and a second recogniser that does not run simultaneously with it never starts. Hence simultaneous recognition, and cancelling that press when the swipe begins so the cell is not opened as well.
- The switch is the system's ordinary tab change (no sliding page animation follows the finger).

**Found while testing**

- `LargeLibraryScrollTests.testScrollGrid` failed once in the first full UI run: a fast scroll right after switching to the grid opened a book. It is the Phase 5 flake (a cell whose view is replaced when its row loads takes the scroll as a tap); it passed 6 of 6 times afterwards under the same conditions. `bookRowActions` still switched structure when a row loaded, so grid cells now use `BookCellActionsModifier`, which keeps one structure. Whether that ends the flake is not proven (it was already rare).
- The same flattening applied to **list rows** made the app abort when a book was removed from a shelf by its swipe action (`UICollectionView`: "invalid number of items in section"; `IPadTourTests`, twice in a row). List rows therefore keep their old branching structure (`BookRowActionsModifier`, with a comment saying why).
- `SignInMethodTests.testWebSignInThroughAnSSOGatewayAndSigningInAgain` failed once in the first full run (the server's sign-in page stayed up after Login was tapped; the test then sat for 24 minutes). It passed alone and in the two later full runs. Not explained; nothing in this change touches the connection screen.

**Tests on the final code** (iPhone 18 Pro and iPad Pro 13-inch (M5), iOS 27.2, local CWA test server only):

- `make test`: passes. App unit 187 tests in 42 suites (214 before: 30 Shelfmark tests are gone; 3 new: optional tabs, tab swipe order, retired preferences), CWAClient 190, LibraryStore 69, LibrarySync 92, UploadKit 5. `make test-optimized`: passes.
- `make test-ui`, the whole suite in one run: 19 of 19 pass (the iPad tour skips on iPhone), including the new `TabBarTests.testOptionalTabsAndSwipingBetweenTabs` (switches, Filters rows, the tabs' contents, a shelf opened on the Shelves tab, grid swipe to the next tab, no swipe past the first tab, swipe from Settings, back swipe on a pushed screen, a list row's swipe actions still shown, switches off again).
- `IPadTourTests` on the iPad: passes.
- By hand on the simulator: swipes from the list header, Settings and grid cells; a tap on a grid cell still opens the book and a swipe does not; vertical scrolling in the grid; no tab change on a pushed book, and its back swipe.
- `make test-contract` was not run (nothing in `CWAClient` or `UploadKit` changed; the Shelfmark contract tests are gone).
- **Not verified**: on a device (how the swipe feels with a finger: distance 70 pt or a quick flick); the Keychain cleanup on a phone that has a Shelfmark connection saved; the Recently Added tab badge with a nonzero count. **TestFlight**: 0.1 (4) archived from commit `bdbb0c2` and uploaded with `make testflight BUILD=4` on 2026-12-10; App Store Connect accepted the upload ("Upload succeeded"). The next build is 5. Commit `bdbb0c2` was not pushed by the agent.

## Collapsible Needs Attention card in Recently Added (2026-12-10)

Asked for by the owner so the top card does not take up so much vertical space.

- **Card behaviour**: `NeedsAttentionSection` in `App/Features/RecentlyAdded/RecentlyAddedView.swift` collapses the top Needs Attention card to a single row (wand icon, "Needs Attention", live book count, disclosure chevron; `recent.attentionToggle`). Tapping expands it with a snappy animation to reveal the "Open Needs Attention" navigation row (`recent.needsAttention`) and the missing-metadata legend chips (`GapLegend`).
- **Default and persistence**: starts **collapsed** by default; the choice persists per device in `BrowsingPreferences.isRecentlyAddedAttentionExpanded` (`browsing.recentlyAdded.attentionExpanded`) and survives sign-out (like layout and sort). Accessibility sizes stack the header title and count vertically.
- **Tests** (iPhone 18 Pro, iOS 27.2):
  - `make build` and `make test`: pass (app unit 188 tests in 42 suites, +1 for collapse preference persistence; CWAClient 190, LibraryStore 69, LibrarySync 92, UploadKit 5).
  - `ColophonUITests/NeedsAttentionTests/testRecentlyAddedAttentionCardCollapses` (synthetic 30-book library, no server): passes (collapsed by default, expand reveals queue link and gap chips, opening Needs Attention and returning preserves expanded state, collapsing hides them again).
  - `NeedsAttentionTests.testFixSkipDismiss` updated for the collapsible header; not re-run against `colophon-cwa-test` (Docker/colima was stopped).
- **Not verified**: on a device, and `NeedsAttentionTests.testFixSkipDismiss` against the live local test server.

## On-device Apple Intelligence auto-tagging (2026-12-10)

Asked for by the owner: an Auto-Tag button on Book Detail and a "Tag all untagged books" option alongside the 1-by-1 flow on Needs Attention, powered by Apple's on-device `FoundationModels` framework (iOS 26+).

- **Engine** (`App/Features/AutoTagging/AutoTagEngine.swift`): uses `SystemLanguageModel(useCase: .contentTagging, guardrails: .permissiveContentTransformations)` with `@Generable` structured output (`BookTagOutput`) — no external dependencies, no API keys, offline-capable. `AutoTagNormalizer` strips HTML descriptions via `DescriptionRenderer`, trims prompts to fit the on-device context window, splits accidental commas, strips hashtags, drops tags already on the book, and adopts exact spellings from the library's existing tag vocabulary (`NameKey`) so CWA's case-insensitive SQL `LIKE` never renames an existing tag.
- **Book Detail & 1-by-1 Fix Flow** (`App/Features/AutoTagging/AutoTagBookView.swift`, `EditingPresenter.swift`, `BookDetailScreen.swift`, `AttentionFixFlow.swift`):
  - **Book Detail** has an **Auto-Tag** button (`detail.autoTag`) in `BookActionBar` (for accounts with edit permission; remains enabled offline so on-device suggestions can be previewed while the Save button stays disabled offline).
  - **1-by-1 Fix Flow** (`AttentionFixView`) has **Auto-Tag** (`fix.autoTag`) — prominent on the `.noTags` rule, secondary on other rules.
  - Opens `AutoTagBookSheet` with selectable chips (marking tags not yet in the library as `"New"`), Regenerate, and verified save through `BookEditor.bulkEdit(.addTags(...))`.
- **Batch untagged tagging** (`App/Features/AutoTagging/BatchAutoTagView.swift`, `NeedsAttentionView.swift`):
  - **Needs Attention** shows an **Auto-Tag Untagged Books** row (`attention.autoTagAll`) when untagged books exist; **No Tags** (`AttentionRuleScreen(rule: .noTags)`) shows **Auto-Tag All Untagged** (`attention.rule.autoTagAll`) right above **Fix One by One** (`attention.fix`).
  - `BatchAutoTagSheet` generates suggestions sequentially on device across all untagged books with live progress and a Stop button, unifies new-tag spellings across books in the batch so two books never clash on casing, lets the user toggle individual chips or whole books before saving, and applies sequentially via `BookEditor` with per-book status and **Retry Failed**.
- **Debug/UI-test stub**: `COLOPHON_UITEST_AUTOTAGS=<comma-separated tags>` (Debug builds only, `AppConfiguration.stubbedAutoTags`) lets simulator UI tests exercise the full flow without Neural Engine hardware.
- **Tests** (iPhone 18 Pro, iOS 27.2):
  - `make build`, `make test`, and `make test-optimized`: pass (app unit 198 tests in 45 suites, +10 across `AutoTagNormalizerTests`, `AutoTagBookModelTests`, `BatchAutoTagModelTests`; CWAClient 190, LibraryStore 69, LibrarySync 92, UploadKit 5).
  - `ColophonUITests/NeedsAttentionTests`: both `testAutoTagBookDetailAndBatchNeedsAttention` and `testRecentlyAddedAttentionCardCollapses` pass on the simulator.
- **Not verified**: real Apple Intelligence `SystemLanguageModel` inference on a physical Apple Intelligence-capable device (simulator has no Neural Engine model), and saving auto-tags end-to-end against a live CWA server (`colophon-cwa-test` was stopped). **TestFlight**: 0.1 (5) archived from commit `201448a` and uploaded with `make testflight BUILD=5` on 2026-12-10; App Store Connect accepted the upload ("Upload succeeded"). The next build is 6. Commit `201448a` was not pushed by the agent.

## Interactive finger-tracked tab swiping (2026-12-10)

Asked for by the owner after TestFlight 0.1 (5): swiping between tabs felt stiff because nothing moved until the finger lifted.

- **Interactive drag** (`TabSwipeInstaller` and `TabSwipePhysics` in `App/Features/Navigation/TabStack.swift`): lazily stages the adjacent tab's live `UIViewController` view inside `UITabBarController`'s content container beneath the floating tab bar and translates both the outgoing and incoming tabs 1:1 with the finger, with a soft directional seam shadow between pages.
- **Physics & feel**: supports mid-drag direction reversal across center, asymptotic rubber-band resistance at the first/last tab, vertical scroll freeze once a horizontal swipe locks in, commit past 28% width or on a quick flick (450 pt/s, cancel if flicked back), and velocity-matched spring completion (`UIViewPropertyAnimator` + `UISpringTimingParameters`). On commit, a 1-frame snapshot cover holds the finished frame while temporary staging is restored so `UITabBarController` performs a clean native tab switch with zero flash.
- **Tests** (iPhone 18 Pro, iOS 27.2):
  - `make build`, `make test`, and `make test-optimized`: pass (app unit 200 tests in 45 suites, +2 for `TabSwipePhysics` and live `UIHostingController(rootView: TabView)` adjacent-tab staging; CWAClient 190, LibraryStore 69, LibrarySync 92, UploadKit 5).
  - `ColophonUITests/TabBarTests/testInteractiveTabSwipe` (synthetic 30-book library, no server): passes (edge rubber-band on Library & Settings, slow partial-drag cancel, interactive drag to Settings, enabling optional tabs after swipe, and consecutive swipes across all four tabs in both directions).
- **Not verified**: on a physical device (120Hz ProMotion feel and gesture responsiveness with a real thumb), and `TabBarTests.testOptionalTabsAndSwipingBetweenTabs` against the live local Docker test server (`colophon-cwa-test` was stopped). **TestFlight**: 0.1 (6) archived from commit `f28065d` and uploaded with `make testflight BUILD=6` on 2026-12-10; App Store Connect accepted the upload ("Upload succeeded"). The next build is 7. Commit `f28065d` was not pushed by the agent.

## Phase R0: Reader & Kobo position sync spike (2026-12-10)

Owner approved adding an in-app EPUB/KEPUB/PDF reader using **Readium Swift Toolkit 3.11.1** (`ReadiumShared`, `ReadiumStreamer`, `ReadiumNavigator` — native `WKURLSchemeHandler`, no `GCDWebServer`) with two-way Kobo reading-position sync. Full design: `docs/READER_PLAN.md`.

Verified live against `colophon-cwa-test` (CWA v4.0.8) and upstream source (`cps/kobo.py`, `cps/kobo_auth.py`, `cps/helper.py`):

- `/me` exposes `/kobo_auth/generate_auth_token/<uid>`, which returns the existing 32-hex-char token without rotating it.
- `/download/<id>/kepub` and `/kobo/<token>/download/<id>/kepub` convert EPUB → KEPUB on demand via `/usr/bin/kepubify`, store the `.kepub` in Calibre, and serve byte-identical KEPUB files containing `<span class="koboSpan" id="kobo.X.Y">` anchors (PDF-only books return `404`).
- `GET`/`PUT /kobo/<token>/v1/library/<uuid>/state` (`@csrf.exempt`) works for every book in the library by UUID; `PUT` requires `CurrentBookmark` (`ProgressPercent`, `ContentSourceProgressPercent`, optional `Location`), `Statistics`, and `StatusInfo`, advances `LastModified` and `PriorityTimestamp` server-side so the Kobo's next sync receives `ChangedReadingState`, and `Status: "Finished"` flips CWA `read_status = True`.
- Gotchas documented in `docs/API_NOTES.md` §8.3: never call `/v1/library/sync` from Colophon (advances the Kobo sync cursor); never bulk-call `GET /state` across the library (`get_or_create_reading_state` inserts empty rows); send `/kobo/` routes with `httpShouldHandleCookies = false` because `@requires_kobo_auth` calls `login_user`.
- Redacted fixtures saved under `Fixtures/cwa-4.0.8/kobo/`; test server state cleaned up afterwards.

## Phases R1–R2: offline reader and two-way Kobo position sync (2026-12-10)

Built per `docs/READER_PLAN.md` (Readium Swift Toolkit 3.11.1: `ReadiumShared`, `ReadiumStreamer`, `ReadiumNavigator`, app target only). Commits: `a1eea55` (CWAClient Kobo API), `687f3c6` (LibraryStore schema v5), `44763e2` (reader and sync), `1cbbc47` (Settings, progress, Continue Reading, tests), plus this documentation commit.

What the owner gets:

- **Book Detail → Read.** Downloads the book once (KEPUB, the "Kobo edition" the server converts, then EPUB, then PDF), with progress and Cancel, then opens it full screen. The button becomes "Continue Reading · 42%" / "Read Again"; a row shows "On this device · Kobo edition · 1.2 MB" with Remove. Removing keeps the position.
- **Reader.** Paginated or scrolling; tap the edges or swipe to turn pages, tap the middle for the controls: Close, Contents, Appearance (Auto/Light/Sepia/Dark, text size, typeface, line spacing, margins, scroll), a menu with "Sync Position with Kobo", the chapter title, percentage and a slider. Positions are saved locally ~0.5 s after a page settles.
- **Kobo sync.** Colophon reads the account's Kobo token from the server ("Create/View" page; never regenerated, so the Kobo keeps working) and stores it in the Keychain. On open it asks the server once for the book's position:
  - server has none or the same → stays put;
  - the Kobo moved on and nothing here is unsent → jumps there, with a "Go Back" banner;
  - both moved (an unsent position here) → stays, with a "Go There" banner.
  With the Kobo edition the position is the Kobo's own sentence id (`kobo.12.3` in a chapter file), so both devices land on the same sentence; the reader keeps a sentence received from the Kobo while it is still on screen, so positions do not drift back and forth. With plain EPUB/PDF only percentages are shared. Positions go to the server at most every 20 s per book while reading and at once on close/background; unsent ones go when the app returns or the server is reachable again. "Finished" is sent at the very end, which also marks the book read in CWA.
- **Settings → Reading**: Sync Position with Kobo (on), link status with Check Again, Enter/Change Kobo Token… (paste the token or the `api_endpoint` line, in case the page cannot be read), Download Kobo Edition (on), downloaded books and size, Remove All Downloads.
- **Library**: a Continue Reading shelf at the top (most recently opened first; a tap opens or re-downloads the book), and a thin progress bar on list rows and grid covers for started books (Kobo positions count once a book has been opened here).

Decisions:

- One `GET /state` per book open (and when the reader returns to the foreground), never across the library, because CWA creates a reading-state row on every GET. `/v1/library/sync` is never called.
- The first KEPUB download makes CWA add a KEPUB format to the book in the library, as the Kobo does. Turn off "Download Kobo Edition" to avoid that (positions are then percentages only).
- Files live in `Application Support/Colophon/Books/<id>/` (app container, not the App Group, excluded from backup). Sign-out deletes them and the reading tables; the Kobo token goes with the Keychain account.
- `@preconcurrency import` for the three Readium modules (their types are not `Sendable`); noted in `ARCHITECTURE.md` conventions.
- `DownloadedBook` (CWAClient) gained a public initialiser for tests.

Test results (2026-12-10, simulator, local test server `127.0.0.1:18083` only):

- `make build`: BUILD SUCCEEDED.
- `make test`: TEST SUCCEEDED. CWAClient 204, LibraryStore/LibrarySync 92 + 76, app 220 Swift Testing tests (new: `AppTests/ReadingTests.swift`, 20 tests: Kobo position decisions, path matching, finished threshold, update shape, formats, JS quoting, preferences, progress bar, and `ReadingCenter` with a fake service: KEPUB → EPUB fallback, download/remove, single push with the token read once, nothing sent with sync off, pasted-token validation). New package tests: `KoboTests` (14), `ReadingStoreTests` (7).
- `make test-optimized`: TEST SUCCEEDED.
- Contract: `CWAKoboContractTests` (2) passed live against the test server (token, GET/PUT state, Emma's previous position restored).
- UI: `ReaderTests.testReadKoboEditionAndSyncPositionBothWays` passed (65 s): plays the Kobo with the editor's token. Sets Emma's position to a sentence in chapter VIII → Read downloads the KEPUB and opens exactly at that sentence without sending it back → three page turns → close sends a new sentence in the same chapter → the "Kobo" moves to chapter XV → reopening jumps there with a banner → Go Back returns to chapter VIII and that is sent → Remove → the Library's Continue Reading shelf re-downloads and reopens it. Emma's original position is restored and the KEPUB format removed afterwards.
- `ReaderTests.testReadPDFOnlyBook` passed (25 s): The Gettysburg Address (PDF only) downloads as PDF, opens in the PDF navigator, records a position; Kobo sync off for that launch, so nothing is sent.
- Full UI suite (`make test-ui`, 24 tests, ~32 min): 22 passed, 1 skipped (as before), 1 failed: `TabBarTests.testInteractiveTabSwipe` ("slid to Settings"). Not the reader: that test (from `f28065d`) switches both optional tabs on in the synthetic library's preferences suite, which persisted, so every run after its first started with four tabs. Fixed by clearing the synthetic suite at each synthetic launch (`AppDependencies.synthetic`); it then passed, with `LargeLibraryScrollTests` (both) and the PDF test, in a rerun of those tests. The whole suite was not run again after the fix.

Unverified:

- **A real Kobo.** The test played the Kobo through the same API with the editor's token; that a Kobo Libra/Clara actually lands on the span Colophon sent (and vice versa) after its Wi-Fi sync is expected from the protocol but not seen. Try it: read a few pages in Colophon, close, sync the Kobo, open the book there.
- Reading feel on a physical device (page-turn smoothness, Dynamic Type in the chrome, VoiceOver inside the book), PDFs (the PDF navigator builds but no test opens a PDF), fixed-layout EPUBs, DRM-free EPUBs with unusual paths, and very large books.
- The owner's server: untouched. Its Kobo sync is on (selected shelves); the state endpoint works for any book whether or not it is on a Kobo shelf (verified on the test server).

Known issues / not built:

- R3 (in-book search, highlights, bookmarks, iPad two-page spreads, tap-zone settings) is not started.
- Progress bars show only books with a local record (opened here at least once); Kobo-only progress for books never opened here is not fetched, by design (no bulk GET).
- A position read on the Kobo while the reader is open is noticed when the app returns to the foreground or via "Sync Position with Kobo", not live.

## Public release preparation (started 2026-12-10)

The list and the decisions are in `docs/RELEASE_PLAN.md`. The first batch runs in parallel worktrees; each part gets a section here when it is merged.

### Safe writes on untested CWA versions (items 0.1–0.3, merged 2026-12-10)

- **Read-only by default.** On any CWA version other than 4.0.8 (same major) every write is off, with the reason shown, until the user turns editing on in Settings → Editing. `AppModel.writeBlockReason` (the offline gate) now also carries the version gate (`WriteAccessPolicy`); bulk jobs, held uploads, Kobo position pushes and the share extension check it too. Downloads follow reachability only. The grant (`WriteAccessGrant`) is stored in the profile and covers exactly one version: a server update asks again. With no version known yet (an older profile before the first read) writes stay off. Another major: still refused at sign-in; a profile whose server is upgraded to one stays read-only.
- **Write self-check** (`LibrarySync/WriteSelfCheck`), explained before it runs: on the oldest book without a series, check the edit form is understood (nothing written otherwise), raise the series number by one through the single-field route, verify only that changed, write back the form's exact text, verify the book is as before. Deliberately not in the check: the full form, read/archive state, shelves, covers, descriptions, uploads (none can be undone exactly). Unavoidable: a new modification time, and CWA may rewrite the details stored inside the book file.
- **Capabilities** (`ServerCapabilities`, API_NOTES §14): read-only GET probes on the existing session (no login), after the first sync and when the version changes, stored per profile. They gate the editor, read/archive routes, OPDS, magic shelves, `/ajax/book`, Fetch Metadata and admin. Kobo and upload are recorded only. Unknown keeps the 4.0.8 behaviour.
- **4.0.8 quirks both ways**: `FakeEditingServer.Quirks` (`.cwa408` / `.fixed`), `ServerQuirkTests`. Fixed: a form showing a half star ("3.5") was refused; both forms are now accepted. Tags with a comma stay refused on every server.
- **Tests** (in the worktree, iPhone 18 Pro Max): `make test` and `make test-optimized` pass (app 227, CWAClient 215, LibrarySync 109, LibraryStore 76, UploadKit 5). Not run: the contract and UI suites, and nothing after the merge into `main` yet.
- **Unverified live**: the probes (405 for a GET to a POST-only route), the value-route fallback, the self-check on real CWA, the Settings screens (no UI test exists), the share-extension refusal on a device.
- **Open questions**: enabling editing needs the edit role, so an account with only read state and shelves cannot enable writes on an untested version; a profile whose server moves to another major is read-only; Kobo position sync is behind the same gate (positions are kept on the device and sent later).

### Diagnostics export and MetricKit reports (items 1.18–1.19, merged 2026-12-10)

Settings → Diagnostics (below Sign-In): **Export Diagnostics…** shows the whole JSON file, then the share sheet; **Crash and hang reports** shows how many MetricKit reports are stored, with Delete Reports. Nothing is sent automatically. Map: ARCHITECTURE.md "Diagnostics".

- Contents: app version/build/configuration, iOS version, hardware model id; server version and tested/untested, roles, sign-in method; per address a placeholder host (host-1 = first address), scheme, port, path prefix yes/no, plain HTTP, pinned certificate, active/verified, last probe; book/shelf/magic-shelf/custom-column/downloaded counts; sync state, last error, last syncs; login budget and automatic renewals; Kobo sync, Kobo link, token stored yes/no, KEPUB, offline covers, optional tabs; uploads and bulk jobs as counts with redacted error texts; MetricKit reports; this launch's log of the last hour (newest 400 lines / 96 KB).
- Redaction is structural: runtime text exists in the report only as `Scrubbed`, made by `DiagnosticsRedactor` (secrets, library titles/authors/series, e-mails, URLs, paths, queries, credentials, UUIDs, tokens, quoted text, IPs, host names → placeholders). Log lines are rebuilt from the format string with each argument redacted; content categories (MetadataFetch, Upload, Reader, …) drop public strings. `exportContainsNoSecretsOrNames` seeds a model with recognisable values and checks none appears.
- MetricKit: subscribed at launch in the real app only (not unit-test hosts, not synthetic mode). Diagnostic payloads are stored in the app's own Application Support (not the App Group), newest 10 within 2 MB, without an exception's composedMessage/arguments.
- Tests (in the worktree, iPhone 17e): `make build`, `make test` (app 234) and `make test-optimized` pass; one `make test-optimized` run failed in `ReadingTests.downloadFallsBackFromKEPUBAndOpens` (a 5-second wait, on a simulator host shared by four agents) and passed on the rerun. `DiagnosticsExportTests` (UI, synthetic library) passed twice.
- Unverified: MetricKit delivery and real payload content (nothing arrives in the simulator); OSLogStore on a device; the share sheet itself.
- Not yet in the export: the server capabilities and the write-access grant from the section above (built in parallel).
- Open: whether to keep the port; whether the over-redaction (common-word titles, provider names in MetadataFetch lines) is acceptable; whether daily MetricKit metrics should also be collected.

### App Store readiness: consent, permissions, privacy, licences (items 0.6, 1.7, 1.8, 1.10, 1.12, 1.17, merged 2026-12-10)

- **Kobo edition off by default** (`1c404d4`): new installs download EPUB, so reading never makes the server add a KEPUB format unasked; stored choices are kept. Settings → Reading explains that position sync stores a position on the server and what the Kobo edition changes and gains. `ReaderTests.testReadKoboEditionAndSyncPositionBothWays` now passes `-reader.preferKEPUB YES` (not re-run: needs the test server).
- **Reader file sweep race fixed** (`e6a1536`): the session-start sweep could delete a book downloaded right after sign-in (flaky `downloadFallsBackFromKEPUBAndOpens`). Downloads now wait for it.
- **Local Network** (`b0c58c9`): `NSLocalNetworkUsageDescription` in the app only (TN3179: the app's Info.plist covers extensions). URLSession has no distinct error for a denied permission, so after a failure with no answer the app makes Apple's NWConnection check (`.localNetworkDenied`); Test Address and the unavailable banner then say "Local Network access is off" and where to turn it on, or mention it as a possibility for local addresses. The simulator does not enforce local network privacy: check once on a device.
- **Neutral copy** (`182dde7`): examples `https://books.example.com`, `http://192.168.1.20:8083`; Tailscale hints only for Tailscale addresses. ATS unchanged (item 1.6 is next).
- **Privacy manifests** (`e5b2ef5`): app, ShareUpload, Widgets; no tracking, no collected data; UserDefaults (CA92.1, 1C8F.1) and file timestamps (C617.1, for Readium's Zip). Details in `docs/DISTRIBUTION.md`.
- **Settings → About** (`252d7ec`): version and build, Acknowledgements generated by `scripts/update-acknowledgements.py`; `AcknowledgementsTests` fails when a resolved package lacks an entry. Gaps: full OpenDyslexic/Bitstream texts, Readium's npm script dependencies, zlib text for MiniZip.
- **Flaky tests**: `BulkJobRunnerTests.runsInOrder…` (`01bdca8`): the test assumed concurrently started tasks begin in order (seen `[2, 1, 3, …]`); it now checks the runner's real guarantees; 30/30 passes. `LargeLibraryScrollTests.testScrollGrid`: not reproduced (15/15 passes, plus 72 fast swipes right after layout switches with a working detector); no change made, not claimed fixed.
- Tests (in the worktree, iPhone Air): `make build`, `make test`, `make test-optimized` pass. New UI test `AboutTests` passes. Not run: the contract tests and the full UI suite.
- Open: confirm the "Data Not Collected" privacy label; whether to fetch the missing licence texts listed above.

### Locale-independent parsing and fail-safe reads (items 0.4–0.5, merged 2026-12-10)

- CWA answers in the account's `user.locale` (signed-out pages follow Accept-Language). The client no longer recognises answers by English words. It reads the rate-limit headers, the login form's structure, redirect targets and flash categories, the sidebar's `title` attribute for shelf names and the public flag, a `/send_selected` probe for "mail not set up", task shape and ids, and all of CWA's translations of "Unknown". English matches remain only as harmless fallbacks (rate limit without the header, SMTP when the probe fails, duplicate scan without an id). Details in API_NOTES §15.
- Language names are per locale, and CWA half-commits writes with unknown names (or clears the languages when none are known). `BookEditor` confirms every name with `/get_languages_json` and sends nothing otherwise. The account's language is stored in `syncState` (`sync.accountLocale`) at each full sync and drives provider and editor language choices (iOS's names for that language, as suggestions; the save check catches spellings CWA does not know).
- Fail safe: a listing without a total is an error; an empty listing never deletes stored books unless the OPDS feed agrees; unreadable shelf-feed or index entries, empty feeds the sidebar contradicts, unending feeds and shelf pages without `div.discover` all throw instead of reading as empty. `FailSafeSyncTests` cover 15 altered or truncated fixtures.
- `make test-contract` runs `CWAClientContractTests` a second time with the editor switched to German (`test-server/account_locale.py`, restored on exit), plus `CWALocaleContractTests`. German fixtures are in `Fixtures/cwa-4.0.8/locale/`.
- Tests (in the worktree, iPhone 17): `make build`, `make test`, `make test-optimized` pass; `make test-contract` passes (36 English, 36 German, header login, TLS, Kobo and session checks, UploadKit 3).
- Test server: one restart was needed for CWA's stale in-process custom-column value (500 on `/admin/book/19`); the snapshot is clean and all accounts are back to `en`.
- Unverified: locales other than German; the standard-login-disabled page on a real non-English server; a server with SMTP configured (the send probe is unit-tested only).
- Open: a library emptied on a server without OPDS access (browser sign-in) is never emptied locally (the safe side); whether the editor should fetch language suggestions from the server.

### First batch merged: results on `main` (2026-12-10)

- All four branches are merged. Conflicts: `SettingsView.swift` (Diagnostics and About sections added at the same place; both kept) and `API_NOTES.md` (two new §14; the locale section is now §15 and the four code comments that cite it were updated). One semantic break: a test fake in `BookEditorTests` lacked the `EditingRemote` requirements the other branch added; fixed.
- `make test` and `make test-optimized` pass on `main`: app 254, CWAClient 228 (+36 contract, skipped there), LibrarySync 120, LibraryStore 77, UploadKit 5.
- `make test-contract` passes on `main`: 36 in English, 36 with the editor in German, UploadKit/admin 3; the library snapshot shows 0 differences across the run.
- The first contract run after the merge failed three write tests (title sort recomputed, form changes to identifiers and the date not kept). The server log had `This session is in 'prepared' state` during the run, the known CWA state from the Phase 4 risks; after `devctl restart colophon-cwa-test` the same code passed. The error appeared again during the passing run (after the upload test's admin delete, as before) and the server was restarted once more afterwards.
- Not run on `main` yet: `make test-ui`. Not verified live: the capability probes and the write self-check (they are not in the contract suite yet).

### Plain HTTP, support range, onboarding, licence texts (items 1.6, 1.2, 1.20 and the Acknowledgements gaps, merged 2026-12-10)

- **Plain HTTP to named hosts** (`7ebb401`): ATS is `NSAllowsArbitraryLoads` alone in the app and ShareUpload (`NSAllowsLocalNetworking`, `NSAllowsArbitraryLoadsInWebContent` or `…ForMedia` would make iOS ignore it; a test reads the built Info.plist). The per-address "Use Plain HTTP" acceptance is the only gate: Test Address, Connect, failover, the launch address and the share extension send nothing to an unaccepted plain-HTTP address (`PlainHTTPGateTests`); the web sign-in sheet follows plain-HTTP pages only on the accepted host. Wording follows the address (`PlainHTTPExposure`): internet-looking hosts get a red, stronger warning. DISTRIBUTION.md has the policy and a review-notes justification. Side effect: provider cover previews and typed cover URLs may now load over http (no credentials).
- **Support range** (`ceaefb3`): `ServerSupport` words the policy (CWA 4.x; tested 4.0.8; other 4.x read-only until Settings → Editing; other versions and plain Calibre-Web not yet) on the connection screen, in Test Address and in Connect's refusals; a server without `/health` reads as "not Calibre-Web-Automated". Policy unchanged. The mapping matches the detail strings `CWAClient.serverVersion()` writes; typed errors would be sturdier.
- **Onboarding** (`3624b0e`): first-run introduction (once, skippable, Settings → About → Introduction); "Which Address?" sheet and mistake-only address hints on the connection form. `FeatureAvailability` explains every feature hidden by a permission, capability or server setting (`FeatureUnavailableNote`, Settings → Account → Permissions → What You Can Do); fixed in book detail, the bulk menu, Add Books (now stays visible without the upload permission and explains on tap), the shelf form, Needs Attention and Server Administration. Debug switches: `COLOPHON_UITEST_SIGNED_OUT=1`, `-ColophonColorScheme`, `-ColophonAccessibilityText`.
- **Licence texts** (`aa7837f`): `scripts/fetch-third-party-licenses.py` → `scripts/third-party-licenses/`: 95 npm packages of Readium's scripts (integrity-checked tarballs), Hypothesis v1.1763.0, CC BY 3.0 for OpenDyslexic, zlib for MiniZip. Not established: the Bitstream licence OpenDyslexic 2.001 refers to. approx-string-match 1.1.0 uses its author's later MIT LICENSE.
- Tests (worktree, iPhone Air): `make build`, `make test`, `make test-optimized` pass (app 284, CWAClient 228, LibrarySync 120, LibraryStore 77, UploadKit 5). UI: `IntroductionTests` (4, also the main one on iPad Air 11) and `AboutTests` pass. Not run: contract tests, full UI suite; the sign-in helpers and the tour/sign-in-method tests were updated to skip the introduction but not run.
- Unverified: plain HTTP to a named host on a device; feature notes with a real restricted account; VoiceOver on a device.
- Open: review-notes wording; the approx-string-match caveat. (The Bitstream licence question ended with OpenDyslexic's removal, below.)
- Screenshots: `~/Library/Mobile Documents/com~apple~CloudDocs/Agents/Screenshots/colophon/onboarding-*-20261210-192533.png`.

### OpenDyslexic removed (2026-12-10, owner's decision)

- The reader's font menu is Original, Serif and Sans Serif. A stored choice of OpenDyslexic reads as the book's own font and the other reading settings are kept (`Typeface.init(from:)`).
- Readium ships the font inside its resource bundles, so removing the option alone would still distribute it. A post-build step on the app target ("Strip OpenDyslexic fonts", `project.yml`) deletes the five files before signing; Readium only names them in a font declaration, so nothing fails without them. Its Acknowledgements entry and the fetched CC BY 3.0 text are gone, which closes the missing Bitstream licence question.
- Tests on `main` (iPhone 18 Pro): `make test` and `make test-optimized` pass, with `aRemovedTypefaceFallsBackToTheBooksFontAndKeepsTheRest` and `theAppShipsNoOpenDyslexicFontFiles` (it ignores the unshipped test bundle embedded in the host app); `AboutTests` (UI, iPhone 17e) passes.
- Unverified: the strip step in a Release archive (same phase, before signing; check the first TestFlight build with `find Colophon.app -iname '*dyslexic*'`).

### Live verification of safe writes and the merged UI suite (merged 2026-12-10)

- **Capability probes, live (fixed).** On CWA 4.0.8 a GET never finds a POST-only route: Calibre-Web's catch-all `/<data>/<sort_param>/…` GET route answers any 2–4-segment path with the library page (200; signed out, 302 to /login), so the 405 assumption never held. Write routes are now probed with `OPTIONS` (Flask answers it before the view, login check and CSRF; `Allow` lists POST only for routes that take it). A missing two-segment read route answers 308 to the trailing-slash path (absent); a wrong body kind is unknown. `CWACapabilityContractTests` (editor and admin): everything present on 4.0.8, no POST, no login. API_NOTES §14, §14.1.
- **Write self-check, live.** New `LibrarySyncContractTests`: passes on Pride and Prejudice with exactly two `series_index` POSTs; snapshot before/after 0 differences (enforced in `test-contract.sh`). CWA keeps a series number on a book without a series and takes the form's text ("1") back as exactly 1.0. API_NOTES §14.2.
- **Value-route fallback.** Exercised live by telling the client the toggle routes are absent (no server change): every read/archive transition lands through `read_status`/`is_archived` despite 4.0.8's toggle bug. A server whose value routes really set the value: fakes only.
- **Settings → Editing UI test.** Debug switch `COLOPHON_UITEST_UNTESTED_VERSION=1` / `-ColophonUntestedVersion YES` (`ServerVersion.appCompatibility`). `EditingAccessTests`: blocked controls with the reason, the explanation, the real self-check, mark read/unread, editing off. App fix: the self-check sheet and the turn-off confirmation were attached to a `Section` in the Settings list and never appeared, so "Turn On Editing…" did nothing. `uitest_cleanup.py` restores a self-check series number and the test book's read state.
- **Diagnostics:** `capabilities` and `writeAccess` blocks (no user data; the checked book id is left out).
- **Merge breaks fixed:** app — launch-argument switches ("YES" strings) were ignored by `object(forKey:) as? Bool` (now `UserDefaults.storedBool`), so ReaderTests read EPUB; a capability probe could re-store the account during sign-out (flaky `connectSyncAndSignOut`). Tests — AdminPanelTests scrolls to the admin row; SignInMethodTests closes the keyboard before "Use Web Page".
- **Tests (in the worktree):** `make build`, `make test`, `make test-optimized`, `make test-contract` (39 English, 39 German, the self-check suite) pass. Full UI suite: 18 of 27 passed on the first run; the 9 failures (AdminPanel and its knock-on failures in tests left signed in as admin, the Kobo reader, the SSO tap, and four caused by a build from the main checkout installed on the same simulator mid-run: the parent's `make test` after another merge) all pass after the fixes, re-run on a dedicated simulator. IPadTourTests passes on iPad Pro 13-inch (M5).
- **Server:** one `devctl restart colophon-cwa-test` (CWA's "prepared" state after the UI runs); final snapshot 0 differences, all accounts `en`.
- **Unverified:** an absence observed on a real server; the value routes on a server without toggle routes.
- **Lesson:** runs from the main checkout must not use a simulator an agent's UI suite is using.

### Both batches on `main`: full verification (2026-12-10, late)

Run from the main checkout with nothing else using the simulator or the test server (commit `9cb3db6` plus the live-verification merge).

- `make test` and `make test-optimized`: pass. App 288, CWAClient 230 (+39 contract, skipped there), LibrarySync 120 (+3 contract), LibraryStore 77, UploadKit 5.
- `make test-contract`: passes. 39 in English, 39 with the editor in German, the self-check suite, UploadKit/admin 3.
- `make test-ui` (iPhone 18 Pro, 50 minutes): 32 tests, 30 passed, 1 skipped (the iPad tour), **1 failed**: `SignInMethodTests.testWebSignInThroughAnSSOGatewayAndSigningInAgain` ("Web sign-in did not finish": the sheet was still on the sign-in page after Login was tapped on CWA's form). Run again alone through `scripts/test-ui.sh`, it passed (66 s). This is the same symptom as the unexplained single failure on 2026-12-10 (see "Found while testing" under the Shelfmark removal); the cause is still not known. `ScanWishlistTests` passed but took 813 s, far longer than before; not looked into.
- `IPadTourTests` was not run on `main` after the last merges (it passed in the live-verification worktree).
- Library snapshot before and after everything: 0 differences.

### Log privacy, privacy policy and store texts (items 1.11 and 1.15, drafts; merged 2026-12-10)

- **Logs**: nothing from the library, account, address or typing is logged public. Errors log `LogSafe.error` (type, case, code) public and their description private; request paths log `LogSafe.route` (no ids, UUIDs, Kobo tokens or queries; before, a session-lost Kobo request logged its token in public); the Fetch Metadata query is `.private(mask: .hash)` (Search Details and Share Details unchanged); bulk titles, upload states and server availability log case names (`logName`); the reader's resource path, the database path, same-server reasons and the raw version string are private or replaced. Book ids stay public (reviewed). `scripts/check-log-privacy.py` runs first in `make test` and fails on any public interpolation not safe by construction or on `scripts/log-privacy-allowlist.txt` (19 entries). Convention in ARCHITECTURE.md.
- **Privacy fixes**: a reinstall now deletes the Keychain sign-in an earlier installation left (iOS keeps Keychain items when an app is deleted; `ReinstallCleanup`; an update from an older build keeps its sign-in); sign-out now erases the bulk-edit journal (titles and chosen tag/series/shelf names).
- **Build fix**: the "Strip OpenDyslexic fonts" step now lists the Readium bundles as inputs; without them an incremental `make test-optimized` ran it before the bundles were copied again (`theAppShipsNoOpenDyslexicFontFiles` failed once). Reasoned from the log, not reproduced; the check of the first TestFlight archive still stands.
- **Drafts for the owner** in `docs/store/`: PRIVACY_POLICY.md (with a code-referenced fact appendix), PRIVACY_LABEL.md ("Data Not Collected", with reasoning per data type), LISTING.md (name options, subtitle, promotional text, description, keywords, category, age rating 4+ with the web-access question, export compliance with the CryptoSwift question, review notes), SCREENSHOTS.md (shot list from the public-domain test library; not taken), SUPPORT.md (FAQ). Placeholders are marked [OWNER: …]; supported-version sentences are marked ⟨versions⟩ for the version matrix.
- **Open**: provider cover images load directly from the provider's host whenever results or wishlist items are shown (disclosed; an off switch or loading through the server is a product decision); certificate pins (host, fingerprint) survive sign-out; whether an EPUB's external references load in the reader is untested; confirm `ITSAppUsesNonExemptEncryption = false` given CryptoSwift (used only for SHA-1 font de-obfuscation); confirm "No" for Unrestricted Web Access (Yes means 16+).
- **Tests** (worktree, iPhone Air): `make build`, `make test` (app 292, CWAClient 234, LibrarySync 121, LibraryStore 77, UploadKit 5) and `make test-optimized` pass. Not run: contract and UI suites.

### CWA version matrix (items 1.1 and 1.2, merged 2026-12-10)

- `make test-matrix VERSIONS=<tag>` checks a CWA release with one command: a fresh labelled container on its own loopback port and volumes (`test-server/matrix.sh`, ports in `matrix-versions.txt`), seed, the full contract run, cleanup. `make test-contract CWA_VERSION=<tag>` runs against a matrix server. A contract step now fails when its suites are skipped for lack of a server.
- Results (each version on a fresh server; table in `docs/COMPATIBILITY.md`): 4.0.7 and 4.0.8 pass everything; 4.0.6 passes all but one admin status route (500 on `/convert-library-status`) and one unexplained file-count change in one run; 4.0.0 lacks the single-field rating route and the OPDS magic shelves, re-encodes covers and creates a stray book on add-format; 3.1.4 differs in `/health` (always 503), sessions, shelves, upload and admin. There is no 4.x release after 4.0.8. Not run: 4.0.1 to 4.0.5, V3.0.4.
- **Policy**: tested = {4.0.7, 4.0.8} (`ServerVersion.testedVersions`); other 4.x versions are read-only until editing is turned on; 3.x is refused. `ServerSupport`, Settings → Editing and the store drafts say the same.
- Client fixes: a degraded (503) `/health` that names the version is still read, so the refusal can say why; on 3.x the edit role comes from the book page; a missing magic-shelf list is treated as none.
- Test fixes: `shelfLifecycle` matched a shelf by id alone (a magic shelf and a new regular shelf can share one on a fresh server). `SignInMethodTests` (the SSO test that failed once in the full run): a tap on Login could land on the keyboard, and the username was typed while the gateway's page was still showing (CWA logged `Login failed for user ""`); it now closes the keyboard and waits for CWA's own form.
- Known server states (docs/TEST_SERVER.md): a restart during an upload's processing leaves `/tmp/cwa_ingest_processing/*.processing`, which blocks duplicate scans until the file is removed; the "prepared" state also appears without its log line and is cleared by a restart.
- Tests (worktree): `make build`, `make test`, `make test-optimized`, `make test-contract` on 4.0.8 pass. Matrix containers, volumes and pulled images removed; `colophon-cwa-test` snapshot 0 differences.
- Open: a second run to admit 4.0.6 (`make test-matrix VERSIONS=v4.0.6`); a rating fallback through the full form for 4.0.0–4.0.x without the route; whether 3.x should connect read-only; the 4.0.0 edit failures need a rerun on a freshly restarted server before they are blamed on 4.0.0.

### All three batches on `main`: full verification (2026-12-10/11)

Run from the main checkout at `e7d349a`, with nothing else using the simulators or the test server.

- `make test` and `make test-optimized`: pass. App 292, CWAClient 242, LibrarySync 121, LibraryStore 77, UploadKit 5.
- `make test-contract` (CWA 4.0.8): passes. 39 in English, 39 with the editor in German, the self-check suite, UploadKit/admin 3.
- `make test-ui` (iPhone 18 Pro, 37 minutes): 32 tests, 31 passed, 1 skipped (the iPad tour), 0 failed. The SSO sign-in test that failed in the previous full run passed in the suite with its fix.
- `IPadTourTests` on iPad Pro 13-inch (M5): passes.
- Library snapshot before and after everything: 0 differences.

### Privacy review follow-ups (merged 2026-12-11)

- **Provider cover previews off by default** (`14b261d`). Every load from a host other than the user's server goes through `ProviderImageFetcher` (`App/Features/ProviderImages/ProviderImageGate.swift`): its own cookie-less session and cache. It refuses a request unless Settings → Privacy → "Load Cover Previews from Providers" is on or the user tapped Load Preview on that image. `scripts/check-network-call-sites.py` (in `make test`) fails on any unreviewed `AsyncImage`/`URLSession`/web view/`Data(contentsOf:)` call site. Tests: `ProviderImagePrivacyTests` (with the switch off, no provider request during a search, an ISBN lookup, the comparison screen or the wishlist; the test's screens are drawn in the host's window scene, fixed in `1171d09`); `ProviderCoverPreviewTests` (UI). Wishlist items keep the provider's image address and request it only with the switch on or after Load Preview.
- **Certificate pins only for the profile's addresses** (`a99b257`, `7bd79ed`). `CertificateTrustStore.forgetAll(except:)`. Sign-out removes all pins. A launch without a profile removes pins from an abandoned sign-in. `completeConnection` and `updateAddresses` remove pins of addresses not in the profile. Trust on first use is unchanged.
- **Reader kept off the network** (`26da1c0`). Measured by `ReaderRemoteContentTests` (UI, synthetic library, loopback host): without the policy an EPUB page loaded 8 of 8 remote resource kinds, with it none. `ReaderContentPolicy` adds a CSP to every HTML page through `onCreatePublication` (only the book's own resources; no book scripts) and removes meta refresh and connection hints. Readium gets `NoNetworkHTTPClient`. Tapped EPUB/PDF links open in Safari/Mail (http, https, mailto only). Readium 3.11.1 offers no web view configuration, content rules or navigation delegate, so the policy works on the book's pages instead. Debug-only switches: `-ColophonReaderAllowsRemoteContent YES`, `COLOPHON_UITEST_READER_BOOK`/`_FORMAT`. Not covered: SVG pages in the spine.
- **Clear Caches** also empties the provider-preview cache. The diagnostics export carries `features.providerCoverPreviews`.
- **Documents** (`20c1e1d`): PRIVACY_POLICY.md (text and appendix), PRIVACY_LABEL.md (reasoning only; still "Data Not Collected"), SUPPORT.md, ARCHITECTURE.md.
- Verified in the worktree on iPhone Air: `make build`, `make test`, `make test-optimized`; UI tests `ReaderRemoteContentTests` and `ProviderCoverPreviewTests`.
- Open: a pin trusted in the address editor and then cancelled stays until the next address edit or sign-out; SVG pages in the spine are not protected; a gateway host that is not one of the profile's addresses loses its pin at the end of sign-in (for the gateway work).

### Large libraries and 4.0.6 (items 1.4, 1.5 and the 4.0.6 rerun; partly done, merged 2026-12-11)

Stopped by the disk incident below; what was coherent is merged.

- **4.0.6 stays untested.** Its "two files" result came from CWA up to 4.0.6 (and 3.x) converting every book to KEPUB whenever the Kobo "Create/View" token page is opened (`cps/kobo_auth.py`; gone in 4.0.7). The reader opened that page by itself to read the token, so this was an app defect on those servers: one open added a KEPUB to 29 of 34 books. `koboAuthToken()` now reads `/health` first and below 4.0.7 refuses with `KoboSyncError.tokenPageChangesLibrary` (the user pastes the token in Settings → Reading) (`9817e86`). With the fix one rerun passed apart from the known 500 on `/convert-library-status` and one `Permission denied` on the upload test's admin delete, minutes before the disk filled; one more clean run is needed (`MATRIX_INSTANCE=… MATRIX_PORT=… MATRIX_SKIP_MAIN=1 make test-matrix VERSIONS=v4.0.6`).
- **Admin**: a job status route that fails shows "Not Reported" with an explanation instead of "Unknown" (`4478bc8`).
- **Spotlight is incremental** (`8f7929e`): it rebuilt the whole index whenever any book changed; at 20,000 books (iPhone 17 simulator) that took 74 s and then failed. One changed book now takes 0.45 s. Other costs at 20,000 books: unchanged check 0.42 s, first full index 0.92 s, widget snapshot 0.03 s.
- **Tooling** (`b1217e1`, `c5e6546`): `make bench-sync`, `LibrarySyncBenchmarks`, `test-server/biglib.py` (calibre's library API through `calibre-debug`: about 15 books/s; `calibredb add -r`: 11 books/s), `bench_report.py`; `MATRIX_INSTANCE`, `MATRIX_PORT` and `CONTRACT_TLS_PORT` let several matrix servers run at once. The benchmark compiles but has never run end to end: **there are no sync numbers yet.**
- Found by reading the code, waiting on measurements: shelves, Spotlight and the widget update only after the whole details pass (one Basic-auth request per book), so on a large library shelves would arrive tens of minutes after sign-in; the 30-day details refresh comes due for the whole library at once; progress has no time estimate.
- Not started: library shapes (1.5). Not run in that worktree: `make build`, `make test`, `make test-optimized`, the contract suite.

### Disk-full incident (2026-12-11, about 04:50 UTC)

- The Mac's disk filled (105 MB free): eleven agent worktrees each held 3–4 GB of build output that the parent had not cleaned up, the Docker VM's disk image had grown to 39 GB, and a 20,000-book load was running. The Docker VM (colima) then got I/O errors on every write: all containers unhealthy, containerd's metadata store unwritable.
- Recovery: build output of finished worktrees deleted (35 GB back); with the owner's go-ahead `colima restart`. `colophon-cwa-test` is Ready again and its library snapshot shows 0 differences from the last verified state. The unrelated `squaredaway-pipeline-test-20261111-source` Postgres container came back by its restart policy, ran its automatic recovery and accepts connections (its log: last known up 2026-12-10 20:58 UTC, nothing to redo). The stopped agent's matrix servers, their volumes and the 4.0.6 image were removed.
- For later runs: delete a worktree's `.build` when its branch is merged; check free space before starting a batch; the Docker VM's data disk is 40 GB, so a large test library must be budgeted against it.

### 1.9 Sign-in gateways verified (merged 2026-12-11, branch t3/verify-signin-gateways)

- Run in the app (XCUITest `GatewayTests`, fixtures `test-server/gateways/{authelia,oidc,basic-auth}`, all loopback, private CA, CWA 4.0.8): Authelia 4.39 (gateway + CWA form, single sign-on, `/books/` prefix), oauth2-proxy 7.12 + Dex 2.44, CWA's own generic OIDC (Dex), HTTP Basic at Caddy. Each: Test Address → sign-in → sync → download → edit → background upload → gateway/CWA session end → Kobo → second address (failover) → sign out. Results: docs/COMPATIBILITY.md "Gateways (1.9)"; guidance: docs/store/SUPPORT.md "Sign-in gateways". The Authelia and oauth2-proxy runs predate the last two fixes below and were not repeated.
- Fixed, each with a test: gateway 401 and same-host sign-ins recognised (Authelia, oauth2-proxy's bare 401, authentik/Cloudflare/Pomerium paths); the Kobo-blocked message names the gateway; failover keeps checked gateway addresses; a proxy's Basic header is not overwritten (plus Add Proxy Password…); a private-CA sign-in host can be trusted in the sheet and its pin is kept with its address (`ServerAddress.signInHosts`, so the pin cleanup leaves it); web profiles are asked to sign in at a second address; Secure cookie over plain HTTP is explained; 502/503/504 starts a failover round; sync runs again after a switch; sign-in continues at the identity provider after trusting its certificate.
- Not verified: authentik (Docker disk budget; detection unit-tested on recorded answers), Cloudflare Access and Tailscale (external services; documentation only), the share extension (not drivable), a second address for CWA's own OIDC, Headers Only with Authelia's credentials in the app, plain HTTP to another machine.
- Open: `make test-contract CWA_VERSION=v4.0.8` on a matrix server reads helper data from `colophon-cwa-test` unless `COLOPHON_CWA_CONTAINER` is set; CWA 4.0.8 can map custom columns wrongly right after seeding until a restart (`matrix.sh seed` should restart); Test Address suggests Password for a CWA with an OIDC button.

### All four batches: full verification on `main` (2026-12-11)

- `make test` and `make test-optimized` pass (app 323, CWAClient 266, LibrarySync 121, LibraryStore 77, UploadKit 5). Two checks written on separate branches flagged the new Spotlight indexer after the merge (a fixed word in a log line, a read of its own digests file); both recorded as reviewed.
- `make test-contract` on 4.0.8 passes: 39 English, 39 German, self-check, UploadKit/admin 3.
- `make test-ui` on iPhone 18 Pro: 44 tests, 35 passed, 7 skipped (the six `GatewayTests`, which need their fixtures, and the iPad tour), 2 failed in `SignInMethodTests`; both were test defects from the longer sign-in form (the Connect button not yet created in the lazy form; the Return key of a keyboard already closing) and pass after the fix. `IPadTourTests` passes on iPad Pro 13-inch (M5). Library snapshot: 0 differences.
- **Test-server finding:** after the disk incident `colophon-cwa-test` kept `/tmp/cwa_ingest_processing/<hash>.processing` from an import cut off at 03:41 UTC. With it CWA never runs its post-import follow-up, `/config/cwa_ingest_batch_dirty` stays, and every duplicate scan answers 409 "ingest in progress" (the admin contract test then times out). Removing the stale marker fixed it; a restart does not, because `/tmp` is in the container's layer. A real server whose import is interrupted would show the same: worth a line in SUPPORT.md.
- Lessons for runs: one UI suite at a time on the Mac (a second agent's simulator tests push the load past 30 and produce lost connections and focus failures); four contract runs and two UI runs in an hour exhaust CWA's login limit.

### TestFlight 0.1 (7) (2026-12-11)

- Archived from commit `210c0d8` (Release, `CURRENT_PROJECT_VERSION=7`) and uploaded; App Store Connect answered "Upload succeeded" (processing). The next build must be 8 or higher.
- Checked in the archive before upload: no OpenDyslexic font files (`find Colophon.app -iname '*dyslexic*'` prints nothing, so the strip step works in a Release archive); privacy manifests present for the app, ShareUpload and Widgets.
- First build with the public-release work: read-only on untested CWA versions, diagnostics export, onboarding, plain-HTTP acceptance, provider cover previews off by default, reader kept off the network, gateway sign-in fixes. None of it has been tried on a device yet.

### Release plan 1.1 (4.0.6), 1.4 and 1.5 (merged 2026-12-11, branch t3/large-library-release-readiness)

- **4.0.6 admitted** (tested, writes on: 4.0.6, 4.0.7, 4.0.8) after a clean matrix run on a fresh server; its two differences are in COMPATIBILITY.md notes e, n, o (Kobo: 3 refused token checks per minute; the conversion status route answers 500, shown as "Not Reported").
- **Large libraries** (docs/PERFORMANCE.md; Release builds, CWA 4.0.8): browsable at 15.5 s (20,000 books) / 48 s (50,000); shelves, Spotlight and the widget at 55 s / 191 s (they used to wait for the details pass, about 17 minutes at 20,000); details pass server-bound at about 20 books/s, concurrency 2, with a time estimate, paused in Low Power Mode and Low Data Mode, a failure part-way is a pause; the 30-day details refresh is spread at 1/30 of the library per sync; exact comma tags come from the OPDS pass. `make bench-sync` runs end to end. Ratings still come only from `/ajax/book` (nothing sorts or filters by rating).
- **Library shapes** (COMPATIBILITY.md "Library shapes"; `test-server/shapes.py`, `LibraryShapesTests`, `CWAShapesContractTests`): fixed download-role detection (the sidebar's "Downloaded Books" link counted as a download link), Chinese and Japanese substring search, download file names over 255 bytes, a redirected shelf page read as an empty shelf. Known and documented: CWA hides series-type and composite custom columns; `/ajax/book` returns books a restricted user's denied tag hides (the app never asks for them); Greek search needs its accents; comics download and share but do not open in the reader; CBR tested only as a renamed ZIP.
- **Verified on `main` after the merge:** `make test` and `make test-optimized` (app 328, CWAClient 277, LibrarySync 132, LibraryStore 84, UploadKit 5); `make test-contract` on 4.0.8 (44 English, 44 German, self-check, admin/upload 3); `make test-ui` on iPhone 18 Pro: 44 tests, 37 passed, 7 skipped (six `GatewayTests`, the iPad tour), 0 failed; `IPadTourTests` on iPad Pro 13-inch (M5); library snapshot 0 differences.
- **Test-server finding, corrected:** the stale import marker comes from restarting the container within seconds of an upload (the parent's own restart after a contract run), not only from the disk incident. `scripts/test-contract.sh` now removes markers older than two minutes from the test container before it starts.
- Open questions left as they are for a later release: comics in the reader, Greek accent folding, a stored sort key (title/author sort about 150 ms at 50,000), the cover-from-URL contract test reaching gutenberg.org, reporting the `/ajax/book` leak to CWA (the owner's call).

### Scrolling measured on the simulator (2026-12-11)

- `FrameGapMonitor` (debug only) and `LargeLibraryScrollTests.testFrameGapsWhileFlinging`: late display-link callbacks while the library is flung. Grid: worst gap 73 ms at 5,000 and at 20,000 books. **List layout: 365 ms at 5,000 and 1.9 s at 20,000**, several stalls per fling (debug build): SwiftUI's `List` walks every row again whenever it is invalidated (docs/PERFORMANCE.md "List layout stalls"). The test expects the list to fail until fixed.
- `BookCollectionModel.apply` no longer re-assigns an unchanged id list.
- Fixed in the next subsection. Not in TestFlight 0.1 (7), which also predates the large-library merge.

### Settings sub-screens and Kobo position-sync options (2026-12-11)

- **Settings reorganized into sub-screens:** the root Settings screen now groups detail settings into compact rows with trailing summaries — **Server & Editing** (`ServerAndEditingSettingsView`), **Kobo Sync** (`KoboSettingsView`), **Offline & Storage** (`OfflineStorageSettingsView`, combining offline covers and downloaded books), **Appearance** (`AppearanceSettingsView`, combining App Icon and iPhone Tab Bar toggles; iPad keeps App Icon directly in Preferences), **Privacy** (`PrivacySettingsView`), **Diagnostics** (`DiagnosticsSettingsView`, combining support export/crash reports and Sign-In session renewals), and **About** (`AboutSettingsView`). All existing options and accessibility identifiers are preserved inside their sub-screens; `ServerSupport` and `CWAClient` Kobo error copy updated to match the new paths (`Settings → Server & Editing`, `Settings → Kobo Sync`).
- **Kobo position-sync mode and background flush:** added `ReadingCenter.PositionSyncMode` (`whileReading`, `onClose`, `manual`), configurable in **Settings → Kobo Sync → Update Position** (default `whileReading`). Closing a book now saves locally first and sends the Kobo update in the background under a `UIApplication` background task assertion so dismissal stays instant and backgrounding/exiting does not get suspended mid-request. Concurrent pushes for the same book (such as `.inactive` followed by `.background`) are deduplicated.
- **Verified (iPhone 18 Pro simulator):** `make generate` and `make test` pass (log privacy + network call sites + App 333, CWAClient 277, LibraryStore 84, LibrarySync 132, UploadKit 5). Offline UI tests pass: `SettingsNavigationTests`, `ProviderCoverPreviewTests` (light), `AboutTests`, `DiagnosticsExportTests`, `IntroductionTests.testIntroductionFromSettingsAbout`, `TabBarTests.testInteractiveTabSwipe`. Live-server UI tests (`EditingAccessTests`, `AdminPanelTests`, `GatewayTests`, `TabBarTests.testOptionalTabsAndSwipingBetweenTabs`) updated for the sub-screens but not run against the local test server yet.

### List layout stalls in large libraries fixed (merged 2026-12-11, branch t3/fix-large-library-list-stalls)

- The list layout froze for a time proportional to the library: 0.3–0.4 s at 5,000 books, 1.4–1.7 s at 20,000, 3.7–4.2 s at 50,000 (debug and `-O`). SwiftUI's `List` built every row each time it was invalidated, because row structure varied: the three-branch `BookRowActionsModifier` and the per-row choice between selecting and browsing. It was invalidated by the collection screen re-rendering on every `ServerReachability.availability` change (the toolbar's Add Books button reads it through `writeBlockReason`) and by rows switching modifier branches as their page loaded.
- Fix: one row structure (a single chain of modifiers whose contents change), a list-level select/browse choice in `BookListRows`, the same per-section choice in Recently Added; `bookRowActions` for list rows and `bookCellActions` for grid cells. Worst gap now 76–86 ms at 5,000, 20,000 and 50,000 books (grid 73–100 ms). The frame gap test holds the list to the grid's bar (no expected failure).
- The shelf Remove swipe button is red through `.tint(.red)` instead of `role: .destructive`: with the flattened row that role made the collection view abort on iPad ("invalid number of items in section"; the list deleted the row itself while the shelf's ids still held the book). New `ShelfRowSwipeTests` (iPhone; it does not reproduce the abort, `IPadTourTests` does).
- **Verified on `main` after the merge** (which also contains `1ab43bf`, the Settings sub-screens and Kobo position-sync options from another session): `make test` and `make test-optimized` (app 333, CWAClient 277, LibrarySync 132, LibraryStore 84, UploadKit 5); `make test-ui` on iPhone 18 Pro: 47 tests, 40 passed, 7 skipped (six `GatewayTests`, the iPad tour), 0 failed; `IPadTourTests` on iPad Pro 13-inch (M5); library snapshot 0 differences. Not run: `make test-contract` (no package code changed since its last pass).
- Not verified: on a device; the scroll position when bulk selection starts far down a long list; VoiceOver and Dynamic Type by hand.
- Open, harmless now: the Add Books button could read `writeBlockReason` in its own small view; `OfflineLaunchTests` hard-codes three books without a cover, so it fails on a freshly seeded server.

### TestFlight 0.1 (8) (2026-12-11)

- Archived from commit `da61439` (Release, `CURRENT_PROJECT_VERSION=8`) and uploaded; App Store Connect answered "Upload succeeded" (processing). The next build must be 9 or higher.
- Checked in the archive before upload: no OpenDyslexic font files; no `FrameGapMonitor` symbols (debug only).
- New since 0.1 (7): 4.0.6 tested, large-library sync (shelves, Spotlight and widget before the details pass; time estimate; spread refresh), library-shape fixes, the list layout scrolling fix, and the Settings sub-screens with Kobo position-sync options (`1ab43bf`, another session). None of it has been tried on a device yet.

## Home, Library, Search and Settings tabs; one menu; reader controls (2026-12-11)

Asked for by the owner with screenshots of Apple Books and an audiobook app: too many controls at the top of the first screen; search belongs at the bottom, in the tab bar, with its own screen; Add should not be in the top bar; Select, Add, the layout and the sort belong in one overflow menu as in Apple Books; a Home tab with Continue Reading, Recently Added and a few more sections; the whole collection on a Library tab; the reader closer to Apple Books. Tabs: Home, Library, Search, Settings.

**What changed**

- **Tabs** (iPhone and compact iPad windows): Home, Library, Search, Settings, always these four. The app opens on Home. Swiping sideways still moves between tabs, now across four.
- **Home** (`App/Features/Home/HomeView.swift`), rows that scroll sideways:
  - Continue Reading (books being read, with the percent on the cover; a tap opens the reader). Hidden when nothing is being read.
  - Recently Added: the 20 newest; the title opens the full Recently Added screen (with its Needs Attention card). The count of books added since the last visit, which the optional tab used to carry as a badge, is a "N new" pill beside the title.
  - Recent Series: the 12 series that most recently gained a book, each shown by its first book with the number of books; a tap opens the series.
  - Shelves: a card per shelf; the title opens the shelf list (where shelves are created). Shown without shelves too, with one line of explanation, so that screen stays reachable.
  - One row for each of the three most used tags, 12 books each, unread first, a different pick each day; the title opens the whole tag.
  - Archived books are left out everywhere. Pull to refresh syncs. On iPad, Home is the first row of the sidebar (⌘0).
- **Library**: the whole collection as before (grid or list, filter chips, sync line, count). Its top bar has one button, "…", with Select, Add Books…, Filters…, Grid / List, and Sort By (the four sorts, and the direction one level down so the menu fits a phone without scrolling). While selecting, the button is Cancel. Continue Reading moved to Home.
- **Search**: its own tab. Tapping it puts the cursor in the field at once (swiping to it does not raise the keyboard). Nothing is listed before a search. Results use the layout chosen in the Library; Sort, Filters and Select sit above the results while the field is active (the system hides the top bar's buttons then). Closing the field clears the search. Filters set here are separate from the Library's.
- **Reader**: a round close button at the top left and the book's title, small and grey, centred; at the bottom a thin position bar (drag or tap to move) with the chapter and percent under it, and one round "…" button for Contents, Themes & Settings and Sync Position with Kobo. No bars over the page: a reflowable EPUB's text is laid out clear of the controls (Readium's content inset), so they can stay visible as in Apple Books; a tap in the middle still hides and shows them. PDFs and fixed-layout books stay full-page.
- **Retired**: the optional Recently Added and Shelves tabs, their switches (Settings → Appearance → Tab Bar; Appearance itself is gone and App Icon is a row in Preferences again) and the "Browse" section of the Filters sheet. Home leads to both places. The two stored switches are removed from the preferences at launch (`RetiredData.optionalTabPreferenceKeys`). The diagnostics export no longer lists them.
- `colophon://home` and `colophon://search` are new links.

**Decisions made without asking (say if you want any of them different)**

1. Search is an ordinary tab, third in the bar. With Apple's search role (`Tab(role: .search)`) iOS 27.2 always draws it last, after Settings, whatever the declared order; you asked for Home, Library, Search, Settings. Its field is at the top of the Search screen, as iOS 27 places it for an inline tab.
2. The optional tabs are gone rather than kept beside the new four (six tabs would not fit a phone).
3. The reader has no bookmark button: bookmarks are not built (R3). The space at the top right is left empty for it. It shows "chapter · percent", not "13 of 687": the reader has no page numbers for reflowable books.
4. "Remove Downloads" from the Apple Books menu is not in ours; downloads are managed in Settings → Offline Storage and on each book.
5. The Shelves row sits above the tag rows on Home (your own collections before automatic ones).
6. Search starts empty instead of listing the whole library, which the Library tab now does.

**Two things found on the way**

- The server-unavailable banner was a top safe-area inset. On iOS 27.2 that blurs the screen's large title away (it was already so on Settings before this change; the Library hid it behind its search field). The banner is now stacked above the content (`.serverStatusBanner()` is a modifier), and the titles show. A first version of that fix wrapped the view in a closure and crashed Settings in the Swift runtime (copying the form's value); the UI tests caught it before any commit.
- Home's "day" for the tag rows first came from `Calendar.ordinality(of: .day, in: .era)`, which changes at midnight in Greenwich, not here; a unit test caught it. It now uses the local year and day of the year.

**Verified** (iPhone 18 Pro simulator, iOS 27.2, local test server CWA 4.0.8)

- `make build` succeeds. `make test` and `make test-optimized` pass: 843 tests each (app 337, CWAClient 277, LibraryStore 92, LibrarySync 132, UploadKit 5), with the log-privacy and network call-site checks.
- The Home read (`LibraryStore.homeOverview`, one transaction for every section): 3.7 ms at 5,000 books, 12 ms at 20,000 (`HomeOverviewTests.staysFastInALargeLibrary`, row in `docs/PERFORMANCE.md`).
- `make test-ui`, 47 tests, run twice in full:
  - First run: 36 passed, 7 skipped, 4 failed. One was the app (Home's screen identifier replaced the banner's, so `OfflineLaunchTests` could not find the banner; fixed in `HomeView`); three were the tests (Search still showing a pushed book, the share sheet's Close mistaken for the search field's, a tab tap lost to a late Save Password prompt). All four passed afterwards.
  - Second run, on the final app code (commit `4ba137c`): 38 passed, 7 skipped, 2 failed. `SettingsNavigationTests` asked whether a Settings row was hittable while the list had it clipped under the banner, which XCUITest reports as a failure (helper fixed to look at the frame first); `SignInSmokeTests` met the app's own sign-in limit after the two sign-in tests before it ("Too many sign-in attempts"). Both passed when rerun together afterwards.
  - The 7 skipped: six `GatewayTests` (they need `scripts/test-gateways.sh`; not run for this change) and `IPadTourTests`, which then passed on its own on the iPad Pro 13-inch (M5) simulator.
  - No single run of the whole suite was green; every test has passed on the final app code.
- By eye in the simulator: Home (synthetic library and the test server, with Continue Reading), the Library title and "…" menu, selection, Search before and after a query with Sort, Filters and Select, the Settings title with the banner showing, the titles collapsing on scroll with the banner pinned, and the reader's controls on an EPUB (cover page and a text page; the text clears the controls; a tap in the middle hides them).

**Not verified**

- Anything on a device. In particular: how the reader's position bar and round buttons feel with a thumb, and Home's rows against the tab swipe (a sideways row blocks the swipe; between rows it works).
- The reader's new controls in landscape, in the dark themes and over a PDF by eye (the PDF reader test passes).
- `GatewayTests`; they do not touch these screens beyond the sign-in they already covered.
- Known and older than this change: XCUITest waits 60 s for the app to idle after a long press on a library row ("App animations complete notification not received", six times in a run, also in runs from before this change). The tests pass; the cause is not found.

**TestFlight 0.1 (9)**

- Archived from commit `4ba137c` (Release, `CURRENT_PROJECT_VERSION=9`) and uploaded at the owner's request while the second UI run was still going; App Store Connect answered "Upload succeeded" (processing). The next build must be 10 or higher.
- Checked in the archive before upload: build 9 on the app and both extensions; no OpenDyslexic font files; privacy manifests present for the app, ShareUpload and Widgets; no `FrameGapMonitor` symbols.
- The app code in it is the code the second UI run tested; the two fixes after it are in the tests only.
- New since 0.1 (8): everything in this section. None of it has been tried on a device yet.

### Home and Library grid cover size (2026-12-12)

- Extracted `BookGridMetrics` (`App/Features/Books/BookCollectionView.swift`) and shared its width calculation with `HomeView` (`ContinueReadingSection`, `HomeBookLink`, `HomeSeriesCard`) so Home's book and series covers match the Library grid's cover dimensions at every window width and Dynamic Type size. Library list rows keep their compact thumbnails.
- **Verified** (iPhone 18 Pro simulator, iOS 27.2): `make test` passes (846 tests across app and packages, including 3 new `BookGridMetricsTests`); offline UI test `TabBarTests.testInteractiveTabSwipe` passes with an assertion that Home's book card width matches the Library grid's card width.
- **Not verified**: on a physical device or iPad simulator by eye; server-backed UI tests were not rerun for this layout-only change.

### Favorites synced via a private "Favorites" shelf (2026-12-12)

- CWA v4.0.8 has no built-in favorite/like boolean flag; at the owner's choice, Favorites sync via a private regular shelf on CWA (matching an existing private "Favorites" or "Favourites" shelf case-insensitively, or creating a private "Favorites" shelf on the first favorite without triggering CWA's EPUB metadata rewrites).
- **Store & Sync**: `FavoritesShelf`, `LibraryStore.favoritesShelf()`, `favoriteBookIDs()`, `observeFavoriteBookIDs()`, `HomeOverview.favorites` / `favoritesShelf` (non-archived books in shelf order), and `ShelfEditor.ensureFavoritesShelf()` (checks the server before creating to avoid duplicates across devices).
- **Actions & UI**: optimistic `LibraryActions.setFavorite` with rollback, Undo toast, and coalesced shelf creation; a **Favorites** horizontal section on Home (above Recently Added, opening the full Favorites shelf); Favorite / Favorited button and status badge on Book Detail; Favorite / Remove from Favorites in book context menus and accessibility actions; heart icons for the Favorites shelf across Home, Shelves, the shelf picker, Book Detail, and the iPad sidebar.
- **Verified** (iPhone 18 Pro simulator, iOS 27.2): `make build` and `make test` pass (851 tests across app and packages, including 5 new tests in `HomeOverviewTests`, `ShelfEditorTests`, and `LibraryActionsTests`).
- **Not verified**: against the live local test server or a physical device (UI tests and contract tests were not run for this change).

### Book Detail actions cleanup (2026-12-12)

- Replaced the multi-row `FlowLayout` of 11 bordered pills on `BookDetailScreen` (`App/Features/BookDetail/BookDetailScreen.swift`) with a native SwiftUI layout matching the Library tab:
  - Full-width `.borderedProminent` capsule `Read` / `Continue` CTA (`ReadControl`).
  - One equal-width row of native `.bordered` quick actions (`Favorite`, `Read`, `Shelves`, and `Download` when downloadable formats are available; collapses to 3 equal buttons without Download and wraps to 2×2 at Accessibility Dynamic Type sizes).
  - A native `.topBarTrailing` `Menu` (`detail.more`, `ellipsis`) holding `Send To…`, `Archive` / `Unarchive`, `Edit Book` (`Edit Metadata…`, `Replace Cover…`, `Fetch Metadata…`, `Auto-Tag…`), and `Add Format…`.
- Updated `AppUITests` (`UITestSupport` helpers `openBookMenu` / `chooseInBookMenu`, plus `EditingTourTests`, `FetchMetadataTests`, `CustomColumnEditTests`, `NeedsAttentionTests`, `EditingAccessTests`, and `OfflineLaunchTests`).
- **Verified** (iPhone 18 Pro simulator, iOS 27.2): `make test` passes (851 tests across app and packages); offline UI test `NeedsAttentionTests.testAutoTagBookDetailAndBatchNeedsAttention` passes (confirming `ColophonUITests` compiles and the `detail.more` menu opens and triggers `Auto-Tag…`).
- **Not verified**: server-backed UI tests (`EditingTourTests`, `FetchMetadataTests`, `CustomColumnEditTests`, `EditingAccessTests`, `OfflineLaunchTests`, `BrowsingTourTests`) or physical device / iPad layout by eye.

### TestFlight 0.1 (10) (2026-12-12)

- Archived from commit `a052d6c` (Release, `CURRENT_PROJECT_VERSION=10`) and uploaded; App Store Connect answered "Upload succeeded" (processing). The next build must be 11 or higher.
- Checked in the archive before upload: build 10 on the app and both extensions (`ShareUpload`, `Widgets`); 0 OpenDyslexic font files; privacy manifests present for all three bundles; 0 `FrameGapMonitor` strings; new `detail.more` / `home.favorites` identifiers present.
- New since 0.1 (9): Home & Library grid shared cover size (`dedec02`), Favorites synced via private "Favorites" shelf with Home section (`91c7823`), and the native SwiftUI Book Detail action row + `•••` toolbar menu cleanup (`a052d6c`). None of these changes have been tried on a physical device yet.

### App Store release kit, screenshots & GitHub README (2026-12-12)

- Captured 17 App Store screenshots from the public-domain test library on the disposable local CWA test server (`http://127.0.0.1:18083`) with vintage/clean public-domain covers, proper titles/metadata, `9:41` status bars, zero server URLs/credentials on screen, and stripped alpha channels (`hasAlpha: no`, 24-bit RGB PNG):
  - `docs/store/screenshots/iphone-6.3/` (`1206×2622`, 7 shots on iPhone 18 Pro)
  - `docs/store/screenshots/iphone-6.9/` (`1320×2868`, 6 shots on iPhone 18 Pro Max)
  - `docs/store/screenshots/ipad-13/` (`2064×2752`, 4 shots on iPad Pro 13-inch M5)
- Generated web-sized README screenshots in `docs/images/` (8 PNGs, 2.6 MB total) and revamped `README.md` with iPhone + iPad galleries, accurate current features (offline Readium reader + Kobo sync, Home & Favorites, Apple Intelligence Auto-Tag, redesigned Book Detail), CWA compatibility table, and links to `docs/store/`.
- Updated `docs/store/LISTING.md` (with Owner Pre-Submission Checklist, verified character limits, updated description/Favorites/Book Detail/Search/reader copy, and inline ATS justification + updated App Review Notes), `docs/store/SCREENSHOTS.md`, `docs/store/SUPPORT.md` (updated Settings paths + Favorites FAQ), and `docs/store/PRIVACY_POLICY.md` (updated Settings paths).
- Restored the disposable local test server cleanly to its canonical 36-book seeded state and stopped `colophon-cwa-test`.

### Inline large titles on iPhone root tabs (2026-12-13)

- Switched the four iPhone root tabs (`Home`, `Library`, `Search`, `Settings`) to `.toolbarTitleDisplayMode(.inlineLarge)` when `app.navigator.usesTabs` is true (`HomeView`, `CollectionScreen` for `.library`/`.search`, `SettingsView`), eliminating the empty 44 pt upper navigation bar gap above `Home`/`Settings` and aligning `Library` inline with its trailing `•••` button. Pushed screens and iPad (`usesTabs == false`) retain `.automatic`.
- **Verified** (iPhone 18 Pro simulator, iOS 27.2): visually checked all four tabs; `make test` passes.
- **Not verified**: iPad sidebar layout by eye or physical device.

### Sync status moved from Home and Library into Settings (2026-12-13)

- Removed the `"Updated …"` / `"Syncing…"` `SyncStatusLine` from the top of `HomeView` and `LibraryView` so switching tabs and background syncs don't pop in or shift content vertically. Real sync failures (when the server is reachable) still show a compact `SyncFailureLine` with Retry.
- Placed `SyncStatusLine` in the `Settings → Sync` section footer (`SettingsView.swift`) and updated UI tests (`UITestSupport`, `BrowsingTourTests`, `GatewayTests`, `SignInMethodTests`) to check `sync.status` in Settings via `waitForSyncUpdated()`.
- **Verified** (iPhone 18 Pro simulator, iOS 27.2): visually checked Home, Library, and Settings; `make test` passes and `ColophonUITests` compiles (`build-for-testing`).
- **Not verified**: live server-backed UI test execution (`BrowsingTourTests`, `GatewayTests`, `SignInMethodTests`) or physical device.

### No auto-keyboard on Search tab switch (2026-12-13)

- Stopped incrementing `AppNavigator.searchActivations` on tab switches (`tab = .search`), so tapping or swiping to the Search tab opens cleanly without popping up the keyboard (`searchActivations` still increments for explicit `navigator.open(.search)` deep links/shortcuts). Updated `NavigationTests` and `BrowsingTourTests`.
- **Verified** (iPhone 18 Pro simulator, iOS 27.2): visually verified Search tab opens without keyboard; `make test` passes and `ColophonUITests` compiles (`build-for-testing`).
- **Not verified**: live server-backed `BrowsingTourTests` run or physical device.

### Single-line cover card titles and tight title/author spacing (2026-12-13)

- Updated `BookGridCell` (`BookCells.swift`) and `HomeBookCard` / `HomeSeriesCard` / `ContinueReadingCard` (`HomeView.swift`) to single-line titles and single-line authors (`lineLimit(1, reservesSpace: true)` at standard text sizes, `3/2` lines at accessibility sizes in `BookGridCell`) grouped in a `2 pt` VStack (`6 pt` below the cover), eliminating the detached-author gap under single-line titles while preserving uniform grid/row height.
- **Verified** (iPhone 18 Pro simulator, iOS 27.2): visually checked Home and Library; `make test` passes.
- **Not verified**: iPad layout by eye or physical device.

### TestFlight 0.1 (11) (2026-12-13)

- Archived from commit `4c869c8` (Release, `CURRENT_PROJECT_VERSION=11`) and uploaded; App Store Connect answered `Upload succeeded.` (`** EXPORT SUCCEEDED **`). The next build must be 12 or higher.
- Checked in the archive before upload: build `11` on `Colophon.app`, `ShareUpload.appex`, and `Widgets.appex`; 0 OpenDyslexic font files; privacy manifests present for all three bundles; 0 `FrameGapMonitor` strings.
- Tested before archiving: `make test` and `make test-optimized` (`-O`) both passed; `ColophonUITests` compiled (`build-for-testing`).
- New since `0.1 (10)`: inline-large titles on iPhone root tabs (`db62b5f`), sync status line moved out of Home/Library into Settings (`ca3a1e6`), no auto-keyboard on Search tab switch (`81dc729`), and single-line cover card titles with tight `2 pt` title/author spacing (`4c869c8`). None of these changes have been run on a physical device yet.

### Eager `LibraryViewModel` initialization on `CollectionScreen` (2026-12-14)

- Wrapped `CollectionContent` in a private `CollectionHost` inside `CollectionScreen` (`LibraryView.swift`) that initializes `@State private var model` eagerly in `init` instead of waiting for `.onAppear` after a `Color.clear` placeholder frame. Eliminates the first-load pop where `.searchable`, the `•••` toolbar button, and the initial content appeared one frame late on Search, Library, and pushed collections.
- **Verified** (iPhone 18 Pro simulator, iOS 27.2): visually checked Search and Library on fresh cold launch; `make test` passes.
- **Not verified**: physical device.

### Search browse sections & live auto-suggest (2026-12-14)

- Added local SQLite `SearchBrowseOverview` (popular tags, top series, top authors across non-archived books) and `SearchSuggestions` (prefix/word-boundary/substring matching for authors, series, and tags, diacritic- and case-insensitive) in `Packages/LibraryStore/Sources/LibraryStore/LibraryStore+Search.swift`, plus `recentSearches` in `BrowsingPreferences` (deduplicated, capped at 6, cleared on sign-out).
- Built `SearchBrowseView` (idle Search tab: Recent Searches, Tags pills, Series, Authors) and `SearchSuggestionsStrip` (live author/series/tag suggestion chips above matching books as you type, tapping opens the filtered collection) in `App/Features/Library/SearchDiscoveryView.swift`, wired into `CollectionContent` (`LibraryView.swift`). Also updated `TabBarTests.swift` to match the no-auto-keyboard Search tab.
- **Verified** (iPhone 18 Pro simulator, iOS 27.2): visually checked idle Search, live `"holmes"` suggestions, tapping a series suggestion into series-ordered results, and Recent Searches; `make test` (including new `SearchSuggestionsTests` at 5,000 books and `BrowsingTests` recent-search tests) passed; `ColophonUITests` compiled (`build-for-testing`).
- **Not verified**: live server-backed `TabBarTests` / `BrowsingTourTests` run or physical device.

### Scroll-hiding root tab headers & interactive tab-bar pill animation (2026-12-15)

- **Scroll-hiding tab headers** (`TabHeaderScrollPolicy`, `trackRootTabHeaderScroll`, `rootTabHeaderVisibility` in `App/Features/Navigation/TabStack.swift`; wired into `HomeView.swift`, `BookCollectionView.swift`, `LibraryView.swift`, `SearchDiscoveryView.swift`, and `SettingsView.swift`): hides the navigation header on the four iPhone root tabs (`Home`, `Library`, `Search`, `Settings`) once scrolled past the header using hysteresis wider than the bar height (`68 pt` standard / `118 pt` with search bar, reappear at `≤ 2 pt`) so collapsing/expanding never oscillates or clamps scroll offset. Stays pinned visible during active search or bulk selection; iPad sidebar (`usesTabs == false`) and pushed screens keep `.automatic`.
- **Interactive Liquid Glass pill animation** (`TabBarPillTracker` and `TabSwipePhysics` in `App/Features/Navigation/TabStack.swift`): discovers the floating tab bar's selection pill and tab slot frames using only public `UIView` geometry (no private class names or selectors), translates the pill 1:1 with horizontal tab drags (including subtle edge rubber-banding and live Liquid Glass icon/label tinting), springs it in lockstep on commit/cancel, and synchronizes `UITabBarController` selection idempotently alongside `onSwipe` inside `UIView.performWithoutAnimation` so there is zero frame snap.
- **Verified** (iPhone 18 Pro simulator, iOS 27.2): visually checked all four tabs scrolling down/up and mid-swipe pill frames; `make build` and `make test` (including new `NavigatorTests` for `TabHeaderScrollPolicy`, `TabBarPillTracker`, and pill math) pass; offline UI tests `TabBarTests.testInteractiveTabSwipe` and `SettingsNavigationTests.testSettingsSubScreensAndKoboSyncMode` pass.
- **Not verified**: physical device (120 Hz ProMotion feel) and live server-backed UI tests.

### TestFlight 0.1 (12) (2026-12-15)

- Archived from commit `5d3dd94` (Release, `CURRENT_PROJECT_VERSION=12`) and uploaded with `make testflight BUILD=12`; App Store Connect answered `Upload succeeded.` (`** EXPORT SUCCEEDED **`). The next build must be 13 or higher.
- Checked in the archive: build `12` (`0.1 (12)`) on `Colophon.app`, `ShareUpload.appex`, and `Widgets.appex`; 0 OpenDyslexic font files; privacy manifests present for all three bundles; 0 `FrameGapMonitor` strings.
- Tested before archiving: `make test` and `make test-optimized` (`-O`) both passed; offline UI tests `TabBarTests.testInteractiveTabSwipe` and `SettingsNavigationTests.testSettingsSubScreensAndKoboSyncMode` passed.
- New since `0.1 (11)`: eager `LibraryViewModel` initialization on `CollectionScreen` (`1501fda`), Search browse sections / recent searches / live auto-suggest (`168b3fd`), scroll-hiding root tab headers across Home/Library/Search/Settings, and 1:1 interactive Liquid Glass tab-bar pill animation during horizontal tab swipes (`5d3dd94`). None of these changes have been run on a physical device yet.

### Fix first-swipe title pop on unvisited tabs (2026-12-15)

- In `TabSwipeInstaller.Coordinator.ensureTarget` (`App/Features/Navigation/TabStack.swift`), call `targetVC.beginAppearanceTransition(true, animated: false)` when staging an adjacent tab view controller, balancing with `endAppearanceTransition()` on commit or `beginAppearanceTransition(false, animated: false)` + `endAppearanceTransition()` on cancel/teardown. Previously, an unvisited tab (`Library`, `Search`, or `Settings`) had not received `UITabBarController`'s safe-area propagation yet, causing its `NavigationStack` title to render behind the status bar (`y = 10`) during the first swipe and pop down once selected.
- **Verified** (iPhone 18 Pro simulator, iOS 27.2): frame-by-frame capture on fresh launch across `Home → Library → Search → Settings` confirms pixel-aligned titles from frame 1; `make test` (including updated `NavigatorTests.swiftUITabViewExposesAdjacentTabControllerForInteractiveStaging` asserting matching `safeAreaInsets` and `UINavigationBar.frame.minY`) and `ColophonUITests/TabBarTests/testInteractiveTabSwipe` pass.
- **Not verified**: physical device.

### TestFlight 0.1 (13) (2026-12-15)

- Archived from commit `67ee295` (Release, `CURRENT_PROJECT_VERSION=13`) and uploaded with `make testflight BUILD=13`; App Store Connect answered `Upload succeeded.` (`** EXPORT SUCCEEDED **`). The next build must be 14 or higher.
- Checked in the archive: build `13` (`0.1 (13)`) on `Colophon.app`, `ShareUpload.appex`, and `Widgets.appex`; 0 OpenDyslexic font files; privacy manifests present for all three bundles; 0 `FrameGapMonitor` strings.
- Tested before archiving: `make test`, `make test-optimized` (`-O`), and `ColophonUITests/TabBarTests/testInteractiveTabSwipe` passed.
- New since `0.1 (12)`: `beginAppearanceTransition(true, animated: false)` when staging an unvisited tab during interactive swipes (`67ee295`), fixing the first-load title pop behind the status bar on Library, Search, and Settings. Not yet run on a physical device.

### Keep navigation bar mounted during scroll-hiding to fix interactive swipe-back (2026-12-15)

- Replaced `.toolbar(.hidden, for: .navigationBar)` on scrolled root tabs (`rootTabHeaderStyle` in `App/Features/Navigation/TabStack.swift`, wired into `HomeView.swift`, `LibraryView.swift`, and `SettingsView.swift`) with hiding only the root tab's header chrome on scroll: clearing `.navigationTitle`, setting `.scrollEdgeEffectHidden(true, for: .top)`, hiding the trailing `•••` menu on `Library`/`Search` while scrolled, and using `.navigationBarDrawer(displayMode: .automatic)` on the `Search` root tab so its search bar collapses natively on scroll. Because `UINavigationController.isNavigationBarHidden` stays `false` and no other screen in `App/` hides the navigation bar, interactively swiping back from pushed screens across all four tabs no longer drops the pushed title or causes a bar-hiding jump.
- **Verified** (iPhone 18 Pro simulator, iOS 27.2): visually checked scrolled headers and mid-swipe-back frames across all four tabs (`Home → Series`, `Library → Book Detail`, `Search → Author`, `Settings → Kobo Sync`); `make test` passes (including updated `NavigatorTests`).
- **Not verified**: physical device.

### Push Search presets and Needs Attention dismissed through `NavigationPath` (2026-12-15)

- Removed `.navigationDestination(item: $selectedPreset)` from `CollectionContent` (`LibraryView.swift`) and `.navigationDestination(isPresented: $showsDismissed)` from `AttentionRuleScreen` (`NeedsAttentionView.swift`), which conflicted with `TabStack`'s `NavigationStack(path: $path)` and pushed a duplicate series/author/tag screen on top of `BookDetailScreen` when tapping a book inside a Search browse result.
- Added `EnvironmentValues.pushBrowseRoute` and `PathNavigationStack` (`AppNavigator.swift`, wired in `TabStack.swift` and `SidebarRootView.swift`); switched `SearchBrowseView` (`SearchDiscoveryView.swift`) tags/series/authors to `NavigationLink(value: BrowseRoute.collection(...))`, kept `SearchSuggestionsStrip` and `AttentionRuleScreen`'s Dismissed button as plain `Button`s calling `pushBrowseRoute(...)` (compatible with `List` rows), and gated Search's `.navigationBarDrawer` collapse on `headerHidden` so the search field stays visible after popping back to the top of Search.
- **Verified** (iPhone 18 Pro simulator, iOS 27.2): tested both `Search → Series → Book Detail → Back → Back` (confirming `BookDetailScreen` opens directly and Search's search field remains visible on return) and `Search → "meridian" → live Series suggestion → Book Detail`; `make test` passes.
- **Not verified**: physical device or iPad sidebar by eye.

### Full navigation stack audit: unify Settings, Wishlist, pendingBook, and AttentionFixView onto `NavigationPath` (2026-12-16)

- Audited every `NavigationStack`, `navigationDestination`, and `NavigationLink` across `App/` and fixed four remaining sites that mixed `.navigationDestination(item:)` or inline `NavigationLink { ... }` with `BrowseRoute` pushes:
  - Replaced `PlacePusher` (`.navigationDestination(item: $pushed)`) and `inNavigationStack` by wrapping `SettingsView` in `TabStack(tab: .settings)`, adding `.wishlist`, `.wishlistItem(Int64)`, `.uploads`, and `.admin` to `BrowseRoute` (`BookCollectionView.swift`), and routing Settings' Needs Attention / Wishlist / Uploads / Server Administration links and deep links through `TabStackRoutes` (`TabStack.swift`).
  - Replaced `PendingBookModifier`'s `.navigationDestination(item: $shown)` (`SidebarRootView.swift`) with `pushBrowseRoute(.book(id))`, preventing deep-linked / Spotlight / Widget books on iPad from re-presenting over author/series/tag/book links tapped inside `BookDetailScreen`.
  - Switched `WishlistList` → `WishlistItemDetail` (`WishlistView.swift`) from an inline `NavigationLink` to `NavigationLink(value: BrowseRoute.wishlistItem(item.id))` so `Wishlist → Item → Open in Library` stays on the same `NavigationPath`.
  - Switched `AttentionFixView` (`AttentionFixFlow.swift`) to `PathNavigationStack` + `.browseDestinations()` + `NavigationLink("Open Book", value: BrowseRoute.book(id))` (previously missing `.browseDestinations()`, so tapping author/series/tag/book inside Open Book did nothing), and switched `ISBNScanSheet` (`ISBNScanView.swift`) to `PathNavigationStack`.
  - Verified `MetadataFetchView.swift` (`.navigationDestination(isPresented: $editingProviders)` + `.navigationDestination(for: MetadataProposal.self)` inside a non-path `NavigationStack`) and `FilterSheet.swift` (value-only) are leaf/safe, and all remaining inline `NavigationLink`s lead only to leaf screens that never push `BrowseRoute` values.
- **Verified**: `make test` passes (including new `tabStackRoutesEveryDestinationThroughNavigationPath` in `AppTests/NavigationTests.swift`).
- **Not verified**: physical device or iPad sidebar by eye.

### TestFlight 0.1 (14) (2026-12-16)

- Archived from commit `750dc93` (Release, `CURRENT_PROJECT_VERSION=14`) and uploaded with `make testflight BUILD=14`; App Store Connect answered `Upload succeeded.` (`** EXPORT SUCCEEDED **`). The next build must be 15 or higher.
- Checked in the archive: build `14` (`0.1 (14)`) on `Colophon.app`, `ShareUpload.appex`, and `Widgets.appex`; 0 OpenDyslexic font files; privacy manifests present for all three bundles; 0 `FrameGapMonitor` strings.
- Tested before archiving: `make test` and `make test-optimized` (`-O`) both passed.
- New since `0.1 (13)`: fixed interactive swipe-back bar/title/chevron jump on scrolled tabs (`12acc61`, `7064f55`), fixed `Search → Series/Author/Tag → Book Detail` pushing a duplicate collection screen (`75da798`), and unified the remaining Settings (`PlacePusher`), iPad `pendingBook`, Wishlist, and `AttentionFixView` navigation stacks onto `BrowseRoute` and `NavigationPath` (`750dc93`). Not yet run on a physical device.

### Fix Settings freeze / 0x8BADF00D watchdog crash from `pushBrowseRoute` environment invalidation (2026-12-16)

- **Symptom** (device logs from TestFlight `0.1 (15)`, iPhone 18,1 / iOS 27.2.1): sliding through tabs to Settings froze the app at 100% CPU, grew memory from `51 MB → 2.76 GB`, and terminated with `0x8BADF00D` (`scene-update watchdog`) inside `CA::Transaction::flush → _UIHostingView.layoutSubviews → ViewGraphRootValueUpdater.render → UIView._wrappedProcessTraitChanges / _UICustomTraitStorage` with `key path setter for EnvironmentValues.pushBrowseRoute` in the hot stack.
- **Root cause & fixes**:
  - Replaced the raw closure `EnvironmentValues.pushBrowseRoute: (BrowseRoute) -> Void` with an identity-`Equatable` `BrowseRoutePusher` backed by a `@State` `BrowseRouteStack` (`AppNavigator.swift`, `TabStack.swift`) so re-evaluating `TabStack` or `PathNavigationStack` never rewrites `EnvironmentValues` or cascades UIKit `_UICustomTraitStorage` trait updates down the `NavigationStack`.
  - Isolated `SettingsScreen` as a child `View` struct inside `TabStack(tab: .settings)` (`SettingsView.swift`), converted all Settings root links to value-based `SettingsRoute` destinations (eliminating mixed closure/value links inside `Form` inside `NavigationStack(path:)`), and decoupled `RootTabHeaderScrollTracker` (`TabStack.swift`) from reading `isHidden` inside `onScrollGeometryChange`'s transform via `TabHeaderScrollPolicy.ScrollZone`.
  - Moved `OfflineCovers` disk-cache usage scanning (`OfflineCoverStore.usage` + Nuke `DataCache.totalSize`) off `@MainActor` (`refreshUsageInBackground()` in `OfflineCovers.swift`, triggered from `.task` in `SettingsScreen`) and guarded unchanged `@Observable` assignments in `OfflineCovers` and `DiagnosticReports` so appearing on Settings never triggers redundant `libswiftObservation` updates synchronously during layout.
- **Verified**: `make test` and `make test-optimized` (`-O`) both pass, including new `browseRoutePusherPreservesIdentityEqualityAcrossPushes` and `swipingThroughAllTabsToSettingsStaysResponsiveOnline` in `AppTests/NavigationTests.swift`.
- **Full-codebase audit follow-up**: audited all remaining custom `EnvironmentValues` entries, `TabStack`/`PathNavigationStack` wrappers, `onScrollGeometryChange`, and `.onAppear` hooks across `App/`:
  - Replaced the two remaining raw-closure `EnvironmentValues` keys — `startSelection` (`BookRowActions.swift`, wired on `BookCollectionView`'s `List`/`ScrollView` and `RecentlyAddedView`'s `List`) and `scrollEditorTo` (`MetadataEditorView.swift`, wired on the Metadata Editor `Form`) — with identity-`Equatable` handles (`SelectionStarter`, `EditorScroller`), and added `Equatable` conformance to `CoverLoader` (`Covers.swift`), so all five custom `EnvironmentValues` keys in `App/` are now `Equatable`.
  - Removed the unused `@Environment(AppModel.self)` from `LibraryView` outside `TabStack(tab: .library)` (`LibraryView.swift`) and guarded unchanged writes in `HomeView`, `LibraryView`, and `UploadCenter.reload()` (`UploadCenter.swift`).
  - Re-verified with `make test` and `make test-optimized` (`-O`).
- **Not verified**: physical device (needs a new TestFlight build; next build number is `16` since App Store Connect numbered the `0.1 (14)` upload as `15`).

### TestFlight 0.1 (16) (2026-12-16)

- Archived from commit `7721bbb` (Release, `CURRENT_PROJECT_VERSION=16`) and uploaded with `make testflight BUILD=16`; App Store Connect answered `Upload succeeded.` (`** EXPORT SUCCEEDED **`). The next build must be 17 or higher (or higher if App Store Connect auto-increments).
- Checked in the archive: build `16` (`0.1 (16)`) on `Colophon.app`, `ShareUpload.appex`, and `Widgets.appex`; 0 OpenDyslexic font files; privacy manifests present for all three bundles; 0 `FrameGapMonitor` strings.
- Tested before archiving: `make test` and `make test-optimized` (`-O`) both passed.
- New since `0.1 (14)` / `0.1 (15)`: fixed the Settings freeze / `0x8BADF00D` watchdog crash by replacing raw closure `EnvironmentValues` (`pushBrowseRoute`, `startSelection`, `scrollEditorTo`) with identity-`Equatable` handles and making `CoverLoader` `Equatable`, isolating `SettingsScreen` inside `TabStack(tab: .settings)` with value-based `SettingsRoute`s, decoupling `RootTabHeaderScrollTracker` from `isHidden`, moving `OfflineCovers` disk-cache scanning off `@MainActor`, and guarding unchanged `.onAppear` writes (`c7fb5f8`, `7721bbb`). Not yet run on a physical device.

### TestFlight 0.1 (17) (2026-12-18)

- Archived from commit `bd3d4fd` (Release, `CURRENT_PROJECT_VERSION=17`) and uploaded with `make testflight BUILD=17`; App Store Connect answered `Upload succeeded.` (`** EXPORT SUCCEEDED **`, `uploadedBuildNumber = 17`). The next build must be 18 or higher (or higher if App Store Connect auto-increments).
- Checked in the archive: build `17` (`0.1 (17)`) on `Colophon.app`, `ShareUpload.appex`, and `Widgets.appex`; 0 OpenDyslexic font files; privacy manifests present for all three bundles; 0 `FrameGapMonitor` strings.
- Tested before archiving: `make test` and `make test-optimized` (`-O`) both passed.
- New since `0.1 (16)`: no code changes (same app code as `7721bbb`, which includes the Settings freeze / `0x8BADF00D` fix from `c7fb5f8` and `7721bbb`). Not yet run on a physical device.

### Fix Settings and Library List 100% CPU / `0x8BADF00D` bar-visibility loop (2026-12-18)

- **Symptom** (reported on TestFlight `0.1 (17)`, reproduced live in Release simulator on iPhone 18 Pro / iOS 27.2 and sampled with `/usr/bin/sample`): scrolling Settings (`Form`) or Library in List mode (`List`) past the 24 pt header hide threshold (or crossing it during/after sliding to Settings online) pegged CPU at 100%, grew physical footprint to ~2.9 GB, and hung `CA::Transaction::flush` inside `BarAppearanceBridge.updateNavigationVisibilities → -[UINavigationController setNavigationBarHidden:animated:]` (`_unhideNavigationBarForEdge:` + `_setNavigationBarHidden:edge:duration:`), `RootTabHeaderScrollTracker`, and `UpdateCoalescingCollectionView.layoutSubviews() → -[UIScrollView _updatePockets] → animateWithSpringDuration`.
- **Root cause**: `rootTabHeaderStyle` (`App/Features/Navigation/TabStack.swift`) cleared `.navigationTitle("")` without pinning `.toolbar(.visible, for: .navigationBar)`. Under default `.automatic` bar visibility, when a root tab had an empty title and zero toolbar items (Settings, Home, and scrolled Library), SwiftUI's `BarAppearanceBridge` automatically called `UINavigationController.setNavigationBarHidden(true)`. On `UICollectionView`-backed containers (`Form` and `List`), hiding the navigation bar shrank `adjustedContentInset.top` by more than `TabHeaderScrollPolicy.standard`'s 22 pt hysteresis (`24` vs `2`), immediately dropping `scrolledFromTop` back `<= 2`, flipping `headerHidden` back to `false`, unhiding the bar, restoring `adjustedContentInset.top`, and looping infinitely inside `CA::Transaction::flush`. The earlier `NavigationTests.swipingThroughAllTabsToSettingsStaysResponsiveOnline` missed it because it used a detached `UIWindow(frame:)` instead of the app's connected `UIWindowScene`.
- **Fix**:
  - Pinned `.toolbar(enabled ? .visible : .automatic, for: .navigationBar)` in `rootTabHeaderStyle` (`App/Features/Navigation/TabStack.swift`), so `UINavigationController.isNavigationBarHidden` stays `false` and `adjustedContentInset.top` never collapses when root tab header chrome hides on scroll.
  - Updated `NavigationTests.swipingThroughAllTabsToSettingsStaysResponsiveOnline` to host `MainTabView` in the connected `UIWindowScene` and assert `isNavigationBarHidden == false` and stable `adjustedContentInset.top` across `[28, 60, 120, 0]`, and added `scrolledFormAndListKeepNavigationBarMountedWithoutOscillating` covering both `Form` and `List` (`AppTests/NavigationTests.swift`).
- **Verified**: live Release simulator reproducer (online against local `colophon-cwa-test`: sliding to Settings, scrolling Settings `-60` / `-300`, sliding Settings ↔ Search while scrolled, Settings → About → interactive swipe-back, and scrolling Library in List mode `-60` stayed at idle CPU with `navigation-bar` mounted), `make test`, `make test-optimized` (`-O`), and `ColophonUITests/TabBarTests/testInteractiveTabSwipe` all pass.
- **Not verified**: physical device (needs TestFlight `0.1 (18)`).

### TestFlight 0.1 (18) (2026-12-18)

- Archived from commit `347764d` (Release, `CURRENT_PROJECT_VERSION=18`) and uploaded with `make testflight BUILD=18`; App Store Connect answered `Upload succeeded.` (`** EXPORT SUCCEEDED **`, `uploadedBuildNumber = 18`). The next build must be 19 or higher (or higher if App Store Connect auto-increments).
- Checked in the archive: build `18` (`0.1 (18)`) on `Colophon.app`, `ShareUpload.appex`, and `Widgets.appex`; 0 OpenDyslexic font files; privacy manifests present for all three bundles; 0 `FrameGapMonitor` strings.
- Tested before archiving: `make test`, `make test-optimized` (`-O`), `ColophonUITests/TabBarTests/testInteractiveTabSwipe`, and live Release simulator reproducer (online against local `colophon-cwa-test`) all passed.
- New since `0.1 (17)`: pinned `.toolbar(enabled ? .visible : .automatic, for: .navigationBar)` in `rootTabHeaderStyle` (`347764d`), fixing the 100% CPU / ~2.9 GB / `0x8BADF00D` bar-visibility oscillation loop on Settings (`Form`) and Library (`List`) when scrolling past the header hide threshold or sliding to Settings. Not yet run on a physical device.

### CBZ and CBR comic/manga reader (2026-12-18)

- Plan documented in `docs/COMIC_READER_PLAN.md`.
- **Archive & storage (`App/Features/Reader/ComicArchive.swift`, `BookFileStore.swift`, `ReadingCenter.swift`)**:
  - Added `abbeycode/UnrarKit` (`2.11.0-beta2`) to `project.yml` (app target only; ships `UnrarKit_UnrarKit.bundle/PrivacyInfo.xcprivacy`), updated `scripts/update-acknowledgements.py` and `App/Support/Acknowledgements.json` with both `UnrarKit` (BSD 2-Clause) and `UnRAR` (RARLAB license), and documented the manifest in `docs/DISTRIBUTION.md` and `CLAUDE.md`.
  - Added magic-byte sniffing and single-pass RAR3/RAR4/RAR5 extraction (`ComicArchive` + `StoredZipWriter`) that stores `.cbz` (and misnamed ZIP-in-`.cbr`) directly as `book.cbz` and repacks true RAR `.cbr` files once off `@MainActor` into stored `book.cbz` with path-traversal, hidden-file, password-protection, and size-limit guards.
  - Updated `ReadingCenter.formatsToTry` (`KEPUB`/`EPUB` → `CBZ` → `CBR` → `PDF`), added `DownloadActivity.preparing(format:)`, and updated `BookDetailScreen` and `HomeView` download indicators.
- **Reader model, preferences & UI (`ReaderModel.swift`, `ReaderPreferences.swift`, `KoboPosition.swift`, `ReaderScreen.swift`)**:
  - Reuses Readium 3.11.1's `ComicFormatSniffer`, `ImageParser`, `ComicInfoParser`, and `EPUBNavigatorViewController` over `WKURLSchemeHandler` (no `GCDWebServer`).
  - Added `isComic`, `"Page X of Y · Z%"` footer with live scrub preview, `"Pages"` sheet with `ComicInfo.xml` Cover/Story labels, last-page `.finished` detection (`isFixedPage: true` in `KoboPosition.status`), backwards-compatible comic preferences (`ComicFit`, `ComicSpread`, `comicOffsetFirstPage`, `ComicBackground`, `comicScroll`, `imageFilter: nil`), per-book `ComicDirection` (Auto from `ComicInfo.xml` / LTR / Manga RTL), and `ComicAppearanceSheet`.
- **Verified**: `make test` (including new `AppTests/ComicReaderTests.swift` covering `StoredZipWriter`, real RAR4 `UnrarKit` extraction, misnamed ZIP `.cbr`, sanitization, `ComicInfo.xml` RTL, `ReaderModel`, `ReadingCenter`, and updated `AcknowledgementsTests`), `make test-optimized` (`-O`), and `ColophonUITests/ComicReaderUITests` (both CBZ and RAR4 CBR on iPhone 18 Pro simulator, iOS 27.2) all pass.
- **Not verified**: physical device or large real-world RAR5 solid `.cbr` files from a live CWA server.

### TestFlight 0.1 (19) (2026-12-18)

- Archived from commit `879047a` (Release, `CURRENT_PROJECT_VERSION=19`) and uploaded with `make testflight BUILD=19`; App Store Connect answered `Upload succeeded.` (`** EXPORT SUCCEEDED **`, `uploadedBuildNumber = 19`). The next build must be 20 or higher (or higher if App Store Connect auto-increments).
- Checked in the archive: build `19` (`0.1 (19)`) on `Colophon.app`, `ShareUpload.appex`, and `Widgets.appex`; 0 OpenDyslexic font files; privacy manifests present for all three app/extension bundles plus `UnrarKit_UnrarKit.bundle`; 0 `FrameGapMonitor` strings.
- Tested before archiving: `make test`, `make test-optimized` (`-O`), and `ColophonUITests/ComicReaderUITests` (both CBZ and RAR4 CBR) all passed.
- New since `0.1 (18)`: offline CBZ and CBR comic/manga reading (`879047a`), using Readium 3.11.1's `ImageParser`/`ComicInfoParser`/`EPUBNavigatorViewController` plus `UnrarKit` (`2.11.0-beta2`) single-pass RAR-to-stored-CBZ repacking on download, `"Page X of Y"` progress + last-page completion, per-book LTR/Manga RTL reading direction, and Comic Settings sheet. Not yet run on a physical device.

### Guided View: panel-by-panel comics (2026-12-22)

Built overnight at the owner's request, with judgement calls left to the agent. Design and measurements: `docs/GUIDED_VIEW_PLAN.md`; code map: ARCHITECTURE.md "Reader".

- **Use**: in a CBZ or CBR, the round button at the bottom left turns Guided View on and off. Tap the right side (or swipe) for the next panel, the left side to go back, the middle for the controls. Pinch to look around, tap to return. A short hint explains this the first time. The rest of the page is dimmed. Pages whose panels are not found safely are shown whole.
- **Menu and settings**: "Show This Page Whole" / "Show This Page’s Panels" in the "…" menu, remembered per page. Comic Settings has the Guided View switch and Show Full Page (Never, Before or After Its Panels), and now a Done button and a tall size.
- **Choices made**: off until first used, then new comics open as the last one was read and each comic remembers its own; right-to-left comics mirror the taps and the panel order; at the end another tap brings the controls back; small scans are enlarged to 4 screen pixels per image pixel at most, so they may not fill the screen; also arrow keys and space, VoiceOver (adjustable) and Reduce Motion (fades).
- **Detection** (`PanelKit`): on 100 labelled American pages, 45 of 81 multi-panel pages are split and 5 pages are wrong; the rest are shown whole. The plan's proposed gate (80% split, 2% wrong) is **not** met. Even grids like Watchmen's do much better: 53 of 54 fresh drawn grid pages, none wrong. No page of Watchmen itself was tested.
- **Tests**: PanelKit 15; app `GuidedViewTests` 18 (steps, camera, model, cache, reader position, Kobo, finished state); `ComicReaderUITests.testGuidedViewPanelByPanel`. All unit tests pass on the iPhone 18 Pro simulator, unoptimised and with `-O` (app 378, CWAClient 277, LibraryStore 97, LibrarySync 134, UploadKit 5, PanelKit 15). The three `ComicReaderUITests` pass (Guided View on iPhone and iPad). The UI tests that need the test server, and `make test-contract`, were not run.
- UI tests on this Mac now wait about 300 s in teardown after every test, unrelated ones (`AboutTests`) too; cause not found. `-collect-test-diagnostics never` avoids a further wait after failures.
- **Not verified**: a real iPhone or iPad (speed, memory, smoothness: about 0.3 s of processor time per page on the Mac); a current superhero comic or any page of Watchmen; VoiceOver, Reduce Motion and the hardware keyboard by hand; a real Kobo.

### TestFlight 0.1 (20) (2026-12-23)

- Archived from commit `805fe7d` (Release, `CURRENT_PROJECT_VERSION=20`) and uploaded with the same steps as `make testflight BUILD=20`; App Store Connect answered `Upload succeeded.` (`** EXPORT SUCCEEDED **`). The next build must be 21 or higher.
- Checked in the archive before uploading: build `20` (`0.1 (20)`) on `Colophon.app`, `ShareUpload.appex`, and `Widgets.appex`; valid signature; 0 OpenDyslexic font files; privacy manifests present for all three app/extension bundles plus `UnrarKit_UnrarKit.bundle`; 0 `FrameGapMonitor` strings; no `panelbench` tool.
- Tested on this code: the full unit suite, normal and `-O`, and all three `ColophonUITests/ComicReaderUITests` (CBZ, Guided View, RAR4 CBR) on the iPhone 18 Pro simulator.
- New since `0.1 (19)`: Guided View, panel-by-panel comic reading. Not yet run on a physical device or on a real Watchmen page.

### TestFlight 0.1 (21) (2026-12-30)

- Archived from commit `3e559d4` (Release, `CURRENT_PROJECT_VERSION=21`) and uploaded with the same steps as `make testflight BUILD=21`; App Store Connect answered `Upload succeeded.` (`** EXPORT SUCCEEDED **`). The next build must be 22 or higher. Build 20's archive is kept as `.build/Colophon-20.xcarchive`.
- Checked in the archive before uploading: build `0.1 (21)` on the app and both extensions; valid signature; 0 OpenDyslexic font files; the four privacy manifests present; 0 `FrameGapMonitor` strings; no `panelbench` tool.
- New since `0.1 (20)`: Calibre-Web-NextGen 4.x, Calibre-Web 0.6.28+ and CWA 5.0.0. Tests: see [CWA 5](#cwa-5-2026-12-30). Not yet run on a physical device.

## Unverified (all phases)

Nothing has touched the owner's servers. Against the local test server everything is verified except:

- Earlier phases: the camera scanner on a device; App Intents from Siri/Shortcuts; Spotlight results in the system UI; the widget on a device; drag and drop with a real pointer; CWA's admin pages signed in inside Safari; duplicate resolution (never executed, by design); CSRF expiry, the daily login limit, real e-mail delivery and conversion (CWA).
- Home, Library, Search and Settings tabs and the reader's new controls (2026-12-11): nothing on a device; see that section's "Not verified".
- Phase 7:
  - A real Kobo device (the sync endpoint was called with the editor's token instead). Also for reading-position sync (R2).
  - Address failover on real networks (Wi-Fi ↔ cellular, Tailscale on/off): simulated with a port nothing listens on and two loopback names.
  - Web-page sign-in through real identity providers (GitHub, a generic OIDC server) and real gateways (Authelia, Authentik, oauth2-proxy, Cloudflare Access): only the loopback stand-in. Google refuses embedded web views by policy.
  - Header-only sign-in behind a real gateway: verified against CWA's header login directly, with the header set by the app.
  - A self-signed server on a device, and plain HTTP to a `*.ts.net` name on a device (the ATS exception): the simulator runs loopback only; the TLS checks ran in the package against the TLS stand-in.
  - mTLS: not built.

## First run against your real server

Do these yourself; no agent has contacted your server. Nothing below changes a server setting.

1. **Connect**: Settings shows nothing until you sign in. Enter your CWA `https://…ts.net` address (Password method: your server uses the standard form), tap **Test Address** first: it should read Reachable, Secure connection (HTTPS), CWA 4.0.8 and Signed in as you. Then Connect → Continue. A newer CWA version gets a warning.
2. Let the first sync finish; compare the book count (33) with the web UI. Check the two books whose author names contain a comma read correctly (no `|`).
3. **Session protection (strong)**: switch between Wi-Fi and cellular once with the app open, then edit something small. Settings → Sign-In should show no or few automatic renewals (A6: the remembered session survives).
4. **Second address (optional)**: Settings → Account → Server → Add, e.g. your server's home-network address. Test it there; plain HTTP needs "Use Plain HTTP". Turn Wi-Fi off and on and check "In use" follows.
5. Make one reversible edit (a tag on a test book), check it in the web UI, undo it.
6. **Kobo**: on a book, Send To → Kobo adds it to your Kobo shelf (selected-shelves mode). Check on the device after its next sync, then remove it again.
7. **Send to e-reader** should say that both mail settings and an e-reader address are missing; nothing to do unless you want the feature.

## Run on your iPhone

1. `make generate`, open `Colophon.xcodeproj`, scheme **Colophon**.
2. Signing & Capabilities, for **all three targets** (Colophon, ShareUpload, Widgets): team **6EFWX7FRKP**, automatic signing. Bundle ids: `com.jackabee.colophon`, `com.jackabee.colophon.ShareUpload`, `com.jackabee.colophon.Widgets`.
3. **App Group** `group.com.jackabee.colophon` on all three (the database, upload inbox and widget snapshot live there). Xcode registers it on first automatic signing; if not, add it in the developer portal.
4. **Keychain sharing** group `$(AppIdentifierPrefix)com.jackabee.colophon.shared` on the app and the share extension (the CWA account; the widget needs no Keychain).
5. The camera string (`NSCameraUsageDescription`, ISBN scan and cover photos) is in `project.yml`; iOS asks on first scan.
6. Run the Release configuration for day-to-day use (Product → Scheme → Edit Scheme → Run → Release) or Archive.
7. The phone must reach the server (Tailscale or LAN). Plain `http://` to a LAN or Tailscale address works (see `docs/DISTRIBUTION.md`).
8. Add the widget and try the share sheet ("Add to Colophon") once; they use the App Group, so a signing mistake shows up there first.

## Other servers: Calibre-Web-NextGen and Calibre-Web (2026-12-30)

Asked for by the owner: NextGen first, then stock Calibre-Web. Plan and order: `docs/PLAN.md` §8. Merged to `main` 2026-12-30, in TestFlight 0.1 (21).

- **How it is built.** `ServerProduct` (`cwa`, `nextGen`, `calibreWeb`) is part of `ServerVersion`; the routes stay in `CWAClient`, which differs by product only where the servers do. Tested versions, read-only policy and the editing check work as for CWA, per product.
- **NextGen 4.1.121** behaves as CWA 4 apart from the date added (read from `/api/v1/books`) and header sign-in (pages only). `docs/API_NOTES.md` §16.
- **Calibre-Web 0.6.28** is recognised by its pages. JSON edits, dates, shelf names, details, uploads and send answers have their own handling. §17.
- **What a Calibre-Web user notices.** Only an administrator's account sees the server's version, so other accounts start read-only until Settings → Server & Editing → Turn On Editing. No magic shelves, no admin screens. The Kobo token has to be pasted.
- **Upkeep.** The log-privacy allowlist named an expression the NextGen commit had renamed, so `make test` failed at its first step on 77c993d; fixed with the Calibre-Web commit.
- **Other book servers** (BookOrbit, Grimmory, calibre Content Server, Komga, Kavita, Audiobookshelf, OPDS) were evaluated from documentation and source: `docs/BACKEND_EVALUATION.md`.
- **Results.** The whole contract suite passed on Calibre-Web 0.6.28 (standard theme, and again in caliBlur), NextGen 4.1.121 and CWA 4.0.8. The first 4.0.8 run failed three write tests in its German step (title sort recomputed, identifiers kept: the known "prepared" state, without its log line); after `devctl restart colophon-cwa-test` the whole suite passed. Unit tests pass on the simulator, unoptimised and with `-O` (app 378, CWAClient 303, LibraryStore 97, LibrarySync 134, UploadKit 5, PanelKit 15; one CWAClient test was added afterwards, 304 pass on the Mac). UI tests (CWA 4.0.8 only, never on the other two servers): of 50, 33 passed, 10 failed and 7 were skipped (iPad, gateways). The ten were compared with the code before this work (`3a59097`) on freshly seeded servers:
  - Fixed tests, now passing: the introduction (new wording), header-only sign-in (the longer support text moved the form under the test's tap), Needs Attention and Wishlist (failed before too: they did not scroll Settings to the row; `scrollToSettingsRow`).
  - Pass on a fresh server and a clean simulator: bulk tags, editing access, the editing tour (once timed out on the old code) and Fetch Metadata. Books 15, 18, 31 and 32 on `colophon-cwa-test` have had different titles from the seed since after 2026-12-11, and tests look for "The war of the worlds": **reset or re-title the everyday server before relying on the full UI run there.**
  - Still failing, on the old code as well: `SendToTests` (closing the share sheet, not every time) and `LargeLibraryScrollTests.testFrameGapsWhileFlinging` (does not find the "…" menu). Not investigated further.

## CWA 5 (2026-12-30)

Asked for by the owner. Merged to `main` 2026-12-30, in TestFlight 0.1 (21). `docs/API_NOTES.md` §18, `docs/COMPATIBILITY.md`.

- **How it is built.** CWA 5 replaced the pages and `/ajax` routes with `/api/v1`. Every public `CWAClient` method picks by `usesJSONAPI` (CWA, major 5 or later); the new half is `CWAClient/API/`. `v5.0.0` is in `testedVersions`; later 5.x versions start read-only like any untested version.
- **An updated server is noticed by itself.** The old book list answers 404, and the client then reads the version again. Books keep their identity: ids are the same, and the stand-in uuid never replaces a real one in the store.
- **Known limits.** No Add Format (the server has no route for it). No switch between a server's libraries: the app shows the account's own. An account without the edit role reads every book singly on the first sync after each start of the app. No feeds with header-only sign-in.
- **Found on the way.** Two edits at once that create the same tag fail on the server; metadata changes are now sent one at a time.
- **Results.** The whole contract suite passes on CWA 5.0.0 (a fresh server, and one upgraded from 4.0.8 with its data) and on a fresh 4.0.8 with the final code; NextGen 4.1.121 and Calibre-Web 0.6.28 passed before the last change, which touches only the CWA 5 half. Unit tests pass on the simulator, unoptimised and with `-O` (app 378, CWAClient 323, LibraryStore 97, LibrarySync 137, UploadKit 5, PanelKit 15). UI tests on 5.0.0: 26 pass, two of them after a fix (bulk tags: the point above; offline launch: the test expected the everyday server's count of books without a cover). Not run on 5.0.0: comics, remote content in the reader, gateways, iPad, large-library scrolling, provider cover previews, wishlist, tab swiping, About and the Settings sub-screens. On 4.0.8 only sign-in, upload and editing access were rerun (5 tests, pass).
- **Test state.** `SignInMethodTests` leaves the simulator's app connected to the gateway stand-in, whose sign-in sheet then covers the tab bar in the next run ("Settings root" fails). Delete the app from the simulator before the next run
- **Not checked.** Several libraries, LDAP and OAuth sign-in, gateways, a real library's size.

## Open questions for the owner

1. **Session protection (answered: strong).** Colophon's remembered session survives a change of network even in strong mode (Phase 7, A6). If Settings → Sign-In nevertheless shows frequent automatic renewals, consider "basic".
2. Answered: no reverse proxy, SSO or header gateway in front of CWA. Colophon now supports them (web-page and header-only sign-in, Phase 7 B3) should that change.
3. Answered: no custom columns; no tags with commas; two authors with commas (handled, A2).
4. Answered: no SMTP and no e-reader address; the app says both are missing (A4).
5. Answered: Kobo sync with selected shelves (A3).
6. May a later phase run the read-only contract checks (`/health`, one listbooks page, OPDS shelf index) against your real server with a dedicated account, to confirm your configuration? Nothing has touched it so far.
7. to 9. were about Shelfmark (sign-in, metadata source, import time): moot since it was removed on 2026-12-10.
10. New: do you want a second address for CWA (for example the home-network one next to Tailscale), and do you need several profiles (B5 is not built)? Do you want client-certificate (mTLS) support (not built)?
11. New (2026-12-09): Fetch Metadata depends on the server's providers, and on the test server only IBDb and Kobo answer (Google is rate-limited, Amazon blocks, Hardcover needs a token; see [Fetch Metadata results and logging](#fetch-metadata-few-or-no-results-and-how-to-trace-a-search-2026-12-09)). What does Search Details show on your server? Options: add a Hardcover token in CWA (free, from hardcover.app; user profile or admin settings); or let the app ask Open Library and Google Books itself, from the phone (new code, no new dependency, but the phone then contacts those services directly). Not built; say if you want it.
12. New (2026-12-22): Guided View for comics: American comics first and whole pages as the fallback are answered. Still open: can you supply a few comics you read (Watchmen, a current superhero comic) as local files to test and tune on? They would stay untracked.
13. New (2026-12-30): should the App Store text name NextGen and Calibre-Web? `docs/store/` still names CWA only. Is the calibre Content Server worth its medium effort? Keep your own server on 4.0.8 until 0.1 (21) is on your phone: 0.1 (20) and earlier refuse 5.x.

## Known issues

CWA v4.0.8 bugs found (workarounds in `docs/API_NOTES.md`):

- `/ajax/editbooks/is_archived` and `read_status`, and the bulk read/archive routes, toggle on "false"; a never-read book becomes read whatever is sent.
- `/ajax/editbooks/comments` returns 500 for a book without a description and leaves the change uncommitted; a retry can make the server fail every request until it restarts. The app no longer uses the route for a first description.
- `/ajax/editbooks/series_index` reports success for invalid values and leaves the index unchanged.
- `/ajax/editbooks/custom_column_N` reports success for invalid enum values, non-numbers and nonexistent columns.
- `/ajax/listbooks` with `sort=title`/`sort`/`authors_sort`/`series_index` returns no rows; `limit=0` returns 500; a non-ASCII search returns everything.
- Full-form round trip splits comma tags, recomputes author sort, truncates half stars; omitted `comments` becomes "None", omitted `pubdate` resets.
- `/ajax/delete/<id>` reports success for nonexistent ids, and reports a missing role with HTTP 200.
- After an error in a server worker (`This session is in 'prepared' state`), single-field and full-form edits were partly ignored until the server restarted (seen twice after the UI suite; see Phase 4 risks).
- `/cwa-library-refresh` is callable by non-admins and is CSRF-exempt.
- `/cwa-convert-library-start` and `/cwa-epub-fixer-start` start library-wide jobs on GET.
- OPDS shelf feeds page with `offset`, but the server computes the page as `offset / per_page + 1` in floating point, so some offsets return the previous page again (duplicates). The client follows `rel="next"` links and de-duplicates by uuid.
- Author, series, tag and publisher names are matched case-insensitively (`LIKE`): saving "jazz age" renames "Jazz Age" on every book. The editor refuses such names.
- A full-form save rewrites the stored publication date without its time-zone suffix.

Not verified (see `docs/API_NOTES.md` §13): CSRF expiry, the daily login limit, Kobo shelf sync, real e-mail delivery, reverse proxy/SSO, conversion and duplicate resolution.
