# Status

| Phase | State | Notes |
|---|---|---|
| 0 API spike and fixtures | done 2026-12-09 | Against a local CWA v4.0.8 test server, not the owner's server. Reference: `docs/API_NOTES.md`. Fixtures: `Fixtures/cwa-4.0.8/`. Server: `docs/TEST_SERVER.md`. |
| 1 Foundation | done 2026-12-08 | Packages `CWAClient`, `LibraryStore`/`LibrarySync`; app shell with connection, initial sync, placeholder library, settings. Map: `docs/ARCHITECTURE.md`. Details below. |
| 2 Browsing | not started | |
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
