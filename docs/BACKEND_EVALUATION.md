# Backend evaluation: servers that are not Calibre-Web derivatives

Research date: 2026-12-30. Question: should Colophon support other self-hosted book servers?

**Basis.** Everything comes from reading source, docs and API specs at the commits below, plus GitHub and App Store data from the same day. **Nothing was run against a live server.** "Present" means the route exists in source, not that it was seen working. Points marked *(inferred)* are conclusions from code, not documented behaviour. CWA 4.x/5.x, NextGen, stock Calibre-Web and Bookbag are covered elsewhere.

## Recommendation

| Rank | Server | Verdict | Why |
|---|---|---|---|
| 1 | calibre Content Server | **Support**, after the Calibre-Web family, if users ask for it | Same data model as ours, cheapest real backend, single-field writes. No App Store listing checked advertises metadata editing |
| 2 | Grimmory | **Maybe**; review again when its API settles | Best product fit among the non-calibre servers and no official iOS app found, but a full second backend on a fast-moving API |
| 3 | BookOrbit | **No for now** | Technically the best fit, but it has an official native iOS app and says its API is not a stable public surface |
| 4 | Komga | **No** | Best-documented API, but series-first and comic-centred, no file upload, and KMReader already edits metadata |
| 5 | Kavita | **No** | Series/volume/chapter model, no book upload, many iOS readers |
| 6 | Audiobookshelf | **No** | Audiobook product; ebooks are secondary; crowded iOS field |
| – | Generic OPDS | **No** | Read-only catalogue: none of the editing that defines Colophon |

Do not start the abstraction for its own sake. Build it with the first backend that is actually approved.

## Projects at a glance

| Server | Stars | Latest release | Cadence | Licence | Source read |
|---|---|---|---|---|---|
| [BookOrbit][bo] | 9,223 | v3.14.0, 2026-12-27 | 12 releases since 7 Oct | AGPL-3.0 with [additional terms][bo-terms] | `1f971ec` |
| [Grimmory][gr] | 5,142 | v3.7.0, 2026-12-20 | 12 since 19 Jun, uneven | AGPL-3.0 | `3869e25` (develop) |
| [Kavita][ka] | 12,428 | v0.9.2, 2026-12-17 | Every few months, plus hotfixes | GPL-3.0 | `7acdd6b` (develop) |
| [Komga][ko] | 6,972 | 1.30.3, 2026-12-08 | 12 since 12 Aug | MIT | `83356fe` |
| [Audiobookshelf][ab] | 15,519 | v3.0.1, 2026-12-22 | About monthly; 3.0.0 is ten days old | GPL-3.0 | `c4ad87d` |
| [calibre][ca] | 26,914 (whole app) | 9.21.0, 2026-12-18 | Every 1 to 4 weeks | GPL-3.0 | `f79ee0e` |

**BookLore** (`booklore-app/booklore`, 1,442 stars): in maintenance mode. Last release v2.4.0 on 2026-09-19. [Its README][bl] names **BookOrbit** as the official successor. Grimmory is the community fork. BookLore is not a target.

A client that only calls an HTTP API does not normally take on the server's GPL/AGPL licence, but do not copy code or bundled specs from those projects.

## What Colophon assumes today

| Assumption | Where | Effect on another backend |
|---|---|---|
| Integer book id everywhere, plus a unique `uuid` | `BookInput`, `Schema.swift` | Fine for calibre. BookOrbit, Grimmory and Kavita have integer ids but no book uuid was seen in the types read. Komga and Audiobookshelf use string ids |
| One library per server | No library id in `BookInput` | Every candidate has several libraries. Ids are unique only per library on calibre |
| A book is one record with several formats | `FormatInput` | Holds for calibre, BookOrbit and Grimmory; not for Kavita or Komga |
| Listing pages, then an OPDS pass and a details pass | `LibraryRemote` | CWA-shaped; others return most of this in one call |
| Edits are CWA fields and a full HTML form | `EditingRemote`, `BookEditForm`, `FullFormProtector` | The largest coupling; no other server has this form |
| Custom columns keyed `custom_column_N` | store, editor | calibre uses `#label`; BookOrbit has typed custom fields; the rest have none seen |
| Read and archived flags | `BookInput` | Others have richer statuses; "archived" has no direct match |
| Progress as Kobo positions | `KoboReadingState` | calibre, BookOrbit and Grimmory use EPUB CFI and percentages |

