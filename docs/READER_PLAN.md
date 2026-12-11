# In-App Reader & Two-Way Kobo Position Sync Plan

Approved by the owner on 2026-12-10. Adds offline EPUB/KEPUB (and PDF) reading inside Colophon using **Readium Swift Toolkit 3.11.1** (`ReadiumShared`, `ReadiumStreamer`, `ReadiumNavigator` — native `WKURLSchemeHandler`, no `GCDWebServer`) with exact sentence-level two-way reading-position sync against CWA v4.0.8's Kobo sync API.

## Verified protocol facts (Phase R0, 2026-12-10)

Verified against `colophon-cwa-test` (CWA v4.0.8) and `cps/kobo.py` / `cps/kobo_auth.py` / `cps/helper.py`:

1. **Byte-identical KEPUBs:** Requesting `/download/<id>/kepub` (session cookie) or `/kobo/<token>/download/<id>/kepub` invokes `kepubify` on demand, stores the resulting `.kepub` in Calibre's book folder, and serves the exact same file to both the Kobo and Colophon. Both devices therefore share identical `<span class="koboSpan" id="kobo.X.Y">` anchors and chapter `Source` paths. PDF-only books return `404` for `/kepub` and fall back to `.epub` / `.pdf`.
2. **Non-rotating Kobo token:** `/me` links to `/kobo_auth/generate_auth_token/<uid>`. Fetching it returns the user's existing 32-hex-char token without rotating it (never invalidates the Kobo's `Kobo eReader.conf`). On `localhost`/`127.*` CWA hides the token in HTML; in Settings we also allow pasting the token manually as a fallback.
3. **Reading state API (`/kobo/<token>/v1/library/<book_uuid>/state`):**
   - `@csrf.exempt`, works for every book in the library by `uuid` (Kobo-shelf or not).
   - Send with cookies disabled (`httpShouldHandleCookies = false`) so `@requires_kobo_auth`'s `login_user` never interferes with the main session cookie.
   - **Never call `/kobo/<token>/v1/library/sync` from Colophon** — that advances the per-user Kobo sync cursor and causes the physical Kobo to skip new books.
   - **Never bulk-call `GET /state` across the library** — CWA's `get_or_create_reading_state` inserts a new DB row with `LastModified = now` on first `GET`. Only call `GET /state` when opening a book (or refreshing downloaded/currently-reading books).
   - **`PUT` advances `LastModified` and `PriorityTimestamp`** server-side to UTC now, which triggers `ChangedReadingState` on the Kobo's next Wi-Fi sync. Setting `Status: "Finished"` also flips `read_status = True` in CWA's library.
   - **`PUT` required JSON shape:** `ReadingStates[0]` must contain `CurrentBookmark` (`ProgressPercent`, `ContentSourceProgressPercent`, optional `Location { Value, Type, Source }`), `Statistics` (`{}` allowed), and `StatusInfo` (`{"Status": "Reading" | "Finished" | "ReadyToRead"}`).

## Architecture

### 1. `CWAClient` (`KoboReadingState.swift` + `CWAClient+Kobo.swift`)
- Pure Swift `Sendable` models matching CWA's JSON:
  - `KoboReadingState` (`entitlementID`, `lastModified`, `priorityTimestamp`, `status: KoboReadStatus`, `timesStartedReading`, `bookmark: KoboBookmark?`, `statistics: KoboStatistics?`)
  - `KoboBookmark` (`progressPercent`, `contentSourceProgressPercent`, `location: KoboLocation?`, `lastModified`)
  - `KoboLocation` (`value`, `type`, `source`) — where `type == "KoboSpan"` carries `value = "kobo.X.Y"` and `source = "OEBPS/...xhtml"`
- Routes:
  - `koboAuthToken()` — parses `/kobo_auth/generate_auth_token/<uid>` from `/me` link (reuses existing token, never deletes/rotates).
  - `koboReadingState(token:bookUUID:)` — `GET /kobo/<token>/v1/library/<uuid>/state` (no cookies).
  - `updateKoboReadingState(token:bookUUID:update:)` — `PUT /kobo/<token>/v1/library/<uuid>/state` (no cookies).
  - `downloadURL(bookID:format: "kepub")` — already works with `CWASession.authorizedRequest(for:)`!

### 2. `LibraryStore` (Schema v5: `downloadedBook` & `readingProgress`)
- `downloadedBook` table (keyed by `bookID`):
  - `format` (`KEPUB`, `EPUB`, `PDF`), `fileName` (relative to `Library/Application Support/Colophon/Books/<bookID>/`), `fileSize`, `downloadedAt`, `bookLastModified` (to detect server re-uploads if needed).
- `readingProgress` table (keyed by `bookID`):
  - `locatorJSON` (Readium `Locator` JSON for instant exact local restore)
  - `koboSource`, `koboSpanID`, `progressPercent`, `chapterProgressPercent`, `status` (`readyToRead` / `reading` / `finished`)
  - `localUpdatedAt` (Date), `serverSyncedAt` (Date?), `serverPriorityTimestamp` (Date?)
  - `needsPush` (Bool — offline dirty flag; pushed automatically when back online)
  - `lastOpenedAt` (Date — drives "Continue Reading" ordering)
- Sign-out deletes downloaded book files and clears both tables (and any cached Kobo token in Keychain).

### 3. Reader Engine (`App/Features/Reader/`)
- **Dependencies in `project.yml`:**
  - `Readium`: `https://github.com/readium/swift-toolkit.git`, `exactVersion: 3.11.1`
  - Products on `Colophon` target only (NOT ShareUpload or Widgets): `ReadiumShared`, `ReadiumStreamer`, `ReadiumNavigator`.
