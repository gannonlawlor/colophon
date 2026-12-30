# Native iOS companion for Calibre-Web-Automated: build plan

Written 2026-12-08. Target server: Calibre-Web-Automated (CWA) v4.0.8.

**Status of the facts in this plan.** Phase 0 (2026-12-09) ran every route below against a local CWA v4.0.8 server. The precise, verified reference is `docs/API_NOTES.md`; where this plan and that file disagree, the notes win. What Phase 0 changed is listed in `docs/STATUS.md`.

## 1. Product scope

A library manager for the phone: browse, fix metadata, organise, and send books on. No reader.

Out of scope for every phase: user/server administration, generic OPDS servers, Android. (In-app reading and Kobo position sync were out of scope at first and were added later: `docs/READER_PLAN.md`.)

Other servers of the Calibre-Web family were out of scope until 2026-12-30, when the owner asked for them: see [§8](#8-other-servers).

## 2. Key design decisions

### 2.1 A local index is the foundation, not a later feature

`/ajax/listbooks` supports only free-text search, sort and paging. It has no filters for author, series, tag, format or read state, and no "missing cover" query. The web UI's filtered views return HTML.

So the app keeps a local SQLite copy of every book's metadata, synced from `/ajax/listbooks`, and runs all filtering, search and the "needs attention" queue locally.

listbooks rows have no publication date, rating, identifiers, formats or file sizes (those fields are always empty), and no last-modified time. The index therefore fills them in a second pass: formats, sizes and publication date from the paged OPDS feed, rating per book from `/ajax/book/<uuid>` (HTTP Basic), identifiers per book from the edit form when the book is opened or edited. This changes the earlier tiering: **offline browsing comes almost free in Phase 1**, instead of being a late add-on. Edits stay online-only.

### 2.2 Three transport surfaces, one client

| Surface | Auth | Used for |
|---|---|---|
| Internal web routes (`/ajax/*`, `/admin/book/*`, `/shelf/*`, `/metadata/*`) | Session cookie + CSRF token | Reading the library, all writes |
| OPDS (`/opds/*`), `/ajax/book/<uuid>` | HTTP Basic | Shelf lists and contents; formats, sizes, publication date and rating, which listbooks lacks |
| HTML scraping | Session cookie | CSRF token, the full edit form (identifiers), custom column definitions, the account's roles |

HTML scraping is the fragile part. Keep it in one module, cover it with fixture tests, and fail with a clear "server version not supported" error rather than a crash.

### 2.3 Stack

- **Language/UI:** Swift 6, SwiftUI, strict concurrency. Minimum iOS 26 (personal app, so no reason to carry older APIs). **Decision needed** if you want a lower floor.
- **Structure:** View / Model / ViewModel with `@Observable`, the same pattern AudioBooth uses.
- **Persistence:** GRDB over SQLite, with FTS5 for search. Chosen over SwiftData because the app's core is ad-hoc filter queries and full-text search across a few thousand rows, and an App Group database shared with the share extension and widget.
- **Networking:** `URLSession` with a dedicated cookie store. No networking library.
- **Dependencies:** GRDB, SwiftSoup (HTML parsing), Nuke (cover loading and caching). OPDS parsed with Foundation's `XMLParser`.
- **Secrets:** Keychain, in a shared access group so the share extension can upload.

### 2.4 Repository layout

Repo at `/Users/gannonlawlor/Development/<app-name>`, tool versions pinned with mise.

```
App/                    SwiftUI app target
Packages/
  CWAClient/            HTTP, auth, CSRF, route wrappers, HTML/OPDS parsing. No UI.
  LibraryStore/         GRDB schema, sync engine, queries
Extensions/
  ShareUpload/          Phase 4
  Widgets/              Phase 5
Fixtures/               Recorded server responses for tests
```

`CWAClient` has no dependency on the store or UI, so it can be tested against fixtures and a real server on its own.

## 3. Server API reference

### 3.1 Authentication

- `GET /login` to obtain the CSRF token from the page, then `POST /login` with form fields `username`, `password`, `remember_me`, `csrf_token`.
- CSRF is Flask-WTF `CSRFProtect`. Every POST needs the token. Send it as the `X-CSRFToken` header: form posts also accept a `csrf_token` field, JSON posts accept only the header. The token lives in any HTML page (`/me`).
- **Login is rate-limited to 3 per minute and 40 per day per username.** The client must reuse the session and the remember-me cookie, re-authenticate at most once per failure, and never retry login in a loop.
- Session expiry shows up as a 302 to `/login?next=…` on every route, JSON ones included. A POST with a missing or stale CSRF token gets 400 HTML.
- The remember-me cookie alone restores a session, for up to a year.
- **Session protection defaults to "strong":** a changed User-Agent or client IP logs the session out and invalidates the remember-me cookie. The client sends one fixed User-Agent everywhere and treats an IP change (Wi-Fi to cellular) as a likely re-login. See STATUS.md open questions.
- `GET /health` (no auth) returns the server version (`CWA/v4.0.8`).
- Custom headers (for a reverse proxy or SSO gateway) must be attached to every request, including cover image loads.

### 3.2 Reading

| Route | Returns | Notes |
|---|---|---|
| `GET /ajax/listbooks?offset&limit&sort&order&search` | `{totalNotFiltered, total, rows[]}` | Requires login only. Includes archived books. Default order is date added, newest first. |
| `GET /get_authors_json?q=`, `/get_tags_json`, `/get_series_json`, `/get_publishers_json`, `/get_languages_json` | All substring matches (languages: up to 5) | Server autocomplete. The local index gives better autocomplete; these are a fallback. |
| `GET /ajax/book/<uuid>` | JSON, HTTP Basic | Formats with sizes, publication date, rating (0–10), last modified. No identifiers. About 50 ms each. |
| `GET /cover/<id>/<resolution>` | Image | `sm` 162×255, `md` 324×510, `lg` 445×700 (WebP), `og` original. No cover: 200 with an SVG placeholder. |
| `GET /download/<id>/<format>` | File | Format in lower case; supports Range |
| `GET /opds/shelfindex`, `/opds/shelf/<id>` | Atom XML | Only source of shelf lists and membership |
| `GET /opds/magicshelfindex`, `/opds/magicshelf/<id>` | Atom XML | Magic Shelves |
| `GET /ajax/emailstat` | Task list JSON | Server task queue: sends, conversions |

Useful fields in a `/ajax/listbooks` row: `id, uuid, title, sort, authors, author_sort, series, series_index, tags, publishers, languages, comments, has_cover, atom_timestamp` (date added), `is_archived, read_status`, custom columns. Full shape in `docs/API_NOTES.md` §4.1.

Caveats in that shape:
- `authors` is one string joined with `" & "`; other lists are joined with `","`. A tag containing a comma cannot be split correctly. Calibre's own tools turn commas in tags into `;`, so such tags are rare; how common they are in the owner's library is still open.
- `timestamp`, `pubdate`, `last_modified`, `ratings` and `identifiers` are always empty. `data` holds file base names, not formats. `series_index` is 1.0 for books without a series. `languages` are display names, not codes.
- Its `sort` parameter is buggy (title sort returns no rows); sort locally.

### 3.3 Writing

| Route | Body | Covers |
|---|---|---|
| `POST /ajax/editbooks/<field>` | form `pk`, `value` (+ `checkA` for authors) | `title`, `sort`, `authors`, `author_sort`, `series`, `series_index`, `tags`, `publishers`, `languages` (display names), `comments`, `rating` (stars, halves allowed), custom columns. `is_archived` and `read_status` exist but do not take an explicit value reliably (they toggle). `comments` returns 500 on a book that had no description, although it saves. |
| `POST /admin/book/<id>` | multipart form | Everything, including `pubdate`, identifiers, `cover_url`, and file field `btn-upload-cover` |
| `POST /ajax/toggleread/<id>`, `/ajax/togglearchived/<id>` | none | Toggle only |
| `POST /ajax/editselectedbooks` | JSON `selections[]` + any of `title, title_sort, author_sort, authors, categories, series, languages, publishers, comments` | Bulk edit. `categories` replaces tags; empty values are ignored. |
| `POST /ajax/readselectedbooks`, `/ajax/archiveselectedbooks`, `/ajax/deleteselectedbooks` | JSON selections (+ `markAsRead` / `archive`) | Bulk state. "false" is only safe on books whose current state is true (see API notes §5.1). |
| `POST /ajax/delete/<id>` | | Delete book |
| `POST /shelf/add/<shelf>/<book>`, `/shelf/remove/<shelf>/<book>` | | Shelf membership |
| `POST /shelf/add_selected_to_shelf` | JSON | Bulk shelf add |
| `POST /shelf/create`, `/shelf/edit/<id>`, `/shelf/delete/<id>` | form incl. `is_public`, `kobo_sync` | Shelf management |
| `POST /metadata/search` | form `query` | JSON list of provider results |
| `POST /upload` | multipart | New book: file field `btn-upload`. Adding a format to an existing book: `btn-upload-format` + `book_id`. Asynchronous; the server may convert the file (a PDF became EPUB). |
| `POST /send/<id>/<format>/<convert>` | | Email to the profile's e-reader address |
| `POST /send_selected/<id>` | form `selected_emails` | Email to chosen addresses |

Editing permissions: the edit routes need the account's "edit" role; upload needs "upload"; delete needs "delete".

**Two write paths, by design.** `/ajax/editbooks/<field>` changes one field and nothing else, so it is the default. `POST /admin/book/<id>` replaces the whole record, so use it only for what the single-field route cannot do (publication date, identifiers, cover, a description on a book that has none), and always load the current form first and send every field back. Even an unchanged round trip splits tags containing commas, recomputes author sort and truncates half-star ratings; an omitted `pubdate` resets the date and an omitted `comments` stores the text "None". The app restores a half-star rating through the single-field route afterwards.

## 4. Phases

Each phase ends with something usable. Phases 0 to 3 are the first version.

### Phase 0: API spike and fixtures (done 2026-12-09)

Done against a local test server instead of the owner's server; see `docs/STATUS.md`. No app code. A script that exercises the server and records responses.

1. Log in, capture cookies and CSRF token; confirm the header vs form-field question.
2. Page through `/ajax/listbooks`; record the row shape, especially `data`, `identifiers`, custom columns, and the largest workable `limit`.
3. Change one field on one chosen book via `/ajax/editbooks/title`, then change it back.
4. Load `/admin/book/<id>`, record every form field name, post it back unchanged, confirm nothing changed.
5. Fetch `/opds/shelfindex` and one shelf with Basic auth.
6. `POST /metadata/search` with one query; record the result shape.
7. Record which server-side features are enabled: SMTP, Kobo sync, upload, Magic Shelves, kepubify, custom columns.

**Output:** fixture files, a short list of confirmed/changed assumptions, and a go/no-go on the scraping approach.
**Needs from you:** server URL, a login with edit rights, and one book you don't mind being touched.

### Phase 1: Foundation

Done; see `docs/STATUS.md` for decisions and deviations (no CI without a remote, identifiers and magic-shelf contents on demand).

**Project and client**
- Xcode project, packages, mise pins, CI build and test on push.
- `CWAClient`: session and cookie store, CSRF fetch and refresh, custom headers, typed errors (`unauthorized`, `forbidden`, `rateLimited`, `unsupportedServer`, `network`).
- Re-authentication: one silent attempt with Keychain credentials, then surface a sign-in prompt. A local counter guards the login rate limit.

**Connection screen**
- Server URL, username, password, optional custom headers (name/value pairs).
- Validates by logging in and reading one page of books; reports the server version and the account's roles so later screens can hide actions the account cannot perform.

**Local index and sync**
- Schema: `books`, `authors`, `tags`, `series`, `publishers`, `languages`, `formats`, `identifiers`, link tables, `shelves`, `shelf_books`, an FTS5 table over title/authors/series/tags/description, and `sync_state`.
- **Full sync:** page through `/ajax/listbooks` in pages of 500, upsert, then delete local rows not seen. Runs on first launch, pull-to-refresh, and when the app has been away for a day. 3,000 books take under 2 s.
- **Enrichment:** after a full sync, page through an OPDS feed for formats, sizes and publication date, and fetch `/ajax/book/<uuid>` for ratings (Basic auth, about 50 ms per book, a few in parallel, only for new books or on full sync). Identifiers load from the edit form when a book is opened. File sizes are approximate: CWA rewrites files after edits without updating the recorded size.
- **Quick sync:** fetch the newest page (date-added order) on every foreground to pick up newly ingested books; stop at the first known id.
- **Write-through:** after any successful edit, update the local row immediately rather than waiting for a sync.
- Shelves sync from OPDS on foreground and after any shelf change.

**Done when:** a fresh install signs in, syncs the whole library, shows a count, survives a killed session and an airplane-mode launch.

### Phase 2: Browsing

**Library**
- Cover grid and list views with a toggle; remembered per device.
- Sort by date added, title, author, series (series then index); ascending/descending.
- Backed by the local index, so scrolling never waits on the network. Covers load lazily through Nuke with a disk cache and a size-appropriate resolution.

**Search and filters**
- One search box over the FTS table, results as you type.
- Filter sheet: author, series, tag, language, format, read/unread, archived. Multiple filters combine; active filters show as removable chips.
- Tapping an author, series or tag anywhere applies it as a filter.

**Book detail**
- Cover, title, authors, series and position, description (rendered from HTML), tags, publisher, date, language, rating, identifiers (ISBN and others tappable where a URL makes sense), formats with file sizes, shelves it is on, date added.
- Actions: edit, read/archive toggles, add to shelf, send to, download.

**Recently added**
- A dedicated tab ordered by date added, grouped by day, with a badge for books added since last visit. Each row shows which fields are missing so triage is one glance.

**Done when:** every book is reachable within two taps or a search, and the app is usable offline for browsing.

### Phase 3: Editing and organising

**Metadata editor**
- Fields: title, authors, series and index, tags, description, rating, publisher, publication date, language, identifiers.
- Authors and tags are token fields: type to autocomplete from the local index, with an explicit "create new" row so a typo cannot silently create a near-duplicate.
- Save sends only changed fields: single-field route where it exists, full form for publication date and identifiers.
- Failed fields are reported individually and stay dirty; succeeded fields are committed.
- Description edited as plain text with basic formatting preserved. The server keeps `p`, `b`, `i`, `h2`, lists, `blockquote` and http(s) links, and turns `u`, `img`, `table` and `script` into visible escaped text, so the editor emits only the kept tags.

**Cover replacement**
- Sources: photo library (`PhotosPicker`), camera, pasted or typed URL.
- Crop to book proportions, downscale and JPEG-encode on device, upload through the full form (`btn-upload-cover`); URL covers go through `cover_url` so the server fetches them.
- Invalidate the cached cover afterwards.

**Read and archive**
- Buttons on detail; leading/trailing swipe actions in lists. Optimistic update, rolled back with an error message on failure.
- No route sets read or archive state reliably: "false" toggles, and a never-read book becomes read whatever is sent. So every change first re-reads the book's current state from the server and sends a toggle only when it differs; a stale local state then cannot flip it the wrong way.

**Shelves**
- Shelves tab listing shelves with counts; shelf contents view.
- Add/remove from a book's detail screen and context menu; create a shelf (name, public, Kobo sync where the server has it enabled).
- Magic Shelves shown read-only.

**Done when:** every edit the web UI's book page offers can be done in the app, and an interrupted save never leaves the local index disagreeing with the server after the next sync.

### Phase 4: The differentiators

**4a. Fetch metadata from providers**
- From the editor: search prefilled with title and author, editable.
- Results list from `/metadata/search`, labelled by provider, with cover thumbnails.
- Choosing a result opens a **field-by-field comparison**: current value beside proposed value, a switch per field, identical fields collapsed, cover shown as side-by-side images. Defaults: fill empty fields, leave populated ones off.
- Tags merge rather than replace, with a per-tag pick.
- Apply runs through the same save pipeline as the editor.

**4b. Needs-attention queue**
- Local queries: no cover, no description, no tags, no series, no identifier, no language, placeholder publication date, "Unknown" author.
- Each rule can be switched off (not every book belongs to a series). A book can be dismissed per rule; dismissals are stored locally.
- Shown as a list of rules with counts; inside a rule, a swipe-through flow: fix (jumps straight to provider fetch), skip, dismiss.

**4c. Bulk edit**
- Multi-select mode in any list, with "select all in current filter".
- Actions: add/remove tags, set series, set author, set publisher, set language, add to shelf, mark read/unread, archive, send to.
- `/ajax/editselectedbooks` replaces tags, so "add tag" and "remove tag" run as per-book `/ajax/editbooks/tags` edits with a progress sheet. "Set series/author/publisher/language" can use the bulk route.
- Always show a confirmation summarising the change and the number of books; report per-book failures.

**4d. Share sheet upload**
- Share extension accepting EPUB, PDF, MOBI, AZW3, CBZ and friends from Files, Safari, Mail.
- Uses the shared Keychain group and a background `URLSession` upload so large files survive the extension's memory limit and dismissal.
- Upload is asynchronous on the server because CWA ingests and may convert. The app shows "uploaded, processing" and the book appears in Recently Added on the next quick sync.
- Also available in-app via a file picker.

**4e. Send to**
- One "Send to…" menu on detail and in bulk actions, listing:
  - **Apple Books and other apps:** download the file, present the share sheet. EPUB or PDF only for Books.
  - **Each configured e-reader address:** `/send_selected/<id>`. Reports "queued", then follows the task via `/ajax/emailstat`.
  - **Kobo:** each shelf with Kobo sync on; the action is adding the book to that shelf. Hidden if the server syncs the whole library.
- Format is chosen automatically (EPUB first); ask only when there is a real choice.
- Entries that need server setup that is missing (no SMTP, no e-reader address) are shown disabled with the reason.

**Done when:** a newly ingested book with poor metadata can be found, corrected from a provider, tagged, shelved and sent to a device without opening the web UI.

### Phase 5: Later

**Offline hardening**
- Already browsable offline from Phase 1. Add: pre-caching of cover thumbnails for the whole library (optional, with a size estimate), clear offline indicators, and disabled edit controls with an explanation.
- Still no queued offline edits.

**CWA admin panel** (shown only to admin accounts)
- Library refresh (`/cwa-library-refresh`).
- Duplicates: status, trigger scan, review groups, preview and execute a resolution, dismiss (`/duplicates/*`). Resolution is destructive, so it gets a preview screen and a confirmation.
- Task and ingest status from `/ajax/emailstat`; conversion and EPUB-fixer status from their status routes.
- CWA's stats pages are HTML; link out to the web UI rather than scrape them.

**ISBN barcode scan**
- Scan with VisionKit's data scanner, look up through `/metadata/search`.
- If the book is already in the library, open it. If not, add it to a wishlist.
- A CWA shelf can only hold books that exist in the library, so the wishlist is a local list in the app. In Phase 6 a wishlist entry gets a "find in Shelfmark" action.

**Platform polish**
- iPad: three-column `NavigationSplitView`, keyboard shortcuts, drag a book onto a shelf.
- Widget: recently added covers, reading from the App Group database.
- Spotlight: index title/author/series from the local index; tapping opens the book.
- Shortcuts (App Intents): search library, open book, mark read, add to shelf, send to device, upload file.

**Custom columns**
- Only if you use them. Column definitions come from the edit form HTML; enum values from `/ajax/getcustomenum/<id>`.
- Display on detail, edit through `/ajax/editbooks/<column>`, available as filters.

### Phase 6: Shelfmark (last)

**Removed 2026-12-10.** The owner found it too slow to be useful and had the whole integration taken out of the app (see `docs/STATUS.md`, "Shelfmark removed"). The text below is the original plan, kept as history; the code, the `ShelfmarkClient` package, its fixtures, API notes and test server scripts are in git history up to commit `e877aea`.

**Done 2026-12-09** against a local Shelfmark v1.8.0 test server (see `docs/STATUS.md` Phase 6 and `docs/SHELFMARK_API_NOTES.md`). Corrections to the plan below, found in the spike: the session login route is `POST /api/auth/login` (verified); `/api/auth/check` ignores the API key, so the key's identity comes from `/api/users/me/edit-context`; progress is polled from `/api/activity/snapshot` (queue plus requests in one call); `POST /api/releases/download` takes the release object plus book context and the queued task id is the release's `source_id`; the request/approval flow was built (the owner may share the instance); "find missing books" needs the provider's `view_series` capability (Hardcover only in v1.8.0), so it is hidden otherwise. The build flag exists: the `Store` configuration compiles without Shelfmark (`docs/DISTRIBUTION.md`).

Shelfmark is a separate server with a documented JSON API under `/api/`, so this phase is cleaner than the CWA work. It gets its own package, `ShelfmarkClient`, and its own connection settings.

**Auth**
- Either a browser-style session login or the `SHELFMARK_API_KEY`, sent as `Authorization: Bearer` or `X-Api-Key`.
- The API key acts as an admin and is root-equivalent on that server (an admin can configure a post-download script). Store it in the Keychain, require HTTPS, and prefer session login where it works **(verify the session login route)**.

**Flow**
1. Search: `GET /api/metadata/search?query=`.
2. Releases for a result: `GET /api/releases?provider=&book_id=&content_type=ebook`.
3. Queue one: `POST /api/releases/download` with the chosen release object.
4. Progress: poll `GET /api/status` and `/api/downloads/active`. The WebSocket does not accept the API key, so polling is the only option with key auth.

**Integration with the rest of the app**
- Mark results already in the library by matching against the local index (ISBN first, then title and author).
- When a download finishes, Shelfmark drops it into the CWA ingest folder; the app runs a quick sync and the book shows up in Recently Added, ready for the Phase 4 workflow.
- Entry points: a Shelfmark search tab (hidden unless configured), "find in Shelfmark" on wishlist entries, and "find missing books" from a series view.
- Request/approval flow for non-admin users: only if you share the instance.

**Risk specific to this phase:** an app that searches and downloads from arbitrary sources may be rejected in App Store review. If you plan to publish the app, keep this phase behind a build flag so the store build can ship without it.

## 5. Testing

- **Unit:** parsers and request builders against the Phase 0 fixtures, including malformed and logged-out responses.
- **Store:** sync engine tests with an in-memory database (insert, update, delete detection, write-through).
- **Contract:** a suite that runs `CWAClient` against a disposable CWA container loaded with a small sample library. Run it before each release and whenever CWA publishes a new version. If this container becomes a standing dev service it gets registered with `devctl`.
- **UI:** a small set of flows (sign in, edit a title, apply provider metadata) against a stubbed client.

## 6. Risks

| Risk | Mitigation |
|---|---|
| Internal routes change in a CWA update | All routes in one package; contract suite; show the supported server version and warn on newer ones |
| Full-form edit overwrites fields the app did not mean to change | Single-field route by default; full form always round-trips the server's current values; Phase 0 confirms a no-op post changes nothing |
| Login rate limit locks the account | Session reuse, one re-auth attempt, local counter |
| List serialisation loses information (commas in tags, formats, identifiers) | Phase 0 measures it; fall back to per-book fetch for the affected fields |
| Bulk actions do something unintended to many books | Confirmation with counts, per-book result report, no bulk delete in the app |
| Reverse proxy or SSO in front of the server breaks cookie login | Custom headers from Phase 1; test against the owner's actual setup once he allows it |
| "Strong" session protection logs the app out when the phone's IP changes | Fixed User-Agent; remember-me plus one silent re-login; recommend Tailscale or "basic" protection to the owner |

## 7. Decisions still open

1. Minimum iOS version (plan assumes 26).
2. App name and bundle identifier.
3. Personal use only, or published and open source? This affects the licence, the Shelfmark build flag, and how much multi-server tolerance is worth building.
4. Whether your library uses custom columns (decides if that item is ever built).

## 8. Other servers

Decided by the owner on 2026-12-30: Calibre-Web-NextGen first, then stock Calibre-Web. They share most routes with CWA 4, so they are products inside the one `CWAClient` (`ServerProduct`), not separate back ends.

| Order | Server | State | How |
|---|---|---|---|
| 1 | Calibre-Web-NextGen 4.x | built 2026-12-30, tested with 4.1.121 | CWA 4's routes, plus its `/api/v1/books` for the date added. Differences: `docs/API_NOTES.md` §16. |
| 2 | Calibre-Web 0.6.28 and later | built 2026-12-30, tested with 0.6.28 | The same routes in an older form: recognised by its pages, JSON edits, no magic shelves or CWA administration. Differences: §17. |
| 3 | CWA 5.x | **next, not started** | A new major version with a rewritten interface; Colophon refuses it today. Plan: read and write through its `/api/v1` instead of pages. Until then an owner's server should stay on 4.0.8. |
| later | calibre Content Server | only if users ask | Medium effort; its own back end behind `LibraryRemote`. |
| later | Grimmory | maybe | Large effort. |
| no | BookOrbit, Komga, Kavita, Audiobookshelf, generic OPDS | not planned | Reasons in `docs/BACKEND_EVALUATION.md`. |

Anything from "later" needs a second implementation of `LibraryRemote` and the editing pipeline, not another `ServerProduct`. The evaluation read documentation and source only; none of those servers was run.

A version counts as tested (editing on from the start) only after the whole contract suite passed on it: `make test-matrix VERSIONS=ng-v4.1.121`, `VERSIONS=cw-0.6.28`.