`CWAClient` is imported by 60 app files. The store does not import it, which is the useful existing seam.

## Coverage matrix

✅ present · ◐ partial · ❌ absent. Evidence is in the notes for each server.

| Operation | calibre | Grimmory | BookOrbit | Komga | Kavita | Audiobookshelf |
|---|---|---|---|---|---|---|
| Sign-in | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Full sync | ✅ | ✅ | ✅ | ✅ | ◐ per series | ✅ |
| Incremental sync | ✅ | ◐ no change time exposed | ✅ | ◐ | ◐ | ◐ |
| Covers | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Download | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Single-field edit | ✅ | ◐ | ✅ | ✅ | ◐ whole-object update | ✅ |
| Full metadata edit | ✅ | ✅ | ✅ | ◐ split book/series | ◐ split chapter/series | ✅ |
| Shelves | ❌ | ✅ | ✅ | ◐ read lists | ◐ reading lists | ◐ collections |
| Read state | ❌ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Reading progress | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Upload a new book | ✅ | ✅ | ✅ | ❌ | ❌ | ✅ |
| Metadata providers | ◐ needs 9.19+ | ✅ | ✅ | ❌ | ◐ series matching | ✅ |
| Send to e-reader | ❌ | ✅ | ✅ | ❌ | ✅ | ✅ |
| Admin tasks | ◐ | ✅ | ✅ | ✅ | ✅ | ✅ |

## calibre Content Server

- **API.** JSON over HTTP, used by calibre's own web UI and `calibredb`. No OpenAPI, no version prefix, and no third-party support promise found in the [server manual][ca-man]. `/cdb/cmd` checks a per-command version and is meant for a matching `calibredb`; avoid it where a plain route exists.
- **Auth.** User accounts with HTTP Basic or Digest. `auto` picks [Digest without TLS, Basic with it][ca-opts]. No tokens, API keys or OIDC; a trusted proxy can pass `Remote-User`. Failed-login bans are optional and off by default. **Without accounts the server is read-only** unless local or trusted-IP writes are turned on.

| Operation | Evidence |
|---|---|
| Sync | [`/ajax/search`][ca-ajax] returns ids with paging and sort; `/ajax/books?ids=` returns metadata in batches; `/ajax/library-info` lists libraries |
| Covers, download | [`/get/{what}/{book_id}/{library_id}`][ca-content]: `cover`, `thumb?sz=WxH`, or a format |
| Edits, cover, formats | [`POST /cdb/set-fields/{book_id}`][ca-cdb] takes only the changed fields, including custom columns, and returns the updated record; also `/cdb/set-cover` |
| Upload, delete | `POST /cdb/add-book/…` (raw body, reports duplicates), `/cdb/delete-books/…`. Default [body limit 500 MB][ca-opts] |
| Progress | [`/book-get-last-read-position`, `/book-set-last-read-position`][ca-books] (CFI and fraction, signed-in users only). KOReader-style `/kosync` since 9.18.0 |
| Metadata lookup | [`/metadata-download/start`][ca-meta], then poll `status`. Added in [9.19.0][ca-log] |
| Admin | Format conversion jobs in [`convert.py`][ca-conv]. No CWA-style duplicate or ingest tasks found |

