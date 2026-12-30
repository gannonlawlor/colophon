# CWA v4.0.8 API notes

Measured against the local test server (`docs/TEST_SERVER.md`) on 2026-12-08/09 with `spike/run_spike.py`. Every statement here was observed live unless marked **(source)** (read in the CWA source, not exercised) or **(unverified)**. Recorded responses are in `Fixtures/cwa-4.0.8/<section>/`; each section's `summary.json` holds the exact status codes and bodies behind these notes.

Conventions below: "session" means the `session` + `remember_token` cookies from a form login; "CSRF" means the `X-CSRFToken` header; "Basic" means HTTP Basic auth with the same username and password. "Flash" means a message the server renders into the next HTML page as `<div id="flash_<category>">…</div>` (categories `success`, `info`, `warning`, `danger`).

## 1. Cross-cutting behaviour

### 1.1 Logged-out and error responses

| Situation | Response |
|---|---|
| No or expired session, any route (JSON or HTML, GET or POST with a valid CSRF token) | `302`, `Location: /login?next=<url-encoded path>`, small HTML body. Never JSON. Detect by status 302 + Location path `/login`, not by content type. |
| POST without a CSRF token, or with an invalid or other session's token | `400`, generic HTML error page ("Bad Request"). The CSRF check runs before the login check, so a logged-out POST without a token also gets 400. |
| Missing role | `403` HTML error page for most routes; some JSON routes return a JSON error with 200 (noted per route). |
| Unexpected server exception | `500` HTML error page. Several routes return 500 for bad input (noted per route). |
| OPDS or `/ajax/book` without credentials | `401` with `WWW-Authenticate: Basic`. |
| Unknown route | `404` HTML. |

The client should treat "HTML where JSON was expected" as an error too.

Cookie names are `session` and `remember_token` by default, but the server's `COOKIE_PREFIX` environment variable prefixes both **(source)**. Use the cookie store; do not hardcode names.

### 1.2 Server identity

- `GET /health`: no auth. `200 {"status": "ok", "uptime": 206.47, "version": "CWA/v4.0.8"}`. Use this for the "supported server version" check before login.
- `GET /package-versions` (admin): HTML table of component versions. Not needed.

### 1.3 Performance

With 3,034 books: `/ajax/listbooks` costs about 0.5 ms per row (limit 100: 0.06 s/77 KB; 1000: 0.53 s/770 KB; all 3034: 1.55 s/2.3 MB). A full sync in pages of 500 took 1.61 s. One OPDS page of 60 entries: 0.09 s. `/ajax/book/<uuid>`: about 50 ms each, almost all of it password hashing for Basic auth. `/metadata/search`: about 16 s.

## 2. Authentication

### 2.1 Login

1. `GET /login` → 200 HTML. Sets a `session` cookie. Contains the CSRF token in `<input name="csrf_token" value="…">` (twice). Form fields: `next`, `csrf_token`, `username`, `password`, `remember_me` (checkbox, value `on`).
2. `POST /login`, form-encoded, with `csrf_token` (field or header), `username`, `password`, `remember_me=on`, `next=/`.

| Result | Response |
|---|---|
| Success | `302`, `Location: /` (or `next`). Sets `remember_token` (365 days, HttpOnly, SameSite=Strict) and a new `session` (31 days, HttpOnly, SameSite=Lax). |
| Wrong username or password | `200` HTML, flash `danger`: "Wrong Username or Password" |
| No CSRF token | `400` HTML |
| Rate limited (4th attempt in a minute for that username) | `200` HTML, flash "Please wait one minute before next login". Headers `X-RateLimit-Limit`, `X-RateLimit-Remaining`, `X-RateLimit-Reset`, `Retry-After: 60`. |

Rate limit: 3 per minute and 40 per day per username (the per-minute limit was observed; the daily limit is **(source)** and was not exhausted). A successful login clears the counters **(source)**. The limiter is on by default.

After login, fetch a CSRF token for API calls from any HTML page: `GET /me` and read `input[name=csrf_token]`. The token in the login page also works for the same session.

### 2.2 Session lifetime and protection

- The `session` cookie is a Flask signed cookie (not encrypted) holding `_user_id`, `_id`, `_fresh`, `csrf_token` and others; server-side sessions are also recorded in the `User_Sessions` table.
- **Remember-me works**: a request carrying only `remember_token` gets 200 and a fresh `session` cookie. So a client that keeps both cookies stays logged in for up to a year without re-entering credentials.
- **Session protection is "strong" by default** (admin setting "Session protection", `config_session=1`). The session is bound to a hash of client IP and User-Agent. When either changes:
  - the request gets `302 /login?next=…`, and
  - the response deletes `remember_token` (`Max-Age=0`).
  - Recovery needs a full login (one rate-limited attempt).
  - Observed for a changed User-Agent and for a changed IP (simulated with `X-Forwarded-For`; the server trusts one proxy hop via ProxyFix).
- Consequences for the app: send one fixed User-Agent on every request (including cover loads and background uploads), and expect a re-login whenever the phone's public IP changes (Wi-Fi to cellular) unless the server is reached through a stable address (Tailscale) or the admin sets session protection to "basic". See STATUS.md open questions.
- **Correction (Phase 7, verified live by `test-server/session_drop_check.py`, part of `make test-contract`):** the drop above applies to a session signed in **without** "remember me". CWA's login manager (`cps/cw_login`) treats a permanent session like "basic" even in strong mode: the identifier mismatch only marks the session non-fresh. A session signed in **with** `remember_me=on` (what Colophon sends) keeps working from a changed User-Agent, and from the original one afterwards. Without remember-me, a write from the changed client is answered `302 /login?next=…` (the view never runs, so the write did not happen) and the session is gone for the original client too. A session can still end for other reasons (expiry after 31 days of the `session` cookie with the remember cookie rejected, logout elsewhere, the `User_Sessions` row removed, a server whose secret key changed), so the app keeps the A6 handling below.

### 2.2.1 How the client handles a session that ended (Phase 7, A6)

- Detection on every route: a `302` to `/login` (any prefix), or the login page where JSON or a page was expected (`ResponseClassifier`, §1.1). Background uploads see the `302` themselves (redirects are not followed).
- Exactly one silent login per loss, shared by every request that found the session gone (`CWASession.loginTask`, `loginGeneration`); only with a stored password; inside the local guard (2/min, 30/day; the server allows 3 and 40). A rejected password stops silent logins until the user signs in; a rate limit makes the others fail fast until it passes.
- Reads (GET, and the POSTs that only read: `/metadata/search`, `/metadata/provider/<id>` searches, `/duplicates/preview-resolution`; `HTTPRequest.replaysAfterRelogin`) are sent again once.
- Writes are **not** sent again, also when the stale CSRF token was the visible symptom: `CWAError.sessionRenewed`. The book editor stops and lets its fresh re-read decide each field; read/archived toggles re-read and report; a bulk job reports that book and continues; an upload is reported as not sent with Retry available (the staged file is kept).
- Each login is recorded with its kind (explicit or silent) in the persisted guard; Settings → Sign-In shows the logins left this minute and today and the silent renewals of the last 24 hours, and from 3 renewals a day suggests "Session protection: basic".

### 2.3 Logout

`GET /logout` (a GET, not a POST) → 302 to `/login`.

### 2.4 Basic auth

OPDS routes and `/ajax/book/<uuid>` accept Basic auth with the account's password. Basic auth does not create a session and is not rate limited like `/login` **(source)**, but every request costs a password hash (about 50 ms). Other routes ignore Basic auth.

### 2.5 Sign-in without a password (Phase 7, B3; verified live)