- **`BookDownloadManager`** (`@MainActor @Observable`):
  - Streams `KEPUB` first (falls back to `EPUB`, then `PDF`), stores atomically in Application Support (excluded from iCloud backup), tracks live download progress/cancel, and supports deleting local copies to reclaim storage (in Book Detail & Settings).
- **`ReadiumBookSession` & `ReaderView`**:
  - Opens local file with `AssetRetriever` + `PublicationOpener` (`DefaultFileAsset`, `DefaultParser`).
  - Wraps `EPUBNavigatorViewController` (or `PDFNavigatorViewController` for PDFs) in a `UIViewControllerRepresentable` inside a full-screen reader cover (hides tab bar / status bar on tap).
  - **Reader Preferences** (persisted per device in `UserDefaults`): theme (System / Light / Sepia / Dark), font family (Publisher / Serif / Sans; OpenDyslexic was removed on 2026-12-10), font size, line height, margins, scroll vs paginated mode.
  - **Chrome (toggled by center tap):** top bar (Close, book title, Sync status indicator, TOC button, Appearance `Aa` popover); bottom bar (chapter title, progress percentage & scrubber, page-in-chapter).
- **`KoboSpanBridge`** (the sync magic):
  - **Reading current position (Colophon → Kobo):** On `navigator(_:locationDidChange:)` (debounced ~1.5s + on close/background), run a tiny JS snippet via `epubNavigator.evaluateJavaScript(...)`:
    - Finds the first `.koboSpan[id^="kobo."]` whose bounding rect intersects the visible viewport (starting at top-left reading edge) and returns its `id` (`"kobo.42.3"`).
    - Combines that with Readium's `locator.href` (normalized to match the EPUB ZIP's internal `Source` path, e.g. `OEBPS/...xhtml`), `locator.locations.totalProgression * 100`, and `locator.locations.progression * 100`.
    - Saves immediately to `LibraryStore.readingProgress` (`needsPush = true`), and pushes via `PUT .../state` (offline-safe: retries automatically on reconnect / foreground).
  - **Jumping to Kobo position (Kobo → Colophon):**
    - On open (and via manual "Sync Position" button), fetch `GET .../state`.
    - Ignore empty newly-created states (`location == nil && progressPercent == nil`).
    - Compare `server.priorityTimestamp` vs local `serverPriorityTimestamp` / `localUpdatedAt`:
      - If this book has no local position yet, jump straight to the Kobo position automatically.
      - If both have positions and server is meaningfully different (`> 1%` or different chapter/span) and newer, show a clean non-blocking pill banner at the top of the reader: *"Kobo is at Ch. 7 · 42% — Jump"* (with Dismiss) so we never yank the user unexpectedly.
    - **Exact jump:** Resolve `koboSource` to the matching `publication.readingOrder` `Link` (matching full path or suffix), navigate Readium to `Locator(href: link.url(), mediaType: ..., locations: .init(fragments: [koboSpanID]))` — and if Readium's fragment jump doesn't land precisely in paginated mode, call `evaluateJavaScript` to scroll the `koboSpan` element's column into view (`getElementById(id).scrollIntoView()`).
    - **Plain EPUB fallback:** Navigate to the chapter `Link` with `progression: contentSourceProgressPercent / 100` (or `totalProgression: progressPercent / 100` if `Source` doesn't match).

## Implementation Phases

- **Phase R0 (Done 2026-12-10):** Local CWA v4.0.8 spike verifying token stability, on-demand KEPUB conversion, `GET`/`PUT /v1/library/<uuid>/state`, `PriorityTimestamp` advancement, `Finished` → `read_status`, and Readium 3.11.1 `WKURLSchemeHandler` packaging.
- **Phase R1 — Offline Reader MVP (Done 2026-12-10):**
  - Add Readium 3.11.1 to `project.yml`, add `downloadedBook` + `readingProgress` tables (Schema v5) to `LibraryStore`.
  - Build `BookDownloadManager` (KEPUB → EPUB → PDF preference) and local storage management.
  - Build `ReaderView` + `EPUBNavigatorViewController` + `PDFNavigatorViewController` wrapper: themes, typography (`Aa`), TOC sheet, scrubber, progress persistence, and prominent **Read** button on `BookDetailScreen`.
- **Phase R2 — Two-Way Kobo Position Sync (Done 2026-12-10):**
  - Add Kobo token discovery (with Settings fallback) and `GET`/`PUT /kobo/<token>/v1/library/<uuid>/state` to `CWAClient` with unit + live contract tests.
  - Wire `KoboSpanBridge` (`evaluateJavaScript` for `.koboSpan` read/jump + chapter-% fallback), conflict banner, offline push queue, and `Finished` sync at ≥ 98% / end of book.
  - Surface subtle reading progress indicators (`42%`) on library/detail views and a "Continue Reading" entry.
- **As built (R1–R2):** see `docs/STATUS.md` "Phases R1–R2" for what differs from this plan: `ReadingCenter` instead of `BookDownloadManager`; positions recorded 450 ms after the page settles (not 1.5 s); "moved" auto-jumps with a Go Back banner when nothing here is unsent, and only an unsent local position gets the "Go There" offer; Finished at ≥ 99.5 % of the book or ≥ 98 % of the last chapter.
- **Phase R3 — Reader Polish (not started):**
  - In-book search (Readium `SearchService`), local highlights & bookmarks stored in `LibraryStore`, iPad two-column spread, and configurable tap zones / page-turn animation.