- **Mismatches.** No shelves: nearest are virtual libraries (saved searches), tags or a custom column. No per-user read flag: many users keep a custom column, so Colophon would have to ask which one. No archive flag and no email. Users with per-library restrictions cannot use the `/cdb` write routes.
- **Incremental sync.** Search `last_modified:>=…`, fetch those ids, then compare the full id list to find deletions. Overlap by a day, because the search is date-based *(inferred)*.
- **iOS competition.** [Calibre Sync][app-csync] ($4.99, updated this week), [Calibre Companion][app-cc], [Private Library][app-pl], [CaliMob][app-cm]. All browse and download. None of the listings read advertises editing server metadata; the apps themselves were not tested.
- **Effort: M, the smallest real backend.** The record maps almost one to one, there is no scraping, and writes are simple. The cost is Digest auth, library selection, hiding shelves and read state, and contract tests.
- **Main doubt: demand.** People who run Calibre-Web already have Colophon's normal path. This serves people who run only calibre.

## Grimmory

- **API.** REST under `/api/v1`, with [generated OpenAPI that is off by default][gr-readme] (`API_DOCS_ENABLED`). It also has a separate [`/api/v1/app/*` surface][gr-app] for app clients. No stability promise or third-party policy found. Seven deprecated markers in the controllers and mixed `v1`/`v2` names suggest an API still moving.
- **Auth.** Username and password give a JWT (two-hour access token) with refresh; OIDC includes a [mobile callback with PKCE][gr-oidc]. No general API keys found. [Five failed logins per 15 minutes][gr-rate], per IP and per username.

| Operation | Evidence |
|---|---|
| Sync, download | [`BookController`][gr-book]: `/books/page` (cursor), `/books/ids`, `/books/batch` (max 500), `/{id}/download` |
| Covers | [`/api/v1/media/book/{id}/cover`][gr-media] and `/thumbnail` |
| Edits | [`PUT /books/{id}/metadata`][gr-metaedit], with clear flags, field locks and a replace mode. **The default is `REPLACE_ALL`**; a one-field edit needs `REPLACE_WHEN_PROVIDED` *(inferred)* |
| Shelves | [`/api/v1/shelves`][gr-shelf], `POST /books/shelves`, and `/api/magic-shelves` |
| Read state, progress | [`PUT /app/books/{id}/status`][gr-app] (nine states) and `/progress` (EPUB CFI, page, percent) |
| Upload | [`POST /files/upload`][gr-upload] needs a library and path id and returns 204, no book id; `/upload/bookdrop` goes to a review queue |
| Metadata lookup | `POST /books/{id}/metadata/prospective`, a server-sent event stream |
| Send, admin | [`/api/v1/email/book`][gr-email], [`/api/v1/tasks`][gr-task], library scan, `POST /books/duplicates` |

- **Mismatches.** Several libraries; categories, moods and tags instead of tags alone; ISBN-10/13 and fixed provider ids instead of free identifiers; locks; several ratings; no custom columns found.
- **Incremental sync.** The weak point. The database keeps [`metadataUpdatedAt`][gr-entity], but the book responses read do not expose it, and it is not a sort key. Additions come from `addedOn` and deletions from comparing `/ids`; **edits need a full re-read** or an open WebSocket. An upstream request for that field is the first thing to ask for.
- **iOS competition.** No official app found. [Hardback][app-hb] and [Liberotus][app-lib] are new, with 0 to 1 US ratings. Multi-server readers also list it. All are mainly readers; no editing is advertised.
- **Effort: L.** New auth, client, models, multi-library store and editor mapping, tested against a server that changes often.

## BookOrbit

- **API.** REST under `/api/v1`; [OpenAPI when `SWAGGER_ENABLED=true`][bo-keys]. The [README][bo-api] says the API "is not currently a stable public integration surface, and compatibility with third-party clients is not guaranteed". Its [attestation page][bo-att] is warmer ("third-party developers are welcome") but reserves some routes for the official apps. The two statements pull in different directions; plan for the stricter one.
- **Auth.** Sessions with refresh (15-minute access token), OIDC, magic links, and [scoped API keys][bo-keys] with read-only and per-library limits. Login is limited to [five per minute][bo-auth].