- **Reverse-proxy header login** (admin: "Allow Reverse Proxy Authentication", `config_allow_reverse_proxy_header_login` with `config_reverse_proxy_login_header_name`; off on the test server and on the owner's): a request carrying the header with an existing account name is signed in as that account, on pages and on the Basic routes (OPDS) **without** an `Authorization` header. Without the header, or naming no account, the request is treated as logged out (`302 /login`). `test-server/header_login.py check` (part of `make test-contract`) switches it on, checks this and restores it.
- **Session cookies are not accepted on the Basic routes** (`requires_basic_auth_if_no_ano`): a client signed in only with cookies (a web page in a browser) cannot read OPDS or `/ajax/book/<uuid>`. The same data comes from HTML (session auth): shelves from the layout's sidebar (`a[href=/shelf/<id>]` "Name (Public) (n)", `a[href=/magicshelf/<id>]` "📖 Name (n)"), shelf members from `/shelf/<id>` (`a[href=/book/<id>]`, repeated per book), and per book from `/book/<id>` (`detail.html`): `.formats a[href*=/download/<id>/<fmt>/]` with "EPUB (1.4 KiB)" (download role only; sizes rounded by the page), `#detail-rating` `value` in stars, `[data-uuid]`, `[data-tag]`. The page has no machine-readable publication date or last-modified time. A contract test compares these with the feeds.
- **The signed-in account** is named on every layout page in `#top_user` (`<span class="hidden-sm">name</span>`); `/me` is the cheapest page to read it from.
- **Strong session protection and a browser sign-in**: the session is tied to the User-Agent (and IP). Cookies obtained in a web view are accepted from the app only when the web view sent the app's own User-Agent; CWA's login form checks "Remember Me" by default, which also makes the session survive later network changes (§2.2).
- **A gateway's sign-in** (forward auth) shows up as a `302` to another host on any path, `/health` included. The client treats it as a lost session (`ResponseClassifier`), and the address test as "sent to a sign-in page".

## 3. CSRF

Flask-WTF `CSRFProtect`, on every POST except `/cwa-library-refresh`.

| Body type | Accepted token locations |
|---|---|
| Form-encoded or multipart | `X-CSRFToken` header, `X-CSRF-Token` header, or `csrf_token` field |
| JSON | header only. A `csrf_token` key inside the JSON body is ignored (400). |

Recommendation: always send the `X-CSRFToken` header.

The token is bound to the session and reusable for many requests. It expires after 3600 s by default (`WTF_CSRF_TIME_LIMIT`) **(source; unverified live)**. On a 400 from a POST, fetch a new token from `/me` once and retry once.

## 4. Reading the library

### 4.1 `GET /ajax/listbooks`

Login only (no role). Query: `offset`, `limit`, `sort`, `order` (`asc`/`desc`), `search`. Response JSON `{"totalNotFiltered": int, "total": int, "rows": [...]}`; `total` is the filtered count.

Paging: any `limit ≥ 1` works and there is no server cap (a limit of 100000 returned every row). `limit=0` → 500. A negative offset is treated as 0. An offset past the end returns `rows: []`. Recommended page size: 500.

Row fields (types as observed):

| Field | Type | Meaning / caveat |
|---|---|---|
| `id` | int | calibre book id |
| `uuid` | str | calibre uuid |
| `title`, `sort` | str | title and title sort |
| `authors` | str | names joined with `" & "`; a comma inside a name arrives as `|` (see "Author names with a comma" below) |
| `author_sort` | str | calibre author sort |
| `series` | str | series name, `""` if none |
| `series_index` | float | **1.0 even when the book has no series** |
| `tags` | str | names joined with `","`, no space. A tag containing a comma cannot be split correctly. |
| `publishers` | str | joined with `","` |
| `languages` | str | display names in the server's locale ("English", "French"), joined with `","` |
| `comments` | str | description, sanitised HTML, `""` if none |
| `has_cover` | int | 0/1 |
| `isbn` | str | calibre's `books.isbn` column, usually `""`; **not** the `isbn` identifier |
| `atom_timestamp` | str | **date added**, ISO 8601 with offset (`2026-12-09T01:51:12+00:00`). The only date in the row. |
| `path` | str | relative folder in the library |
| `data` | str | **file base names** of the book's formats joined with `","` (e.g. `"Pride and Prejudice - Jane Austen,Pride and Prejudice - Jane Austen"`). No format names, no sizes. Unusable for formats beyond "number of files". |
| `is_archived`, `read_status` | bool | per requesting user |
| `custom_column_<N>` | str | one per custom column; multi-value columns joined with `","` |
| `custom_extra_fill` | list | `[{"name": "<column label>", "value": <typed value>}]`: the same custom columns, typed (int as int) |
| `timestamp`, `pubdate`, `last_modified`, `ratings`, `identifiers`, `registry`, `DEFAULT_PUBDATE` | str | **always `""`** |

So listbooks lacks **publication date, rating, identifiers, formats, file sizes and last-modified**. See 4.3 for where to get them.

Sorting (`sort` + `order`):

| `sort` value | Behaviour |
|---|---|
| none | date added, newest first (default) |
| `authors`, `author_sort`, `series`, `tags`, `publishers`, `languages`, `state` (read state) | work, honour `order`, no duplicated rows |
| `title`, `sort`, `authors_sort`, `series_index` with an `order` | **return 0 rows** (server bug) |
| `id`, `timestamp`, `pubdate`, `rating`, anything else | ignored: default order, `order` ignored |

The app sorts locally, so it should not send `sort` at all.

**Author names with a comma** (Phase 7, from the source and live): calibre separates authors with `&` and stores a comma inside a name as `|` ("Martin Luther King| Jr."). The stored form is what `/ajax/listbooks` `authors`, OPDS `<author><name>`, the OPDS author feeds and the author list's `data-name` send. The display form (with `,`) is what the HTML pages, the edit form's `authors` input, `/ajax/book` `authors[]`, `author_sort`, and `/get_authors_json` send. Every edit route (single field, full form, bulk, upload) splits on `&` and turns `,` into `|`, so the app always sends commas and maps `|` back to `,` when parsing (`ListSplitting.authorName`). A name can never contain a real `|`, so the mapping is lossless. The author sort for a name that already contains a comma is the name itself. The book folder uses the first author with the comma (`Du Bois, W. E. B_/…`). Book ids after many upload/delete cycles are not dense: the two seeded comma-author books are 6079 and 6080.

Search (`search=`): case-insensitive substring over title, authors, series and tags (a tag with a comma matched). Not over ISBN, identifiers, publisher or description. A non-ASCII query (`ñ`) returned every book. Do server-side search only as a fallback.

### 4.2 Autocomplete

`GET /get_authors_json?q=`, `/get_tags_json?q=`, `/get_series_json?q=`, `/get_publishers_json?q=`, `/get_languages_json?q=`. Login only. Body is a JSON array `[{"name": "…"}]` served as `text/html`. Matching is case-insensitive substring. **Authors, tags, series and publishers return every match (no limit of 5)**; only languages is capped at 5 and returns locale names. The local index makes these unnecessary.

### 4.3 Per-book data that listbooks does not carry

| Need | Source | Notes |
|---|---|---|
| Formats, file sizes, pubdate, rating, last_modified | `GET /ajax/book/<uuid>` with **Basic auth** | A session cookie gets 401. JSON: `title`, `authors[]`, `author_sort`, `title_sort`, `uuid`, `application_id` (= book id), `pubdate` (`"1813-01-28 00:00:00"`), `timestamp`, `last_modified`, `rating` (**string** `"8.0"` on a 0–10 scale when set, float `0.0` when not), `tags[]`, `publishers[]`, `languages[]` (ISO 639-2 codes, `"eng"`), `comments`, `series` (**always null**), `series_index` (null when no series), `formats[]` (upper case), `format_metadata{FMT: {mtime, size, path}}`, `main_format{fmt: url}`, `other_formats{fmt: url}`, `cover`, `thumbnail`. No identifiers. The uuid is matched with SQL LIKE, so a prefix matches; an unknown uuid returns 200 with an empty body. |
| Formats, sizes, pubdate in bulk | OPDS feeds (`/opds/new?offset=N`, 60 per page) | Each `<entry>` has `published` (pubdate), `updated`, `<category>` per tag and per custom-column value, a plain-text `summary`, and one acquisition link per format with `type`, `length` (bytes) and `mtime`. No series, rating or identifiers. Archived books are omitted. |
| Identifiers | Edit form `GET /admin/book/<id>` (edit role) or detail page `GET /book/<id>` | Form: pairs `identifier-type-<rowid>` / `identifier-val-<rowid>`, all types. Detail page: links only for types it knows (`goodreads`, `isbn` → worldcat, `amazon`, `google`…); others such as `uri` are not shown. |
| Shelves a book is on | not available per book | Build from shelf contents (section 8). |

**File sizes are stale.** CWA's metadata enforcer rewrites the EPUB after every metadata edit, but calibre's recorded size is not updated: a downloaded EPUB was 1,588,167 bytes while OPDS and `/ajax/book` reported 608,641. Show sizes as approximate or omit them.

### 4.4 Covers

`GET /cover/<id>/<res>` (session). `<res>`: `sm`, `md`, `lg`, `og`. Any other value (or none) returns the original.

- Thumbnails are generated on demand. The first request for a size may return the original JPEG; later requests return WebP: `sm` 162×255, `md` 324×510, `lg` 445×700 (never larger than the original). `og` is the original JPEG.
- Headers: `Cache-Control: no-cache`, plus `ETag` and `Last-Modified`. Use conditional requests; key the cache by id + `has_cover` + date the app last edited the cover.
- Book without a cover, or nonexistent id: **200 with the generic SVG placeholder** (`image/svg+xml`), not 404. Check `has_cover` before requesting.
- Logged out: 302 to `/login`.
- `/opds/cover/<id>`, `/opds/cover_240_240/<id>`, `/opds/cover_90_90/<id>` (Basic) all returned the `md` WebP.

### 4.5 Downloads

- `GET /download/<id>/<format>` (session, download role). **Format must be lower case** (`epub`); upper case → 404. An optional trailing file name is accepted (`/download/2/epub/2.epub`, which the web UI uses). Sends `Content-Disposition` with the file name; supports `Range` (206 Partial Content).
- `GET /opds/download/<id>/<format>/` (Basic): same file.

### 4.6 Custom columns

- Definitions: from the edit form (`custom_column_<N>` controls; label from `<label for="custom_column_N">`; enum → `<select>`, int/float → `<input type="number">`, text/multiple → text input with values joined by `", "`). The `/table` page lists columns as `data-field` attributes.
- Enum values: `GET /ajax/getcustomenum/<N>` → `[{"value": "", "text": ""}, {"value": "Happy", "text": "Happy"}, …]`. Non-enum columns → 500.
- Values per book: `custom_column_<N>` (string) and `custom_extra_fill` (typed) in listbooks.
- Write: `/ajax/editbooks/custom_column_<N>` (5.1). **No validation**: an invalid enum value, a non-integer for an int column, even a nonexistent column number all return `success: true`. Validate in the app.

## 5. Editing books

All need the edit role; a user without it gets 403 HTML. Each successful edit also makes CWA rewrite the book's EPUB (metadata enforcer), which changes the file size and modification time.

### 5.1 `POST /ajax/editbooks/<field>` (single field)

Form-encoded: `pk=<book id>`, `value=<new value>`, plus CSRF header. Response JSON `{"success": true, "newValue": <value as stored>}` or `{"success": false, "msg": "…"}`.

| `field` | `value` | Observed behaviour |
|---|---|---|
| `title` | text | Empty → "Unknown". Unchanged value → **200 with an empty body** (not JSON). Extra form field `checkT=false` keeps the existing title sort; default recomputes it. |
| `sort` | text | title sort |
| `authors` | names joined with `" & "` | Empty → "Unknown". `checkA=true` recomputes author sort; otherwise kept. |
| `author_sort` | text | |
| `series` | name or `""` | |
| `series_index` | number | Invalid ("abc") or negative → `success: true` but **unchanged**. Check `newValue`. |
| `tags`, `publishers` | joined with `","` | Replaces the whole list. |
| `languages` | **display names** joined with `","` (`"French, English"`) | ISO codes and unknown names are rejected: `{success: false, msg: "Invalid languages in request: fr"}` (the name is echoed lower-cased, e.g. "klingonese"). |
| `comments` | HTML | **Never use it for a book with no description.** It returns 500 (IndexError at `book.comments[0]`) *before the commit*: the new row stays pending in the server's shared database session and is not on disk. The edit form shows it and listings may or may not; the next write through the web app commits it; a restart loses it. A second attempt on the same book adds a second pending row, the next flush fails with `UNIQUE constraint failed: comments.book`, and every request then answers 500 (`PendingRollbackError`) until the container restarts. Use the full form for a first description (it commits). With an existing description (even an empty one left by clearing it) the route works. Corrected 2026-12-09; the earlier note said the value was saved. |
| `rating` | stars 0–5, halves allowed (`3.5`) | Stored ×2. Above 5 → `{success: false, msg: "Database error: CHECK constraint failed…"}`. Non-numeric → 500. |
| `is_archived` | `True` | **Any value other than `True` toggles**, so `False` flips the state instead of clearing it. 200, empty body. |
| `read_status` | `True` / `False` | **`False` on a book with no read record marks it read.** 200, empty body. |
| `custom_column_<N>` | per type | no validation (4.6) |
| anything else | | 400 "Parameter not found" |

Missing or nonexistent `pk` → 500.

**Names are matched case-insensitively** (Phase 3, from the source): saving an author, series, tag or publisher whose name differs from an existing one only by case (SQL `LIKE`) reuses and **renames the existing entry for every book** ("jazz age" renames "Jazz Age"). The app refuses such values and offers the existing spelling.

The client treats a plain-text HTTP 400 answer to a write the same as `{success: false}`: a rejection with the body as the message.

**Setting read/archive state explicitly is not reliable on any route.** In the source, "archive = false" means "toggle" (`state if state else not current`), and a read change on a book with no read record always creates it as *read*, whatever value was sent. The bulk routes (5.6) share these helpers. Safe pattern for every read/archive change: re-read the book's current `read_status`/`is_archived` (a fresh listbooks row) and send a change only when it differs from the desired state; then "set true" and "set false" both behave. If the admin maps read state to a custom column (`config_read_column`) a different code path applies **(source; unverified)**.

### 5.2 `POST /admin/book/<id>` (full form)

`GET /admin/book/<id>` (edit role; others 403) returns the form `id="book_edit_frm"`. Fields:

`csrf_token`, `title`, `authors` (joined with `" & "`), `tags` (`", "`), `series`, `series_index`, `pubdate` (`YYYY-MM-DD`), `publisher`, `languages` (display names), `rating` (whole stars only), `comments` (textarea, HTML), `identifier-type-<k>` / `identifier-val-<k>` pairs, `cover_url`, `btn-upload-cover` (file), `custom_column_<N>`, `detail_view` (checkbox).

The same page also has `form-upload-format` (`book_id`, `btn-upload-format`; see 7) and `book_convert_frm` (`book_format_from`, `book_format_to`; posts to `/admin/book/convert/<id>`, not exercised).

POST as multipart with every field from the GET. Response: with `detail_view=on`, 302 to `/book/<id>`; without it, 200 HTML with flash `success`: "Metadata successfully updated" or a `danger` flash. Check the flash, not the status.

**Round-trip hazards** (a GET followed by an unchanged POST):

- Unchanged: title, authors, series, publisher, languages, identifiers, description on the tested books.
- **Tags containing commas are split** ("Holmes, Sherlock" becomes two tags).
- **Author sort is recomputed** ("Wells, H. G. (Herbert George)" became "Wells, H. G.").
- **Half-star ratings are truncated** (3.5 → 3).
- Pubdate loses its time-zone suffix (same date): `metadata.db` stores `2004-10-02 00:00:00+00:00` as `2004-10-02 00:00:00.000000` afterwards. No route shows the difference.

**Omitted fields are not "unchanged":**

| Omitted | Effect |
|---|---|
| `pubdate` | reset to `0101-01-01` (calibre's "undefined") |
| `comments` | description becomes the literal text `None` |
| `authors` | 302 and **nothing saved** |
| `tags`, `series`, `publisher`, `languages` | unchanged |

Other behaviour: a malformed `pubdate` → flash "time data … does not match format '%Y-%m-%d'". Identifier rows: a new pair can use any key suffix; omitting a pair deletes that identifier; types are case-insensitive and a duplicate type overwrites with the warning flash "Identifiers are not Case Sensitive, Overwriting Old Identifier".

The app's protector accepts the form's `rating` either truncated to whole stars (4.0.8's template) or exact (`3.5`, a server that fixed the template), and always sends the true rating from `/ajax/book`; before 2026-12-10 a form showing `3.5` was refused as a mismatch. Tags with commas stay refused on every server: the form's comma-joined text cannot say whether a comma separates tags.

Use the full form only for pubdate, identifiers, description on a book without one, and covers, and always send back every field from a fresh GET. Re-send the half-star rating through 5.1 afterwards if it had one; avoid the full form for books with comma tags.

### 5.3 Covers

| Method | Result |
|---|---|
| `btn-upload-cover` file in the full form | 302, `has_cover` 1. Types jpg/jpeg/png/webp/bmp; anything else → flash "Only jpg/jpeg/png/webp/bmp files are supported as coverfile". |
| `cover_url=<public http(s) URL>` | server downloads it |
| `cover_url` pointing at localhost or a private address | flash "You are not allowed to access localhost or the local network for cover uploads" |
| unresolvable URL | flash "Error Downloading Cover" |
| `cover_url` ending in `/static/generic_cover.svg` | cover removed, `has_cover` 0 (undocumented trick) |

Verified in Phase 3: an uploaded JPEG is stored byte for byte (`/cover/<id>/og` returns the same bytes), and every cover change sets the book's `last_modified` (the value in `/ajax/book`), which is what the app's cover cache keys on. The upload goes through the full form, so all of §5.2's round-trip hazards apply to a cover change too.

### 5.4 Description HTML sanitising

The server sanitises `comments` on save:

- Kept: `p`, `b`, `i`, `h2`, `ul`/`li`, `blockquote`, `span` (with `style` removed), `a` with an `http(s)` `href` (with `target` removed).
- Removed: event-handler attributes and `javascript:` links.
- **Escaped into visible text:** `script`, `u`, `img`, `table`. For example `<u>x</u>` is stored as `&lt;u&gt;x&lt;/u&gt;`.

The editor should produce only `p`, `b`, `i`, `ul`/`li`, `a` and `blockquote`.

### 5.5 Toggles

`POST /ajax/toggleread/<id>`, `POST /ajax/togglearchived/<id>`: no body, 200 with an empty body, flips the requesting user's state. A nonexistent id also returns 200.

How the app sets a state (since 2026-12-10, valid whether or not a later server fixes the value routes): re-read the state, send a change only when it differs, re-read to verify. It uses the toggle routes; on a server whose capability probe found no toggle routes (§14) it sends `/ajax/editbooks/read_status` or `is_archived` with `True`/`False` instead. Sent only on a difference, 4.0.8's toggling value routes and a value-setting server end in the same state. The value-route fallback has run only against the fakes, never a live server.

### 5.6 Bulk routes (edit role, JSON body)

| Route | Body | Response / behaviour |
|---|---|---|
| `POST /ajax/editselectedbooks` | `{"selections": ["2","3"], "title": "", "title_sort": "", "author_sort": "", "authors": "", "categories": "", "series": "", "languages": "", "publishers": "", "comments": "", "checkA": "false"}` | `{"success": true}` (also for unknown ids). Empty `selections` → empty body. Form-encoded → 415. **`categories` (tags) replaces each book's tags.** Empty strings mean "leave unchanged", so a field can never be cleared in bulk. |
| `POST /ajax/readselectedbooks` | `{"selections": [...], "markAsRead": true}` | `{"success": true}`; needs the edit role. Observed: `true` then `false` set and cleared read on two books. **`false` on a book that was never read marks it read** (source, same helper as 5.1). |
| `POST /ajax/archiveselectedbooks` | `{"selections": [...], "archive": true}` | `{"success": true}`. Observed: `true` then `false` archived and un-archived. **`false` on a book that is not archived archives it** (toggle; source). |
| `POST /ajax/deleteselectedbooks` | `{"selections": [...]}` | `{"success": true}` (delete role) |

"Add a tag to many books" therefore has to be done per book: `/ajax/editbooks/tags` with each book's current tags plus the new one.

### 5.7 Deleting

- `POST /ajax/delete/<id>` (delete role) → `[{}, {"location": "/", "type": "success", "format": "", "message": "Book Successfully Deleted"}]`. A nonexistent id returns the same success. Without the delete role: **200** `{"type": "danger", "message": "You are missing permissions to delete books", "location": "/admin/book/<id>"}`.
- `POST /delete/<id>/<FORMAT>` (upper case) deletes one format → 302 to `/admin/book/<id>`.

## 6. Metadata providers

- `GET /metadata/provider` → `[{"name", "active", "initial", "id", "globally_enabled"}]` (11 providers on the test server).
- `POST /metadata/search`, form `query=<text>` → JSON list. One query took **15.8 s** and returned 34 results (ibdb 20, kobo 5, litres 7, amazon 2). An empty query → `[]`. Result keys: `title`, `authors[]`, `description`, `publisher`, `publishedDate`, `series`, `series_index`, `tags[]`, `rating`, `languages[]`, `identifiers{}`, `cover` (URL), `url`, `format`, `id`, `source{id, description, link}`, `confidence_score`, `match_reason`. Show a progress state and allow cancel; consider a long timeout (60 s).
- Applying a result is done by the client through the edit routes (cover via `cover_url`).
- **ISBN lookup (Phase 5 wishlist)** uses the same per-provider route with the bare ISBN-13 as the query. Most providers treat it as free text and return unrelated or no records. The app keeps the first record whose `identifiers` carry the ISBN (either form). On the test server a Penguin Classics ISBN was answered within about 10 s, by the Douban provider (title and authors in English, source description in Chinese). How many providers answer ISBN queries depends on the server's active providers; it was not measured systematically.

## 7. Upload

| Route | Body | Response |
|---|---|---|
| `POST /upload` | multipart, file field **`btn-upload`** (multiple files allowed) | `200 {"location": "/tasks"}`. The book appeared in listbooks about 1.1 s later on the test server. |
| `POST /upload` | multipart, `btn-upload-format` file + `book_id` | `200 {"location": "/admin/book/<id>"}`; the format appeared after about 0.6 s. |

- Needs the upload role (403 otherwise) and uploads enabled on the server (on by default). No file field → 400.
- A disallowed extension still returns `200 {"location": "/"}`; the error is a flash on the next HTML page. Check the result by polling listbooks, not by the response.
- **CWA auto-converts on ingest:** a PDF uploaded as a new book ended up as an EPUB-only book. Formats in the "ignore" list and the server's auto-convert settings decide this; the app cannot rely on the uploaded format surviving.
- Ingest is asynchronous: poll the newest listbooks page.
- **Answers (Phase 4, re-checked):** `{"location":"/tasks"}` = accepted for ingest (no book id; the app finds the new book as the lowest id above the highest id it knew before the upload); `{"location":"/admin/book/<id>"}` = format added to `<id>`; `{"location":"/"}` = refused. The reason is flashed into the session and shown on the next HTML page, e.g. `File extension 'exe' is not allowed to be uploaded to this server`; `GET /me` right after reads it from the `alert-danger` flash. 403 without the upload role.
- The CSRF token is checked as for any POST (`X-CSRFToken` header works with multipart). A background upload may start long after the last page load, so the app fetches a fresh token immediately before writing the body (`CWASession.freshCSRFToken()`); a stale token gives 400 and a background task cannot retry.
- Redirects are refused in the background session: a 302 to `/login` means the session expired and is reported as such rather than followed.
- Seen twice on the test server, a few seconds after an admin deleted a just-uploaded book: `ERROR {cps.services.worker:261} This session is in 'prepared' state; no further SQL can be emitted within this transaction`. Afterwards, until a restart, `title` with `checkT=false` recomputed the title sort and an identifier left out of the edit form was not removed (both answered success). Not reproduced on demand. On 2026-12-10 the same two symptoms followed the upload suite's admin delete with no `prepared` line in the log, and a restart cleared them again (docs/COMPATIBILITY.md, note c). Always verify edits by re-reading.
- Deleting a test upload needs `/ajax/delete/<id>` as an admin (the editor role cannot delete); the contract and UI tests delete with the admin account.

## 8. Shelves

### 8.1 Reading

- `GET /opds/shelfindex` (Basic): the user's own shelves plus every public shelf. Entry `title` is the shelf name, **with a ` (Public)` suffix for public shelves**; `id` is `/opds/shelf/<id>`. No counts, no owner, no Kobo flag.
- `GET /opds/shelf/<id>` (Basic): Atom entries, 60 per page, `offset` parameter. **Archived books are omitted** (the sidebar count includes them). A nonexistent shelf or another user's private shelf returns 200 with no entries.
- **Paging bug** (Phase 3): the server turns `offset` into a page number as `offset / 60 + 1` in floating point and rounds it, so an `offset` that is not a multiple of the page size can return entries that were already on the previous page (seen as a duplicated book on a one-book shelf after a removal elsewhere). Follow the feed's `rel="next"` link and de-duplicate by uuid; stop when a page adds nothing new.
- HTML alternative: the sidebar on any page lists `<a href="/shelf/<id>" title="<name> (<count>)">` (text includes "(Public)"), and magic shelves as `/magicshelf/<id>` with an emoji icon and count.
- `GET /shelf/edit/<id>`: form with `title`, `is_public`, and `kobo_sync` only when the server has Kobo sync enabled **and** the user has "sync only selected shelves" switched on (both verified, Phase 7). The checkbox is shown for any shelf the user may edit, including another account's public shelf (unchecked).

### 8.3 Kobo (Phase 7 + Phase R0, verified live)

- Server: `config_kobo_sync` (Admin → Basic configuration → Feature configuration), applied through `/admin/ajaxconfig` with an in-process restart. Per user: `kobo_only_shelves_sync` (profile checkbox, or the admin user table `POST /ajax/editlistusers/kobo_only_shelves_sync` `pk=<user id>&value=true|false`). Off (the default) means the whole library syncs. `/me` shows the checkbox only while server Kobo sync is on.
- A shelf's flag (`shelf.kobo_sync`) is accepted by `/shelf/create` and `/shelf/edit/<id>` only while the form offers it; otherwise it is silently ignored (the seed's old "Favourites" flag never took effect).
- "Send to Kobo" in the app adds the book to a Kobo-sync shelf (the ordinary shelf route); nothing else is needed. Device side: `GET /kobo/<token>/v1/library/sync` with a Kobo User-Agent offers it as `NewEntitlement` at the next sync, and as `ChangedEntitlement` after it leaves the shelf (`test-server/kobo_sync_check.py`). **Never call `/v1/library/sync` from Colophon:** it tracks synced books per user (not per device) and would advance the sync cursor so the user's Kobo skips new books.
- **Token retrieval (Phase R0):** `/me` links to `/kobo_auth/generate_auth_token/<user id>`. Calling it with a non-localhost `Host` returns the existing 32-hex-char token in `/kobo/<token>` without rotating it (only creating one if none exists). On `localhost`/`127.*` the page hides the URL with a warning.
- **KEPUB download (Phase R0):** Both `GET /download/<book_id>/kepub` (session cookie) and `GET /kobo/<token>/download/<book_id>/kepub` run `get_download_link(book_id, "kepub", ...)`. If no `KEPUB` format exists yet and `config_kepubifypath` (`/usr/bin/kepubify`) is set, CWA converts the EPUB on demand (`blocking=True`), stores the resulting `.kepub` in Calibre's library, and streams `application/epub+zip` containing `<span class="koboSpan" id="kobo.X.Y">` anchors. Both the Kobo and Colophon therefore receive byte-identical KEPUB files. A PDF-only book returns `404` for `/kepub`.
- **Reading state `GET`/`PUT /kobo/<token>/v1/library/<book_uuid>/state` (Phase R0):**
  - `@csrf.exempt`, authenticated via `<token>` (`@requires_kobo_auth`). Note: `@requires_kobo_auth` calls Flask-Login `login_user(user)` and emits `Set-Cookie`, so Colophon must send Kobo routes with cookies disabled (`httpShouldHandleCookies = false`), like Basic-auth OPDS requests.
  - Works for any book in the library by `uuid`, whether or not it is on a Kobo-sync shelf.
  - **`GET` side effect:** calls `get_or_create_reading_state(book.id)`, which creates an empty `KoboReadingState` row (`LastModified = now`, no `Location`, no `ProgressPercent`, `Status = "ReadyToRead"`) if none exists. Never bulk-poll `GET /state` across the whole library; call it only when opening/syncing a specific book, and treat missing `Location`/`ProgressPercent` as "no saved position".
  - **`PUT` payload:** JSON `{"ReadingStates": [{"EntitlementId": uuid, "CurrentBookmark": {"ProgressPercent": Double, "ContentSourceProgressPercent": Double, "Location": {"Value": "kobo.3.1", "Type": "KoboSpan", "Source": "OEBPS/...xhtml"}}, "Statistics": {}, "StatusInfo": {"Status": "Reading"|"Finished"|"ReadyToRead"}}]}`. All three top-level keys (`CurrentBookmark`, `Statistics`, `StatusInfo`) plus `ProgressPercent` and `ContentSourceProgressPercent` are required (`KeyError` → 400 otherwise). Server ignores client timestamps and sets `LastModified`, `PriorityTimestamp`, and `CurrentBookmark.LastModified` to `datetime.now(timezone.utc)` (verified: subsequent `PUT`s advance both `LastModified` and `PriorityTimestamp`, so the Kobo's next `/v1/library/sync` emits `ChangedReadingState`).
  - Setting `Status: "Finished"` also flips CWA's `read_status` to `True` in `/ajax/listbooks`. Fixtures: `Fixtures/cwa-4.0.8/kobo/state_reading.json`, `state_put_response.json`.
  - **Unknown book uuid (Phase R1):** the route does not answer 404; it proxies or redirects to Kobo's own store (with the store's error), so a client sees a redirect or an auth error from elsewhere. `CWAClient` treats a redirect away from the server as "no such book" (`nil`), a 401 from the server as an invalid token, and a 404 as Kobo sync switched off on the server (the blueprint is not registered).
  - **Rate limit:** `cps/kobo.py` decorates the blueprint with `limiter.limit("3/minute")`, but six rapid `GET /state` calls all returned 200 on the test server (not enforced in v4.0.8 as configured). The app still sends at most one `PUT` per book every 20 s while reading, plus one on close/background, and one `GET` when a book opens or the reader comes back to the foreground.
  - **KEPUB side effect:** the first KEPUB download of a book makes CWA add a KEPUB format to that book in the library (exactly as the Kobo itself does). The UI test's cleanup (`test-server/uitest_cleanup.py`) removes Emma's KEPUB again as admin.

### 8.2 Writing (session + CSRF; edit-shelf role for public shelves)

| Route | Body | Response |
|---|---|---|
| `POST /shelf/create` | form `title`, `is_public=on` (optional), `kobo_sync=on` (optional) | 302 to `/shelf/<new id>`. Duplicate name → flash `danger`. |
| `POST /shelf/edit/<id>` | same fields | 302. Omitting `is_public` makes the shelf private. |
| `POST /shelf/delete/<id>` | | 302 to `/` (also for an already deleted shelf) |
| `POST /shelf/add/<shelf>/<book>` with `X-Requested-With: XMLHttpRequest` | | `204`. Errors (plain-text bodies): 400 "Book is already part of the shelf: <name>", 400 "<id> is a invalid Book Id. Could not be added to Shelf", 400 "Invalid shelf specified", 403 "Sorry you are not allowed to add a book to the that shelf". Without the XHR header: 302. |
| `POST /shelf/remove/<shelf>/<book>` (XHR) | | `204`; 410 "Book already removed from shelf" |
| `POST /shelf/add_selected_to_shelf` | JSON `{"shelf_id": 1, "book_ids": [2, 3]}` | 200 `{"status": "success", "added_count", "message"}`; 207 `{"status": "partial_success", …, "errors"}`; 400 "No books selected" |

A user with the edit-shelf role can add books to another user's public shelf; a user without it gets 403.

### 8.3 Magic shelves (CWA feature)

- `GET /opds/magicshelfindex`, `/opds/magicshelf/<id>` (Basic). Titles carry a "(Magic)" suffix.
- CWA creates five system magic shelves per user on first use ("Recently Added", "Highly Rated", "Currently Reading", "Yet to Read", "Recent Publications"), so ids are per user.
- `POST /magicshelf` JSON `{"name", "icon", "rules": {"condition": "AND", "rules": [{"id": "author", "field": "author", "operator": "contains", "value": "Doyle", …}]}, "is_public", "kobo_sync"}` → `{"success": true, "shelf_id": N}`; missing rules → 400 `{"success": false, "message": "Name and rules are required"}`. `POST /magicshelf/<id>/delete` → `{"success": true}`. The app shows magic shelves read-only.

## 9. Send to e-reader

- `POST /send/<id>/<format>/<convert>`: `convert` 0 = send the `<format>` file as is; 1 = convert the book's MOBI into `<format>` first; 2 = convert its AZW3 (the error "mobi format not found" for `convert=1` confirms the source is MOBI; corrected from the Phase 0 reading). Sends to the profile's e-reader address(es). Format must be lower case.
- **The book page shows the send dialog whether or not SMTP is configured** (verified on 4.0.8 with fake SMTP on and off): `#sendToEReaderBtn` and `select#format_selection` with `<option value="Epub" data-convert="0">Send Epub to eReader</option>` per sendable format, plus the profile addresses as `#emailSelectForm input[name=selected_emails]`. Older Calibre-Web uses `data-href="/send/<id>/<fmt>/<convert>"` links instead; the app reads both. Only a send attempt tells whether SMTP is set up; without it the route refuses at once and queues nothing. Fixtures: `send/book_detail_editor_smtp_{2,18}.html`.
- `POST /send_selected/<id>`: form `selected_emails` (comma-separated), `book_format`, `convert`.
- Response: JSON list `[{"type": "success"|"danger", "message": "…"}]`. Messages seen: "Success! Book queued for sending to <address>", "Please configure the SMTP mail settings first...", "Oops! Please update your profile with a valid eReader Email.", "Invalid Email address format".
- The user's e-reader addresses: `GET /me`, `<input name="kindle_mail">` (comma-separated), or `window.cwaUserData.primaryEmail` in any page's script.
- Server SMTP is unconfigured by default. Actual delivery was not tested: the test server's SMTP host is fake, and the task failed with "Socket Error sending e-mail: Connection refused" **(real delivery unverified)**.

**Can the server send e-mail?** (Phase 7, from the source.) `POST /send/...` checks the mail settings first and the account's address second, so a refusal reveals only the first missing piece. Without admin rights the login page tells: `GET /login` **without cookies** shows the "Forgot Password?" button (`button[name=forgot]`) only when the login type is standard **and** mail is configured. No button with a standard password form means mail is probably not configured; LDAP login hides the button too, so the app treats this as advice (it still lets the user try) unless the account also has no address, where it names both missing pieces. With OAuth active or standard login disabled the page does not tell.

## 10. Task status

`GET /ajax/emailstat` → JSON list of tasks `{"task_id", "user", "taskMessage" (HTML), "status", "stat" (1 = failed, 3 = finished; other values running/queued **(source)**), "progress" ("100 %"; the app reads it as a fraction), "runtime" ("0s"), "starttime", "error", "is_cancellable"}`. `stat`: 0 waiting, 1 failed, 2 started, 3 finished, 4 ending, 5 cancelled **(source)**. An e-mail task's `taskMessage` is `E-mail: <a href="/book/<id>">Title</a> send to eReader`; the app matches tasks to sends by that book id and `user`. Kobo sync: `/me` has `input[name=kobo_only_shelves_sync]` only when the server's Kobo sync is on (checked = selected shelves only) **(source; unverified)**.

## 11. Roles and permissions

`/ajax/listusers` (admin only) exposes the role bitmask: ADMIN 1, DOWNLOAD 2, UPLOAD 4, EDIT 8, PASSWD 16, ANONYMOUS 32, EDIT_SHELFS 64, DELETE 128, VIEWER 256. A non-admin client must infer its roles from HTML:

| Role | Marker |
|---|---|
| admin | `id="top_admin"` in the layout |
| upload | `id="btn-upload"` in the layout |
| edit | `window.cwaUserData.canEditBooks` in the layout script |
| delete | `delete_confirm` button on `/book/<id>` |
| download | download links on `/book/<id>` |

`GET /admin/book/<id>` returning 403 also confirms "no edit role". Hide actions rather than probing with writes.

## 12. CWA admin routes (admin only unless noted)

| Route | Response |
|---|---|
| `GET /duplicates/status` | `{"success", "enabled", "count", "cached", "stale", "needs_scan", "needs_full_scan", "preview": [{"hash", "title", "author", "count"}]}` (up to three groups) |
| `GET /duplicates` | HTML only: `div.duplicate-group[data-group-hash]` with `div.book-item[data-book-id]` cards (title, authors, added date, format badges). **Dismissed groups are left out.** |
| `POST /duplicates/trigger-scan` | CSRF-exempt; queues a full scan as a server task ("Duplicate scan" in `/ajax/emailstat`). **409** while an ingest is running: retry later. |
| `POST /duplicates/dismiss/<hash>`, `/undismiss/<hash>` | `{"success", "count"}`. **Dismissals are per user**, and the page offers no list of them; the app remembers what it dismissed so it can restore. |
| `POST /duplicates/preview-resolution` | JSON `{"strategy": "newest"|"oldest"|"merge"|"highest_quality_format"|"most_metadata"|"largest_file_size"}` → `{"success", "preview": [{"group_hash", "title", "author", "kept_book_id", "kept_book_formats", "kept_book_timestamp", "deleted_book_ids", "deleted_books_info": [{"id", "formats", "timestamp"}]}], "kept_count", "deleted_count", "resolved_count", "errors"}`. A dry run; nothing changes. Editor gets 403. |
| `POST /duplicates/execute-resolution` | **Resolves every group the admin has not dismissed, in one call** (no group parameter). Deletes books. Not used by the app (see STATUS.md). |
| `GET /convert-library-status`, `/epub-fixer-status` | `{"status": "", "progress": {"current", "total"}}` served as `text/html`; editor gets 403 |
| `POST /cwa-library-refresh` | CSRF-exempt; `{"message": "…"}`. **The editor can call it too.** |
| `GET /cwa-library-refresh/messages` | `{"messages": [...]}` |
| `GET /cwa-scheduled/upcoming` | `{"items": []}` |
| `GET /cwa-convert-library-start`, `/cwa-epub-fixer-start` | **Start library-wide jobs on a GET.** Never call; not exercised. |

Server settings: `POST /admin/ajaxconfig` changes trigger an in-process web server restart (about 1 s; sessions survive). Kobo sync is off by default (the test server has it on since Phase 7). Defaults on a fresh server: session protection strong, login limiter on, uploads on, SMTP unconfigured.

## 13. Not verified

- The capability probes (§14) find every capability present on live 4.0.8, and the answers they read as an absence (an `Allow` without POST, a trailing-slash 308) were seen live for invented paths only. No server without one of these routes has been probed, so an absence has never been observed on a real server version.
- The read/archive value-route fallback on a server that really lacks the toggle routes: no such server exists to test with (4.0.8 has them), and the server was not changed to pretend otherwise. What is verified live (`ValueRouteFallbackContractTests`, 2026-12-10): with the client told the toggle routes are missing, `BookEditor.set` sends only `/ajax/editbooks/read_status` and `is_archived`, and every read and archived transition (false/true → false/true) lands on 4.0.8 despite its toggle bug, because a value is sent only when it differs; the book is restored and the snapshot is unchanged. A later server whose value routes really set the value is covered by the fakes only (`ServerQuirkTests`, `FakeEditingServer.Quirks.fixed`).

- CSRF token expiry (3600 s from source).
- The 40-per-day login limit.
- Kobo sync with a real device (the sync endpoint was called with a device token; reading state, covers and kepub downloads were not).
- Real e-mail delivery.
- Behaviour behind a reverse proxy, SSO/header auth, LDAP or OAuth logins.
- Book conversion (`/admin/book/convert/<id>`) and `POST /duplicates/execute-resolution` (read from source and from the preview it mirrors; never called).
- Behaviour with thousands of shelves or very long descriptions; listbooks was timed only up to 3,034 books.
- The CWA HTML pages the admin panel links to (`/cwa-stats-show`, `/tasks`, `/duplicates`, `/cwa-settings`, `/cwa-check-monitoring`) opened in a Safari view: they need their own sign-in there (no shared cookies), which was not exercised.
- Which metadata providers answer an ISBN-only query (§6).

## 14. Capability probes (2026-12-10; verified live on 4.0.8 the same day)

After the first sync, and whenever `/health` reports a version other than the one probed (or an earlier probe could not tell), the app probes once on the existing session and stores the result with the profile (`ServerCapabilities`). No login, no POST: `GET` for read routes, `OPTIONS` for write routes.

| Capability | Probe | Present / absent |
|---|---|---|
| Single-field edit routes | `OPTIONS /ajax/editbooks/title` | `Allow` lists POST / `Allow` without POST, or 404 |
| Toggle routes | `OPTIONS /ajax/toggleread/0` | as above |
| OPDS (Basic) | `GET /opds` | a feed / 404 |
| Magic shelves (Basic) | `GET /opds/magicshelfindex` | a feed / 404 or 308 to `…/magicshelfindex/` |
| `/ajax/book` (Basic) | `GET /ajax/book/<uuid of a library book>` | JSON / 404 |
| Kobo sync | the Kobo "Create/View" link on `/me` | link / none |
| CWA admin routes (admin accounts only) | `GET /duplicates/status` | JSON / 404 or 308 to `…/status/` |
| Metadata providers | `GET /metadata/provider` | a searchable provider / 404, 308 to `…/provider/`, or none |
| Upload | the account's upload role from `/me` | |

403 counts as present (the route exists). Anything else (network error, 500, 401, a login redirect, a body of the wrong kind) leaves the capability unknown; unknown keeps the 4.0.8 behaviour. Without HTTP Basic (web-page sign-in) the Basic probes are skipped.

What an observed absence changes: no editor (single-field routes), value routes for read/archive (toggle routes), no formats pass and HTML shelves (OPDS), no magic-shelf index request (magic shelves), book-page details in the sync and the editor's snapshot (`/ajax/book`), no Fetch Metadata (providers), no admin screens (admin routes). Kobo and upload are recorded for display only: the reader already learns from Kobo's answers, and uploads follow the role.

### 14.1 What the server does with probe requests (live, CWA 4.0.8, 2026-12-10)

- **A GET cannot find a POST-only route.** The first design asked `GET /ajax/editbooks/title` and expected 405 before the login check. CWA never answers 405 there: Calibre-Web's catch-all route `/<data>/<sort_param>/<book_id>` (and `/<data>/<sort_param>`, `/<data>/<sort_param>/<book_id>/<int:page>`, web.py) takes GET for any path of two to four segments, so Werkzeug finds a GET rule and never raises 405. Signed in, `GET /ajax/editbooks/title`, `/ajax/toggleread/0`, `/ajax/editbooks/nonexistent_field` and `/ajax/colophonmissing/0` all answer **200 with the library page** ("Books (36)"); signed out, all answer 302 to `/login?next=…`. A route that exists and one that does not look the same. (Plain Calibre-Web has the same catch-all route.)
- **OPTIONS can.** Flask answers `OPTIONS` itself for every rule, before the view runs (no login check, no CSRF, nothing written), with `Allow` listing the methods of every rule that matches the path. `/ajax/editbooks/title`, `/ajax/editbooks/series_index`, `/ajax/editbooks/read_status`, `/ajax/toggleread/0`, `/ajax/togglearchived/0` answer `200, Allow: POST, HEAD, GET, OPTIONS`; `/ajax/colophonmissing/0` and `/ajax/togglefoo/0` answer `Allow: HEAD, GET, OPTIONS` (only the catch-all matches); `/opds`, `/duplicates/status` answer `Allow: HEAD, GET, OPTIONS`. Signed in and signed out alike. A path no rule matches (`OPTIONS /ajax/editbooks/nonexistent_field/x`: the catch-all wants an integer page there) answers 404. A server or proxy that refuses OPTIONS (405) or sends no `Allow` leaves the capability unknown.
- **Missing read routes.** A missing two-segment path (`/opds/colophonmissing`, `/duplicates/statusx`, `/metadata/providerx`) answers **308 to the same path with a trailing slash** (the catch-all's `/<data>/<sort_param>/` variant): an observed absence. A missing three-segment path asked with Basic only (`/ajax/bookx/abc`) answers 302 to `/login` (the catch-all wants a session): unknown, not absent. `GET /ajax/book/<a uuid that does not exist>` answers 200 with an empty `text/html` body, so the probe uses a real book's uuid.
- **On 4.0.8 every probe answers present** for the editor and the admin, with no sign-in and no POST (`CWACapabilityContractTests`, which records every request the probes send). The editor's `GET /duplicates/status` also answers JSON (the route does not check the admin role), so the admin probe is gated on the account's role, not on the answer.

### 14.2 The write self-check on CWA 4.0.8 (live, 2026-12-10)

`WriteSelfCheck` passes against the test server as the editor, on the book the app picks (the oldest book without a series: Pride and Prejudice, book 2). It sends exactly two writes, both `POST /ajax/editbooks/series_index`, and no sign-in (`WriteSelfCheckContractTests`, which records every request). `test-server/snapshot.py` before and after shows 0 differences (it compares the raw `series_index` from `/ajax/listbooks`, read/archived state per account, tags, identifiers, custom columns, shelves and the cover hash).

A series number on a book **without a series** is stored and kept: Persuasion's form showed `1`, then `2` after the change, and `/ajax/listbooks` returns the number even though the series is empty (the client's `RemoteBook` drops it when there is no series, so the app never shows it). Writing back the form's own text (`1`) stores exactly 1.0 again. The check is exactly reversible on 4.0.8 apart from what it discloses: the book's modification time, and the metadata CWA rewrites inside the book file.

## 15. Interface language (locale)

Verified on the test server with the editor switched to German (`test-server/account_locale.py`, fixtures in `Fixtures/cwa-4.0.8/locale/`, `test-server/record_locale_fixtures.py`), and from CWA's source (`cps/cw_babel.py`, `cps/isoLanguages.py`, `cps/shelf.py`, `cps/editbooks.py`).

- **Which language.** A signed-in request is answered in the account's `user.locale`; a signed-out one (the login page) in the request's `Accept-Language`. Every layout page carries the account's locale in `<html lang="…">` (`de`, `pt_BR`, `zh_Hans_CN`); the app reads it from `/me` (`CWAClient.accountLocale()`) during a full sync.
- **Translated:** flash messages, JSON `msg`/`message` texts (send refusals, shelf errors), task names ("E-Mail"), the "Unknown" author placeholder (written in the uploader's locale), the "(Public)"/"(Magic)" shelf suffixes in the OPDS index titles and the sidebar, and **language names** everywhere.
- **Not translated:** the XHR add-to-shelf errors ("Book is already part of the shelf: …"), the duplicates page labels, `filesizeformat_binary`, custom bool values (True/False), route paths, element ids and form field names.
- **Login rate limit.** flask-limiter sends `X-RateLimit-Limit`, `X-RateLimit-Remaining`, `X-RateLimit-Reset` and `Retry-After: 60` on every `POST /login`. Remaining 0 already on the third wrong attempt, so "rate limited" and "wrong password on the last allowed attempt" look the same; the client treats Remaining 0 as rate limited (harmless: it waits a minute).
- **Standard login disabled** is recognised by the form: no username/password inputs and a `.cwa-login-alert-info[role=status]` box.
- **Shelves.** The sidebar link's `title` attribute is the exact name plus ` (count)`; its own text is the (possibly shortened, "…") name plus the translated suffix for public shelves. The client takes names and the public flag from there and merges them into the OPDS shelves by id. Create/edit refusals redirect to `/` (success goes to `/shelf/<id>`); delete always redirects to `/`, with a `danger` flash on refusal.
- **Send to e-reader.** `/send/<id>/<fmt>/<convert>` checks SMTP before the account's address. `/send_selected/<id>` checks SMTP first with the identical message and, with SMTP set up and no `selected_emails`, refuses "No email addresses selected" before sending anything. Comparing the two refusals tells "mail not set up" apart without reading the words (`CWAClient.classifySendRefusal`).
- **Language names.** CWA keeps a static table `LANGUAGE_NAMES[locale][iso639-2]`. Listings show and writes accept only names of the account's locale, case-insensitively ("Englisch", "anglais", "Spanisch; Kastilianisch"); OPDS `<dcterms:language>` and `/ajax/book` carry ISO codes in the same order. `/get_languages_json?q=` returns at most five names of the locale (starting with the query first, then containing it). `/language` and `/opds/language` answer 404 unless the sidebar's language view is on.
- **Danger: partial language writes.** `POST /ajax/editbooks/languages` with an unknown name commits the known names, drops the unknown ones and answers `{"success": false, "msg": "Invalid languages in request: english"}` (verified live). With no known name at all it clears the book's languages (source). The app therefore confirms every name with `/get_languages_json` before writing and sends nothing otherwise (`BookEditor.checkLanguages`). The system's language names (CLDR) agree with CWA's for most languages but not all (de: "Latein" vs "Lateinisch"; Greek variants in every locale), so they are only suggestions.

## 16. Calibre-Web-NextGen 4.1.121

A fork of CWA 4 with the same routes. Verified with the contract suite on the matrix server `ng-v4.1.121` (2026-12-30). Only the differences:

- **Version.** `/health` says `Calibre-Web-NextGen/v4.1.121`.
- **Dates.** `/ajax/listbooks` fills `atom_timestamp` with the last modification, not the date added. The date added is `date_added` in `GET /api/v1/books?sort=new&page=&per_page=` (session sign-in, archived books only with `filter=archived`) and `/api/v1/books/<id>`. The client reads it for unsearched pages (`CWAClient+DateAdded`).
- **Header sign-in** (reverse proxy) covers pages only; OPDS and `/ajax/book` answer 401 unless the admin turns on "Accept the header for OPDS and KOReader too". The client then uses the pages, as for a web sign-in.
- **Sending** is not offered on the book page when no mail server is set up.
- **Shelves.** Editing a public shelf needs its own role; the shelf form has more fields, which are sent back as they were.
- **Custom columns.** A date that cannot be parsed is stored as empty.
- **Magic shelves** are "(Smart shelves)" in the feed.

## 17. Calibre-Web 0.6.28

The project CWA is built on. Verified with the contract suite on the matrix server `cw-0.6.28` (2026-12-30). Only the differences:

- **Recognising it.** There is no `/health` (404). Its pages load `bootstrap5.min.css` and the `standard` or `caliBlur` theme (`CalibreWebDetection`); earlier releases do not and are not recognised.
- **Version.** Only on `/stats`, and only for administrators. For other accounts the version is unknown (`ServerVersion.calibreWebWithoutNumber`): untested, so read-only until the editing check has passed.
- **No catch-all route.** A missing route answers 404 and a POST-only one 405 to GET.
- **Single-field edits.** `/ajax/editbooks/<field>` takes JSON with `pk` as a list (`{"pk": [12], "value": "…"}`) and refuses a form with 415 before doing anything.
- **Dates.** `atom_timestamp` is the last modification here too, in the listing and in OPDS. The date added is only in `/ajax/book/<uuid>` (`timestamp`), one book at a time. The listing's order is by date added, so the client looks up the first book of each page and takes, for the rest, the earliest modification seen so far: the order is right, and the date of an edited book is that of a newer neighbour.
- **`/ajax/book/<uuid>`** is written by a template that escapes almost nothing: a quote or line break in a title or description makes it invalid JSON. `BookDetailsParser.escapingTemplateStrings` repairs it.
- **Book page.** No uuid; whole stars only (half stars show in `/ajax/book`).
- **Shelves.** No magic shelves (`/opds/magicshelfindex` is 404). Sidebar links have no `title`; the count is in a badge, long names are shortened to 40 characters, and "(Public)" is translated, in the feed as well (`ShelfPageParser.withoutPublicSuffix` knows the translations). The caliBlur theme has the exact name in `title` and marks a public shelf with a globe icon (`i.bi-globe`) instead.
- **Covers.** An upload is stored through ImageMagick, not as sent. A book without a cover gets `generic_cover.jpg`, which cannot be told from a cover: go by `has_cover`.
- **Upload.** A new book answers with that book's page (`/admin/book/<id>` or `/book/<id>`), as an added format does.
- **Delete** (tests only) is `POST /ajax/deletebook` with `{"bookid": [id]}`.
- **Sending** refuses with one JSON object instead of a list when no mail server is set up. There is no `/send_selected`; whether mail is set up is read from the login page.
- **Kobo.** The "Create/View" token page converts the library to KEPUB when a kepubify path is set, as CWA before 4.0.7 does, so the client does not open it; the token has to be pasted.
- **Strong session protection** ends a remembered session too when the address or User-Agent changes. The app signs in again with the stored password; a web sign-in has to be repeated.
- **Header sign-in** (reverse proxy) is accepted only from addresses on the server's list of trusted proxies (default: itself). In the Docker image the proxy's address arrives as IPv4-mapped IPv6, so the entry has to be written that way (`::ffff:172.17.0.0/112`). OPDS accepts the header as well.
- **CWA's own routes** (`/duplicates/…`, library refresh, convert and EPUB-fixer jobs) do not exist, so there are no admin screens.

## 18. CWA 5.0.0

Checked live on `crocodilestick/calibre-web-automated:v5.0.0` and in its source, 2026-12-30. CWA 5 replaced the web pages and the `/ajax` routes with a JSON API, `/api/v1`, and a one-page web app. The client's code for it is `CWAClient/API/`; each public method picks by `usesJSONAPI` (CWA, major 5 or later).

### 18.1 What is left of the old routes

| Route | On 5.0.0 |
|---|---|
| `/health`, `/cover/<id>/<res>`, `/download/<id>/<fmt>`, `/opds/…`, `/kobo/<token>/…`, `/ajax/book/<uuid>` (Basic) | as before |
| `/ajax/listbooks` and the other `/ajax` routes | 404 page. The sync asks this first, so this is how a server updated since the last sync is noticed: the version is read again |
| `/login` | the web app's empty page, no form and no token |
| `/me`, `/cwa-settings`, `/duplicates`, `/cwa-stats-show` | redirect to the new pages. `/cwa-check-monitoring` is gone (`/admin/logs`) |

### 18.2 Session

- Token: `GET /auth/csrf` → `{csrf_token}`, answered to anyone, so it says nothing about the session. Sent as `X-CSRFToken` on POST, PATCH, PUT and DELETE. A wrong one is a 400 HTML page, as before.
- Sign-in: `POST /auth/login {username,password,remember}` → 200 with the account; 401 wrong password; 429 as before.
- Signed out: 401 with `{"error":{"code","message"}}` instead of a redirect. All errors have this form; refused values add `field`.
- **With anonymous browsing on, a request without a session is answered as the guest** (`anonymous: true` in `/auth/me`), with the guest's books. The client asks `/auth/me` before every listing and token, and treats the guest as an ended session.
- `/auth/me`: name, locale, roles, features. `/auth/me/profile`: e-reader addresses, Kobo mode, languages. `/auth/config`: what the sign-in page offers.
- Header sign-in works for the API. OPDS and Kobo routes ignore the header, as on NextGen (unless Cloudflare Access is configured).

### 18.3 Reading

- `/table` (editors and administrators; others get 403) lists every book with raw comments and custom columns, 200 a page at most, but without the date added to the second, read state, archived state or formats. Those come from `/books?sort=new` (leaves archived books out) and `/lists/archived`.
- Accounts without the edit role: the plain lists, then one request per book for tags, description and columns. Within a session only books whose `last_modified` changed are read again.
- **No list or book has a uuid**; only OPDS and Kobo do. A book gets a stand-in (`colophon-book-<id>-<date added>`) until the OPDS pass brings the real one; `LibraryStore` then keeps it. `SameServerCheck` never compares a stand-in with a real uuid.
- `/books/<id>` has a cleaned description. The stored text is in the table.
- **Libraries.** A 5.x server can hold several libraries, and an account can have one of its own. The API's lists, OPDS and Kobo all show the account's own unless a header asks for another; the app sends none. Servers upgraded with several accounts keep one shared library until an administrator decides.
- Built-in magic shelves are named in the account's language.

### 18.4 Writing

- `PATCH /table/<id>` changes one field and answers the new row; `PATCH /books/<id>` changes several. Both change only what is sent, so the losses of the old full form (comma tags, half stars, author sort) do not happen; `BookEditForm.rewritesEveryField` is false and the protector does not refuse for them.
- **Concurrent edits that create the same tag fail** ("UNIQUE constraint failed: tags.name"), and one of the books stays unchanged. The client sends its metadata changes one at a time (`APIWriteGate`).
- Values are checked: a wrong enumeration value, date or language is a 400 with a reason.
- A new title recomputes the sort text in the database as it saves, even when `sort` is sent along. The client puts the sort back with a second request.
- Read and archived are set to a value (`POST /books/<id>/read {status}`, `/archive {archived}`), not toggled.
- Cover: `POST /books/<id>/cover`, a file or `{url}`.
- Upload: `POST /upload`, field `file`, 202 `queued_for_ingest`; refusals say why. **There is no route that adds a format to an existing book**, so Add Format is hidden.
- Shelves: `/shelves`, `/shelves/<id>/books` (each book answered `added`, `already_present` or `not_found`), `/magic-shelves`.
- Send: `/ereaders?book_id=`, `POST /books/<id>/send`. Tasks: `/tasks`. Kobo token: `POST /auth/me/kobo-token` (creates one only if there is none).
- Metadata: `/metadata/providers`, `POST /metadata/search`. Administration: `/cwa/…`, `/duplicates`. `POST /duplicates/resolve` deletes books unless `dry_run` is true; the client only ever sends true.
