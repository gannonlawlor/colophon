# Comic Reader (CBZ / CBR) Plan

Adds offline `.cbz` and `.cbr` comic/manga reading to Colophon's in-app reader, reusing Readium Swift Toolkit 3.11.1's built-in comic pipeline (`ComicFormatSniffer`, `ImageParser`, `ComicInfoParser`, and `EPUBNavigatorViewController` over `WKURLSchemeHandler` — no `GCDWebServer`) plus `UnrarKit` (`2.11.0-beta2`) for RAR3/RAR4/RAR5 `.cbr` archives.

## Architecture

### 1. Dependencies & Licensing
- **CBZ (ZIP):** Handled natively by Readium 3.11.1 (`ZIPArchiveOpener` → `ComicFormatSniffer` → `ImageParser` → `ComicInfoParser` → `EPUBNavigatorViewController`). Zero new dependencies.
- **CBR (RAR):** Add `abbeycode/UnrarKit` (`2.11.0-beta2`) to `project.yml`, linked only into the `Colophon` app target (not `ShareUpload` or `Widgets`).
  - `UnrarKit` ships its own `PrivacyInfo.xcprivacy` (`NSPrivacyTracking = false`, `FileTimestamp` `C617.1` / `3B52.1`, no data collected).
  - Acknowledgements (`scripts/update-acknowledgements.py` → `App/Support/Acknowledgements.json`) include both `UnrarKit` (BSD 2-Clause) and its bundled `UnRAR` engine (RARLAB freeware license).

### 2. Archive Normalization & Storage (`ComicArchive.swift`, `BookFileStore.swift`)
Solid RAR archives cannot random-access page *N* without decompressing from page 0 on every page turn. Instead of decoding RAR on the fly:
- Inspect magic bytes on download adoption (`PK\x03\x04` → ZIP; `Rar!\x1A\x07` → RAR4/RAR5):
  - **`.cbz` (or misnamed `.cbr` that is actually a ZIP):** store directly as `book.cbz` at zero repack cost.
  - **Real RAR `.cbr` (or misnamed `.cbz` that is actually a RAR):** extract once off the main thread using `UnrarKit` (`URKArchive`), rejecting encrypted archives, path traversal (`..`), hidden files (`._*`, `.DS_Store`, `Thumbs.db`, `__MACOSX/`), and oversized archives (max 5,000 entries / 2 GB), keeping bitmap images (`jpg`, `jpeg`, `png`, `webp`, `gif`, `avif`, `jxl`, `bmp`, `tiff`) + `ComicInfo.xml`, and write a stored (uncompressed) `.cbz` via a pure-Swift `StoredZipWriter` (using Darwin `zlib` `crc32`). Delete the temporary `.cbr`.
- `DownloadedBookRecord.format` keeps the server format (`CBZ` or `CBR`) for display in Book Detail / Settings, while `BookFileStore.fileName(format:)` maps both to `book.cbz` so Readium opens both identically with instant random-access page turns and scrubbing.

### 3. Format Selection & Downloads (`ReadingCenter.swift`)
- `formatsToTry(available:prefersKEPUB:)` order: `KEPUB` (if preferred) → `EPUB` → `KEPUB` (if not preferred) → `CBZ` → `CBR` → `PDF`.
- Fallback list before enrichment: `["EPUB", "CBZ", "CBR", "PDF"]`.
- Add `DownloadActivity.preparing(format:)` while repacking `.cbr` off `@MainActor` so large archives never block the UI.

### 4. Reader Model & Progress (`ReaderModel.swift`, `KoboPosition.swift`)
- Detect comics via `publication.conforms(to: .divina)` or format `CBZ`/`CBR`.
- **Page labels & TOC:** When a comic has no explicit TOC, label reading-order entries `"Page 1"`, `"Page 2"`, … (noting `Cover` / `Story Start` from `ComicInfo.xml` when present), and show `"Page X of Y · Z%"` in the bottom bar (with live page preview while scrubbing).
- **Finished status:** `PerResourcePositionsService` reports the last page of an *N*-page comic as `totalProgression = (N-1)/N, progression = 0`, which misses the reflowable threshold (`>= 0.995` / `>= 0.98`). Mark `isLastResource` as `.finished` for fixed-page comics and report `100%` on the final page.
- **Kobo position sync:** Works by book UUID + percentage fallback; `KoboSpanBridge` JS remains gated on `isKEPUB`.

### 5. Comic Preferences & UI (`ReaderPreferences.swift`, `ReaderScreen.swift`)
- Global comic preferences stored in `ReaderPreferences` (backwards-compatible `Codable`):
  - **Fit:** Fit Page (`.page`) vs Fit Width (`.width`)
  - **Continuous Vertical Scroll:** off/on (`scroll`)
  - **Spreads (iPad / landscape):** Auto / Single Page / Two Pages + Cover Alone (`spread`, `offsetFirstPage`)
  - **Background:** Black (default) / Auto / Dark / Light (always `imageFilter: nil` so artwork is never inverted)
- **Per-book Reading Direction** stored per `bookID` in `UserDefaults`:
  - Auto (respects `ComicInfo.xml` manga RTL) / Left to Right / Right to Left (Manga), so mixed Western comic + manga libraries work cleanly.
- Dedicated `ComicSettingsSheet` shown from the reader menu when reading a comic (in place of reflowable typography controls).

## Verification Plan
- Unit tests (`AppTests/ComicReaderTests.swift`, `AppTests/ReadingTests.swift`, `AppTests/AcknowledgementsTests.swift`):
  - Stored ZIP writer + Readium `ImageParser` + `ComicInfo.xml` round-trip.
  - Real RAR4 archive extraction via `UnrarKit` → stored `.cbz` → Readium open.
  - Misnamed ZIP-in-`.cbr` fast path, path-traversal/dotfile sanitization, empty archive failure.
  - Format ordering, file naming, last-page finished status, comic preferences + per-book direction persistence, end-to-end `ReaderModel` open.
- `make test`, `make test-optimized` (`-O`), and live iOS Simulator visual check.