| Operation | Evidence |
|---|---|
| Sync, covers, download, edits | [`book.controller.ts`][bo-book]: `POST /books/query` ([max 200 per page][bo-pipe]), `/{id}/cover`, `/files/{fileId}/download`, `PATCH /{id}/metadata` with [optional fields][bo-dto], bulk edits |
| Shelves | [`/collections`][bo-coll] and rule-based `/smart-scopes` |
| Read state, progress | `PATCH /books/{id}/status`, `/books/files/{fileId}/progress`, `/reading-progress` |
| Upload | [`POST /libraries/{id}/upload`][bo-up], plus chunked `/uploads` sessions |
| Providers, send, admin | [`/metadata-fetch`][bo-meta], `/email/send`, `/scanner`, `/book-duplicates`. `/jobs` refuses API keys |

- **Mismatches.** Several libraries; progress per file; genres separate from tags; field locks. It does have [typed custom fields][bo-custom], the closest match to calibre custom columns.
- **Incremental sync.** Good. [`updatedAt`][bo-query] is a sort field and in each row, and metadata edits update it. Page newest-first until the last known time, then compare ids for deletions. Whether read state and progress change it was not established.
- **iOS competition.** Decisive. The [official app][app-bo] (iPhone, iPad, Watch; free with Premium; 1.16.0 on 28 Dec) reads, downloads and uploads. [Apogee][app-ap] is a third-party client.
- **Effort: L**, a little below Grimmory technically because sync and partial edits are cleaner.

## Komga

- **API.** The best contract here: a [committed OpenAPI 3.1 file][ko-api] with deprecations marked. Older routes are being replaced by v2 and v3. Third-party clients are common, such as [KMReader][app-km].
- **Auth.** HTTP Basic, `X-API-Key`, reusable session token, OAuth2/OIDC. No login rate limit found.
- **Coverage.** `POST /books/list`, `/books/{id}/file`, `/thumbnail`, `PATCH /books/{id}/metadata` (admin only; omitted fields stay), `/readlists`, `/read-progress`, `/progression`, scans and task control. [`/books/import`][ko-ctrl] takes a **path on the server**, so a phone cannot upload. No provider search or email routes.
- **Mismatches.** String ids. Publisher, language, genres and age rating belong to the [series, not the book][ko-api]. One file per book.
- **Incremental sync.** Sort by [`lastModified`][ko-dao] and compare ids; live events exist. Metadata has its own `lastModified`, so an edit may not move the book's *(inferred)*.
- **iOS competition.** [KMReader][app-km] (native SwiftUI, open source, **edits metadata and manages libraries**), [Komic][app-ko], [Klibri][app-kl].
- **Effort: L**, mostly for the series model, not for the API.

## Kavita

- **API.** Large [committed OpenAPI file][ka-api] (0.9.2.2), documented for use with keys. Paths are unversioned and the product is pre-1.0.
- **Auth.** `x-api-key` auth keys, JWT login with refresh, OIDC. The strict limiter seen covers [password-reset and invite emails][ka-acc], not login.
- **Coverage.** Series lists, volume and chapter details, `/Image/*-cover`, `/Download/chapter`, `/Chapter/update` and `/Series/metadata`, `/ReadingList`, `/Reader/progress`, [`/Device/send-to`][ka-dev], scans. [`UploadController`][ka-up] handles images only, so **no book upload**. `/Series/match` matches a series, not a book.
- **Mismatches.** The unit is series, volume, chapter, file; a single ebook is a series with one chapter. Metadata is split over two levels, with many contributor roles and locks.
- **Incremental sync.** Series can be sorted by [last modified date][ka-sort], but `SeriesDto` does not return that value; volumes and chapters do. Expect one detail call per changed series.
- **iOS competition.** [Komic][app-ko], [Klibri][app-kl], [Panels][app-pa] and several smaller readers.
- **Effort: L**, the worst fit to our store.

