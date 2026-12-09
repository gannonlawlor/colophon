# Status

| Phase | State | Notes |
|---|---|---|
| 0 API spike and fixtures | done 2026-12-09 | Against a local CWA v4.0.8 test server, not the owner's server. Reference: `docs/API_NOTES.md`. Fixtures: `Fixtures/cwa-4.0.8/`. Server: `docs/TEST_SERVER.md`. |
| 1 Foundation | done 2026-12-08 | Packages `CWAClient`, `LibraryStore`/`LibrarySync`; app shell with connection, initial sync, placeholder library, settings. Map: `docs/ARCHITECTURE.md`. Details below. |
| 2 Browsing | done 2026-12-08 | Library grid/list, covers, search and filters, book detail with download, Recently Added, Shelves (read-only), offline and accessibility. Details below. |
| 3 Editing and organising | not started | |
| 4 Differentiators | not started | |
| 5 Later | not started | |
| 6 Shelfmark | not started | |

**Scraping approach: go.** The JSON routes cover reading the library and all writes. HTML is needed only for the CSRF token, the edit form (identifiers, custom column definitions), the account's roles and the sidebar shelf counts, and each of those has a stable `id`/`name` to anchor on. OPDS and `/ajax/book/<uuid>` (HTTP Basic) fill the fields listbooks lacks.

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
| Phase 6: Shelfmark session login route | Not in Phase 0 scope (no Shelfmark server yet). Still open. |

Other confirmed assumptions: login rate limit (3/minute per username, observed; 40/day from source), 302 to `/login` on every route when logged out, no server-side filters, default order newest-added first, `/ajax/editbooks/<field>` changes one field, OPDS shelf routes with Basic auth, metadata search shape, send routes, role-gated routes.

Changed assumptions (the plan has been edited for each):

1. **listbooks lacks publication date, rating, identifiers, formats, sizes and last-modified.** The index needs an enrichment pass: OPDS feed (formats, sizes, pubdate), `/ajax/book/<uuid>` with Basic auth (rating, about 50 ms per book), edit form (identifiers, on demand). There is no way to sync incrementally by modification time.
2. **"Strong" session protection by default.** A changed User-Agent or client IP logs the session out and deletes the remember-me cookie. The app must use one fixed User-Agent everywhere and expect re-logins when the phone's IP changes (question 1).
3. **Read/archive cannot be set explicitly.** "False" toggles, and a never-read book becomes read whatever is sent, on the single-field and bulk routes alike. The plan's "use an explicit value instead of the toggle" does not work; the app compares against fresh server state and toggles only when needed.
4. **The full-form round trip is not lossless** even when nothing changed: it splits comma tags, recomputes author sort and truncates half-star ratings. Omitted fields reset `pubdate` and set the description to the text "None".
5. **Autocomplete routes are not limited to 5** (only languages is).
6. **Adding a description to a book that has none via `/ajax/editbooks/comments` returns 500**, although it saves. Use the full form or re-read on 500.
7. **Upload may change the format** (auto-convert: a PDF became EPUB-only).
8. **File sizes are stale**: CWA's metadata enforcer rewrites the EPUB after every edit without updating calibre's recorded size.
9. **listbooks `sort` is buggy** (title sort returns no rows); the app sorts locally anyway.
10. `languages` are display names in listbooks and in writes (codes are rejected); `/ajax/book` uses ISO 639-2 codes.
11. `/health` (no auth) reports the server version, so the connection screen can check it before logging in.

## Deviations from the plan

- Phase 0 ran against a disposable local server (`colophon-cwa-test`, devctl-managed, `127.0.0.1:18083`) with a seeded public-domain library, not against the owner's server with one sacrificial book. Item 7 of Phase 0 (which features the owner's server has enabled) therefore describes defaults, not the owner's configuration: SMTP unconfigured, Kobo sync off, uploads on, magic shelves on (five system shelves per user), custom columns none until added. kepubify was not checked.
- Shelfmark was not touched (Phase 6).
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

## Open questions for the owner

1. **Session protection and network path.** Your server's "Session protection" setting (Admin → Edit basic configuration → Security) is probably "strong", the default. With it, the app is logged out whenever the phone's public IP changes, and each re-login spends one of 40 daily attempts. Do you reach the server only over Tailscale (stable IP: fine), or also through a public reverse proxy? Would you set session protection to "basic"?
2. Is there a reverse proxy, SSO or header-auth gateway in front of CWA? (Behaviour behind one is untested.)
3. Does your library use custom columns, and does it have tags containing commas?
4. Is SMTP configured on your server, and do you use the Kindle/e-reader send feature?
5. Do you use Kobo sync, and if so for the whole library or only selected shelves?
6. May a later phase run the read-only contract checks (`/health`, one listbooks page, OPDS shelf index) against your real server with a dedicated account, to confirm your configuration? Nothing has touched it so far.

## Known issues

CWA v4.0.8 bugs found (workarounds in `docs/API_NOTES.md`):

- `/ajax/editbooks/is_archived` and `read_status`, and the bulk read/archive routes, toggle on "false"; a never-read book becomes read whatever is sent.
- `/ajax/editbooks/comments` returns 500 for a book without a description (the change is saved).
- `/ajax/editbooks/series_index` reports success for invalid values and leaves the index unchanged.
- `/ajax/editbooks/custom_column_N` reports success for invalid enum values, non-numbers and nonexistent columns.
- `/ajax/listbooks` with `sort=title`/`sort`/`authors_sort`/`series_index` returns no rows; `limit=0` returns 500; a non-ASCII search returns everything.
- Full-form round trip splits comma tags, recomputes author sort, truncates half stars; omitted `comments` becomes "None", omitted `pubdate` resets.
- `/ajax/delete/<id>` reports success for nonexistent ids, and reports a missing role with HTTP 200.
- `/cwa-library-refresh` is callable by non-admins and is CSRF-exempt.
- `/cwa-convert-library-start` and `/cwa-epub-fixer-start` start library-wide jobs on GET.

Not verified (see `docs/API_NOTES.md` §13): CSRF expiry, the daily login limit, Kobo shelf sync, real e-mail delivery, reverse proxy/SSO, conversion and duplicate resolution.