## Audiobookshelf

- **API.** The [OpenAPI file][ab-api] covers only part of the [actual router][ab-router]: for example `/items/*`, `/me/*` and `/upload` are missing. A major version came out ten days ago; its breaking changes were not reviewed.
- **Auth.** Bearer tokens (one-hour access, 30-day refresh), API keys, OIDC with a mobile flow. Default limit is [10 requests per 10 minutes][ab-limit] on login.
- **Coverage.** `/libraries/{id}/items`, `/items/{id}/cover`, `/items/{id}/ebook`, [`PATCH /items/{id}/media`][ab-bookmodel] (changed keys only), `/collections`, `/me/progress`, `/upload` (by library and folder), `/search/books`, `/emails/send-ebook-to-device`, scans and backups.
- **Mismatches.** String ids; authors, narrators, tracks and podcasts are the core. One primary ebook per item.
- **Incremental sync.** Items carry `updatedAt`, but it is [not a sort option][ab-sort]. Sorting by `addedAt` finds new books; edits need a full listing or the socket.
- **iOS competition.** [AudioBooth][app-abth] (889 US ratings), plappa, ShelfPlayer, Absorb, Still and more.
- **Effort: L** for a product Colophon is not.

## Briefly dismissed

| Option | Reason |
|---|---|
| Generic OPDS client | Standard and cheap (**S**) for browse and download, and we already parse some OPDS. No metadata edits, uploads, provider search or admin; feeds vary by server. [Panels][app-pa], Yomu and others cover it |
| [Stump][st] (2,843 stars, MIT) | Its README calls it beta software with possible breaking changes; comics first; it has its own mobile app in the repo |
| Librum (5,321 stars) | The repository describes itself as a client application; last push April 2026. Its server was not read |
| Ubooquity, Storyteller | Seen in alternatives lists only; not evaluated |

## The abstraction Colophon would need

Extend the seam that exists, rather than create a lowest-common-denominator client:

1. **`LibraryBackend` protocol**, replacing `LibraryRemote`: fetch changes since a cursor, fetch ids, cover, download. It returns store inputs (`BookInput`), so each backend hides its own passes.
2. **Small optional protocols** instead of one large one: `MetadataEditing`, `ShelfManaging`, `ReadStateWriting`, `ProgressSyncing`, `Uploading`, `MetadataSearching`, `EReaderSending`. A backend conforms only to what it supports.
3. **Backend-neutral edits**: a set of `(field, new value)` changes. CWA's form handling and `FullFormProtector` stay inside the CWA backend.
4. **A capability set** built from today's `ServerCapabilities`, but with a different default: there `nil` means "behaves like CWA 4.0.8". For another product, unknown must mean **absent**.
5. **Store changes**: a server/library scope on each book, and an optional uuid. String ids would need a local integer key plus a remote id; calibre, Grimmory and BookOrbit avoid that.
6. **Kept from the current design**: read back every write, read-only by default on untested versions, and a contract suite per backend.

**Size.** Steps 1 to 4 are an M on their own, because CWA types reach into 60 app files. calibre needs a library choice at sign-in but could start with one library per profile, which defers most of step 5.

**Would it harm the product focus?**

- **calibre: little.** It is still "manage a calibre library from your phone". Shelves, read state and sending disappear, which existing availability messages can explain.
- **Grimmory or BookOrbit: moderately.** Every editor, filter and attention rule needs a second meaning, and each release needs a second test matrix.
- **Komga, Kavita, Audiobookshelf, OPDS: yes.** They pull the app towards being a general reader or player, where strong apps already exist.

`docs/PLAN.md` §1 lists other servers as out of scope, so any "support" here needs an owner decision first.

## Suggested order

1. Finish the Calibre-Web family. It reuses the current client.
2. Ask users whether they run calibre's own server. If enough do, make a **calibre spike** against a disposable local server: Digest sign-in, sync of a large library, one edit read back, one upload.
3. If it goes ahead, build the abstraction and the calibre backend together.
4. Look at Grimmory again when it exposes a metadata change time and says something about API stability.
5. Reconsider BookOrbit only if it declares a stable third-party API and users want an editing-focused alternative to its own app.

## Not verified

- No route, permission, rate limit or error response was tested. Response sizes and speed on large libraries are unknown, especially calibre's `/ajax/books`.
- **Demand** for any of these among Colophon's likely users is unknown. Stars are a weak proxy, and calibre's count is for the desktop app.
- Grimmory and Kavita were read at `develop`, which can be ahead of the latest release.
- calibre: how a one-day `last_modified` search handles time zones, and whether its CFI positions convert cleanly to Readium's.
- BookOrbit: what "not guaranteed" means in practice, and which routes require attestation (the policy was read, not every route).
- App Store facts come from US listings, not from using the apps. A feature missing from a listing may still exist.

[bo]: https://github.com/bookorbit/bookorbit
[gr]: https://github.com/grimmory-tools/grimmory
[ka]: https://github.com/Kareadita/Kavita
[ko]: https://github.com/gotson/komga
[ab]: https://github.com/audiobookshelf/audiobookshelf
[ca]: https://github.com/kovidgoyal/calibre
[bl]: https://github.com/booklore-app/booklore#readme
[st]: https://github.com/stumpapp/stump
[bo-terms]: https://github.com/bookorbit/bookorbit/blob/1f971ecad8b9b4e841ce426b88fcda68d6dd6149/ADDITIONAL_TERMS.md
[bo-api]: https://github.com/bookorbit/bookorbit/blob/1f971ecad8b9b4e841ce426b88fcda68d6dd6149/README.md
[bo-keys]: https://github.com/bookorbit/bookorbit/blob/1f971ecad8b9b4e841ce426b88fcda68d6dd6149/docs/API_KEYS.md
[bo-att]: https://github.com/bookorbit/bookorbit/blob/1f971ecad8b9b4e841ce426b88fcda68d6dd6149/docs/APP_ATTESTATION.md
[bo-auth]: https://github.com/bookorbit/bookorbit/blob/1f971ecad8b9b4e841ce426b88fcda68d6dd6149/server/src/modules/auth/auth.controller.ts
[bo-book]: https://github.com/bookorbit/bookorbit/blob/1f971ecad8b9b4e841ce426b88fcda68d6dd6149/server/src/modules/book/book.controller.ts
[bo-pipe]: https://github.com/bookorbit/bookorbit/blob/1f971ecad8b9b4e841ce426b88fcda68d6dd6149/server/src/modules/book/pipes/book-query.pipe.ts
[bo-dto]: https://github.com/bookorbit/bookorbit/blob/1f971ecad8b9b4e841ce426b88fcda68d6dd6149/server/src/modules/book/dto/update-book-metadata.dto.ts
[bo-coll]: https://github.com/bookorbit/bookorbit/blob/1f971ecad8b9b4e841ce426b88fcda68d6dd6149/server/src/modules/collection/collection.controller.ts
[bo-up]: https://github.com/bookorbit/bookorbit/blob/1f971ecad8b9b4e841ce426b88fcda68d6dd6149/server/src/modules/upload/upload.controller.ts
[bo-meta]: https://github.com/bookorbit/bookorbit/blob/1f971ecad8b9b4e841ce426b88fcda68d6dd6149/server/src/modules/metadata-fetch/metadata-fetch.controller.ts
[bo-custom]: https://github.com/bookorbit/bookorbit/blob/1f971ecad8b9b4e841ce426b88fcda68d6dd6149/server/src/modules/custom-metadata/custom-metadata.controller.ts
[bo-query]: https://github.com/bookorbit/bookorbit/blob/1f971ecad8b9b4e841ce426b88fcda68d6dd6149/packages/types/src/query.ts
[gr-readme]: https://github.com/grimmory-tools/grimmory/blob/3869e25cea73e11eb0c32732597406a3eeaec850/README.md
[gr-app]: https://github.com/grimmory-tools/grimmory/blob/3869e25cea73e11eb0c32732597406a3eeaec850/backend/src/main/java/org/booklore/app/controller/AppBookController.java
[gr-oidc]: https://github.com/grimmory-tools/grimmory/blob/3869e25cea73e11eb0c32732597406a3eeaec850/backend/src/main/java/org/booklore/controller/OidcAuthController.java
[gr-rate]: https://github.com/grimmory-tools/grimmory/blob/3869e25cea73e11eb0c32732597406a3eeaec850/backend/src/main/java/org/booklore/config/security/service/AuthRateLimitService.java
[gr-book]: https://github.com/grimmory-tools/grimmory/blob/3869e25cea73e11eb0c32732597406a3eeaec850/backend/src/main/java/org/booklore/controller/BookController.java
[gr-media]: https://github.com/grimmory-tools/grimmory/blob/3869e25cea73e11eb0c32732597406a3eeaec850/backend/src/main/java/org/booklore/controller/BookMediaController.java
[gr-metaedit]: https://github.com/grimmory-tools/grimmory/blob/3869e25cea73e11eb0c32732597406a3eeaec850/backend/src/main/java/org/booklore/controller/MetadataController.java
[gr-shelf]: https://github.com/grimmory-tools/grimmory/blob/3869e25cea73e11eb0c32732597406a3eeaec850/backend/src/main/java/org/booklore/controller/ShelfController.java
[gr-upload]: https://github.com/grimmory-tools/grimmory/blob/3869e25cea73e11eb0c32732597406a3eeaec850/backend/src/main/java/org/booklore/controller/FileUploadController.java
[gr-email]: https://github.com/grimmory-tools/grimmory/blob/3869e25cea73e11eb0c32732597406a3eeaec850/backend/src/main/java/org/booklore/controller/SendEmailV2Controller.java
[gr-task]: https://github.com/grimmory-tools/grimmory/blob/3869e25cea73e11eb0c32732597406a3eeaec850/backend/src/main/java/org/booklore/controller/TaskController.java
[gr-entity]: https://github.com/grimmory-tools/grimmory/blob/3869e25cea73e11eb0c32732597406a3eeaec850/backend/src/main/java/org/booklore/model/entity/BookEntity.java
[ko-api]: https://github.com/gotson/komga/blob/83356fe962fa6f238ffd1291a963471cfb823ee9/komga/docs/openapi.json
[ko-ctrl]: https://github.com/gotson/komga/blob/83356fe962fa6f238ffd1291a963471cfb823ee9/komga/src/main/kotlin/org/gotson/komga/interfaces/api/rest/BookController.kt
[ko-dao]: https://github.com/gotson/komga/blob/83356fe962fa6f238ffd1291a963471cfb823ee9/komga/src/main/kotlin/org/gotson/komga/infrastructure/jooq/main/BookDtoDao.kt
[ka-api]: https://github.com/Kareadita/Kavita/blob/7acdd6beb24dac96c775f9f88b48868234e19efe/openapi.json
[ka-acc]: https://github.com/Kareadita/Kavita/blob/7acdd6beb24dac96c775f9f88b48868234e19efe/Kavita.Server/Controllers/AccountController.cs
[ka-dev]: https://github.com/Kareadita/Kavita/blob/7acdd6beb24dac96c775f9f88b48868234e19efe/Kavita.Server/Controllers/DeviceController.cs
[ka-up]: https://github.com/Kareadita/Kavita/blob/7acdd6beb24dac96c775f9f88b48868234e19efe/Kavita.Server/Controllers/UploadController.cs
[ka-sort]: https://github.com/Kareadita/Kavita/blob/7acdd6beb24dac96c775f9f88b48868234e19efe/Kavita.Models/DTOs/Filtering/v2/SortFields/SeriesSortField.cs
[ab-api]: https://github.com/audiobookshelf/audiobookshelf/blob/c4ad87dea88cd9df437b07d5be143210dcf3d2e7/docs/openapi.json
[ab-router]: https://github.com/audiobookshelf/audiobookshelf/blob/c4ad87dea88cd9df437b07d5be143210dcf3d2e7/server/routers/ApiRouter.js
[ab-limit]: https://github.com/audiobookshelf/audiobookshelf/blob/c4ad87dea88cd9df437b07d5be143210dcf3d2e7/server/objects/settings/ServerSettings.js
[ab-bookmodel]: https://github.com/audiobookshelf/audiobookshelf/blob/c4ad87dea88cd9df437b07d5be143210dcf3d2e7/server/models/Book.js
[ab-sort]: https://github.com/audiobookshelf/audiobookshelf/blob/c4ad87dea88cd9df437b07d5be143210dcf3d2e7/server/utils/queries/libraryItemsBookFilters.js
[ca-man]: https://github.com/kovidgoyal/calibre/blob/f79ee0ea45616f4cb9192eb07b5f4e535f6eacb1/manual/server.rst
[ca-opts]: https://github.com/kovidgoyal/calibre/blob/f79ee0ea45616f4cb9192eb07b5f4e535f6eacb1/src/calibre/srv/opts.py
[ca-ajax]: https://github.com/kovidgoyal/calibre/blob/f79ee0ea45616f4cb9192eb07b5f4e535f6eacb1/src/calibre/srv/ajax.py
[ca-content]: https://github.com/kovidgoyal/calibre/blob/f79ee0ea45616f4cb9192eb07b5f4e535f6eacb1/src/calibre/srv/content.py
[ca-cdb]: https://github.com/kovidgoyal/calibre/blob/f79ee0ea45616f4cb9192eb07b5f4e535f6eacb1/src/calibre/srv/cdb.py
[ca-books]: https://github.com/kovidgoyal/calibre/blob/f79ee0ea45616f4cb9192eb07b5f4e535f6eacb1/src/calibre/srv/books.py
[ca-meta]: https://github.com/kovidgoyal/calibre/blob/f79ee0ea45616f4cb9192eb07b5f4e535f6eacb1/src/calibre/srv/metadata_download.py
[ca-conv]: https://github.com/kovidgoyal/calibre/blob/f79ee0ea45616f4cb9192eb07b5f4e535f6eacb1/src/calibre/srv/convert.py
[ca-log]: https://github.com/kovidgoyal/calibre/blob/f79ee0ea45616f4cb9192eb07b5f4e535f6eacb1/Changelog.txt
[app-csync]: https://apps.apple.com/us/app/id1609138078
[app-cc]: https://apps.apple.com/us/app/id1171161691
[app-pl]: https://apps.apple.com/us/app/id1672757489
[app-cm]: https://apps.apple.com/us/app/id6785799771
[app-hb]: https://apps.apple.com/us/app/id6843471180
[app-lib]: https://apps.apple.com/us/app/id6770644270
[app-bo]: https://apps.apple.com/us/app/id6811807346
[app-ap]: https://apps.apple.com/us/app/id6779567734
[app-km]: https://apps.apple.com/us/app/id6755198424
[app-ko]: https://apps.apple.com/us/app/id6744676973
[app-kl]: https://apps.apple.com/us/app/id6768134637
[app-pa]: https://apps.apple.com/us/app/id1236567663
[app-abth]: https://apps.apple.com/us/app/id6753017503
