# Shelfmark v1.8.0 API notes

These notes cover Shelfmark `v1.8.0` (`ghcr.io/calibrain/shelfmark`, MIT-licensed). They are
based on the source at the `v1.8.0` tag and on a local test server
(`docs/TEST_SERVER.md`, section "Shelfmark").

Each item is tagged:

- **[live]**: seen on the test server; a recorded fixture exists in
  `Fixtures/shelfmark-1.8.0/live/`.
- **[source]**: read from the v1.8.0 Python routes or frontend types only. A synthetic fixture
  may exist in `Fixtures/shelfmark-1.8.0/source-derived/`.

The test server has no release source enabled, so release results, queueing and download
progress are **[source]** only.

`ShelfmarkClient` (`Packages/ShelfmarkClient`) implements everything below.

## 0. Conventions

- **Format.** Flask JSON API under `/api/`. Request bodies are JSON
  (`Content-Type: application/json`). There is no CSRF token **[source]**, and none was
  needed **[live]**.
- **Error body.** `{"error": "<message>", "code"?: "<machine code>", "required_mode"?: "<policy mode>"}`.
  - A few routes add `message` (metadata provider errors).
  - The web frontend shows `message ?? error`; do the same.
  - Unknown `/api/*` path: 404 `{"error":"Resource not found"}` **[live]**.
  - Unhandled exception: 500 `{"error":"Internal server error"}` **[source]**.
- **Timestamps vary by route; decode each form explicitly:**
  - Queue tasks: epoch-second floats (`added_time`, `finished_at`).
  - Request records: naive UTC `"YYYY-MM-DD HH:MM:SS"` strings (`created_at`, `updated_at`,
    `reviewed_at`).
  - Activity history: ISO-8601 with offset (`dismissed_at`).
- **Version.** `GET /api/config` → `release_version` (`"v1.8.0"`) and `build_version`.
  It requires login **[live]**. Before login, the only version-free probe is `/api/health`.
- **Unknown values.** New fields and new enum values arrive between releases.
  - Decode every enum as open: keep the raw string and fall back to "unknown".
  - Ignore unknown keys.
  - The fixture `source-derived/status_unknown_bucket.json` covers both.

## 1. Auth

| Route | Auth | Response |
|---|---|---|
| `GET /api/health` | none | 200 `{"status":"ok","coordinator":"running"}`; 503 if the download coordinator is down **[live]** |
| `GET /api/auth/check` | none | `{authenticated, auth_required, auth_mode, is_admin, username, display_name}` + optional `logout_url`, `hide_local_auth`, `oidc_button_label`, `oidc_auto_redirect` **[live]** |
| `POST /api/auth/login` | none | `{username, password, remember_me}` → 200 `{"success":true}` + session cookie **[live]** |
| `POST /api/auth/logout` | none | 200 `{"success":true}` (+ `logout_url` for OIDC/proxy **[source]**); clears the cookie **[live]** |
| `GET /api/users/me/edit-context` | login or key | `{user:{id, username, display_name, email, role:"admin"|"user", auth_source, ...}, deliveryPreferences, searchPreferences, notificationPreferences, userOverridableKeys, visibleUserSettingsSections}` **[live]** |

### Session cookie

`shelfmark_session` **[live]**.

- Flags: `HttpOnly; Path=/; SameSite=Lax`.
- With `remember_me: true` the cookie gets `Expires=+7 days`. Without it, the cookie is a
  session cookie.
- The server re-issues the cookie on every authenticated response (rolling expiry). Keep it
  in a dedicated `HTTPCookieStorage`.

### Login errors

All errors use the `error` key.

| Status | Message |
|---|---|
| 400 | "No data provided" **[live]** |
| 400 | "Username and password are required" **[live]** |
| 401 | "Invalid username or password." **[live]**. When five or fewer attempts are left, " N attempts remaining." is appended **[source]** |
| 429 | "Account locked due to 10 failed login attempts. Try again in 30 minutes." **[source]** |
| 401 | "Proxy authentication is enabled" (proxy mode) **[source]** |
| 403 | "Local authentication is disabled" (OIDC with local login hidden) **[source]** |
| 503 | "Authentication service unavailable" **[source]** |

The lockout counts failures per username, in memory. A successful login resets it.

### `auth_mode`

One of `none | builtin | proxy | oidc | cwa`, or `"unavailable"` when the user DB is broken.

- Colophon signs in with a password only for `builtin` and `cwa`. In `cwa` mode, Shelfmark
  checks the password against Calibre-Web's `app.db` (next section).
- `proxy`: the reverse proxy injects a user header. Colophon can only work through an API
  key, or with custom headers that the proxy trusts.
- `oidc`: the login is a browser flow. Use an API key instead.
- `none`: no login at all. Every caller is an admin, and the requests feature is off
  (`requests_unavailable`).

### CWA auth mode (`AUTH_METHOD=cwa`) — Phase 7, the owner's configuration

Verified on the test server reconfigured as the owner's (`AUTH_METHOD=cwa`, CWA's config
volume mounted read-only at `/auth`); fixtures in `live/auth_cwa/`.

- **Login** is the same `POST /api/auth/login` with the **CWA** username and password
  **[live]**. Shelfmark opens `app.db` read-only (`CWA_DB_PATH`, default `/auth/app.db`; a folder
  mount so it also reads CWA's WAL) and checks the hash itself **[source + live]**. CWA's
  `/login` route and its 3/minute, 40/day rate limit are **not** involved; Shelfmark's own
  lockout (10 failures, 30 minutes) is.
- **Admin vs user** is CWA's role bit 1 (admin), read at every login; Shelfmark mirrors the user
  into its own users.db with `auth_source: "cwa"` (an admin can sync all CWA users with
  `POST /api/admin/users/sync-cwa`) **[source + live]**. Per-user policy settings attach to that
  mirrored row.
- `GET /api/auth/check` reports `auth_mode: "cwa"` before and after sign-in; signed in it has
  `username` (the CWA name) and `is_admin` from the CWA role **[live]**.
  `/api/users/me/edit-context` → `user.auth_source: "cwa"`, `role: "admin"|"user"` **[live]**.
- Built-in Shelfmark accounts stop working in this mode (401 "Invalid username or password.")
  **[live]**.
- **API key**: when `SHELFMARK_API_KEY` is set it still works in CWA mode and still acts as the
  first *local* admin (a built-in account) **[live]**. **With no key configured** (the owner's
  server), `Authorization: Bearer …` and `X-Api-Key: …` are ignored and the request falls
  through to session auth: 401 (`{"error":"Unauthorized"}`, or "Authentication required" on
  `/api/users/me/edit-context`) **[live, on a throwaway container without a key]**.
- Colophon: the connection screen reads `auth_mode` from `/api/auth/check` as soon as an address
  is typed. For `cwa` it offers **My Library Sign-In**: the CWA account's username and password
  are read from the CWA Keychain item each time a client is made (nothing copied, a new library
  password is picked up), and Shelfmark gets its own session and cookie store (no cookie ever
  crosses between the two servers). Unavailable when the library account has no password
  (browser or header sign-in).

### API key

Configured as `SHELFMARK_API_KEY` on the server.

- Sent as `Authorization: Bearer <key>` or `X-Api-Key: <key>`. Both work **[live]**.
- It acts as **the first admin user**, so it has full admin rights. It never sets a cookie
  **[live]**.
- `/api/auth/*` and `/api/health` ignore the key. With only a key, `/api/auth/check` reports
  `authenticated:false` **[live]**. To find out who you are, use
  `GET /api/users/me/edit-context` (`user.role == "admin"`) **[live]**.
- A wrong key falls through to session auth: 401 `{"error":"Unauthorized"}` **[live]**.
- A separate read-only key reaches only `GET /api/stats`; everything else returns
  403 "This API key is read-only" **[source]**. Colophon does not support it.

### Other auth failures

- No session on a `login_required` route: 401 `{"error":"Unauthorized"}` **[live]**.
- Admin-only routes return 403 `{"error":"Admin access required"}` **[live]**.

### Rate limits

The login lockout is the only rate limit. There is no request throttling **[source]**.

### Colophon rules

- **Validating a connection:**
  - Key auth: `/api/health` → `/api/config` → `/api/users/me/edit-context` →
    `/api/request-policy`.
  - Session auth: login → `/api/auth/check` → `/api/config` → `/api/request-policy`.
- **Re-login:** on a 401 under session auth, log in again once (password from the Keychain)
  and replay the request. Never loop.

## 2. Capability and config discovery

| Route | Notes |
|---|---|
| `GET /api/config` | login. Keys used by Colophon: `release_version`, `build_version`, `search_mode` (`direct`/`universal`), `default_content_type`, `supported_formats` (`epub, mobi, azw3, fb2, djvu, cbz, cbr`), `supported_audiobook_formats`, `book_languages[{code, language}]`, `default_language`, `metadata_sort_options`, `release_search_timeout`, `calibre_web_url`, `books_output_mode` **[live]** |
| `GET /api/metadata/providers` | `{providers:[{name, display_name, requires_auth, enabled, available}], configured_provider, configured_provider_audiobook, configured_provider_combined}` **[live]** |
| `GET /api/metadata/config?content_type=&provider=` | `{provider, display_name, enabled, available, search_fields:[{key, label, type, description, placeholder}], capabilities:[{key, field_key, sort}], sort_options:[{value,label}], default_sort}` **[live]**. Unknown provider: 400 "Unknown metadata provider: nope" **[live]** |
| `GET /api/release-sources` | `[{name, display_name, enabled, supported_content_types, browse_results_are_releases, can_be_default}]` **[live]** (all `enabled:false` on the test server) |
| `GET /api/request-policy` | see §8 **[live]** |

Behaviour that depends on configuration:

- **`search_mode: "direct"`** (the legacy single-source mode) has no metadata step.
  - Colophon supports only `universal` and says so when the mode is `direct`.
  - **[source]**; the test server runs `universal`.
- **Series.** Only providers whose metadata config lists a capability with
  `key == "view_series"` support series browsing. In v1.8.0 that is Hardcover only, with
  `field_key: "series"` and `sort: "series_order"`.
  - Open Library has no capabilities **[live]**.
  - Colophon shows "Find missing books" only when this capability is present.

## 3. Metadata search

`GET /api/metadata/search`, login required. Parameters:

| Param | Notes |
|---|---|
| `query` | free text; an ISBN works with Open Library **[live]** |
| `limit` | default 40, max 100 |
| `page` | 1-based |
| `sort` | `relevance` / `popularity` / `rating` / `newest` / `oldest` / `series_order`. Use only values from `metadata/config.sort_options` |
| `content_type` | `ebook` / `audiobook` |
| `provider` | Optional. The default is the configured provider |
| provider fields | Each `search_fields[].key` (Open Library: `title`, `author`). Can stand in for `query` |

Response:
`{books:[Book], provider, query, page, total_found, has_more, source_url?, source_title?}` **[live]**.

- `total_found` is often 0 even when results exist. Page by `has_more` **[live]**.
- Latency is 0.6–2.5 s against Open Library **[live]**.

Book fields:

- **Identity and text:** `provider`, `provider_id`, `provider_display_name`, `title`,
  `subtitle`, `authors[]`, `description`.
- **Identifiers and publishing:** `isbn_10`, `isbn_13`, `publisher`, `publish_year` (int),
  `language` (e.g. `"eng"`), `genres[]`.
- **Links and cover:** `source_url`; `cover_url` is relative (`/api/covers/<cache id>?url=<b64>`;
  fetch it with auth) or null; `cover_aspect` (`portrait`/`square`/null).
- **Display hints:** `display_fields[{label, value, icon}]`, e.g. a rating; `search_title`;
  `search_author`; `titles_by_language{}`.
- **Series:** `series_id`, `series_name`, `series_position` (float), `series_count`.
- **`library`:** `{ebook?: "owned"|"collection"|null, audiobook?: ...}`. Present only when
  the server's library check is on **[live]**. Colophon does its own matching (Phase 5
  matcher) and uses this only as a fallback hint.

Errors:

| Status | Message |
|---|---|
| 400 | "Either 'query' or search field values are required" **[live]** |
| 400 | "Unknown metadata provider: X" **[live]** |
| 503 | "Metadata provider 'hardcover' is not enabled" **[live]** |
| 503 | no provider configured **[source]** |

Other metadata routes:

- **Book detail:** `GET /api/metadata/book/<provider>/<provider_id>` returns the same Book
  shape **[live]**. Errors: 404 "Book not found"; 400 for an unknown provider **[live]**.
- **Covers:** `GET /api/covers/<id>?url=` returns image bytes and needs auth **[live]**.
- **Field options:** `GET /api/metadata/field-options?field=&query=` returns `{options:[]}`
  (autocomplete for dynamic fields) **[live]**; not used by Colophon.

## 4. Releases

### Search

`GET /api/releases` takes:

- **Required:** `provider`, `book_id`.
- **Optional:** `content_type`, `source`, `title`, `author`, `languages` (comma-separated),
  `expand_search`, `manual_query`, `indexers`.

Response:

```
{ "book": Book, "releases": [Release], "sources_searched": ["prowlarr", ...],
  "column_config": ReleaseColumnConfig | null, "search_info": {source: {search_type, total_results}},
  "errors"?: ["Source: message"] }
```

- **No sources enabled:** 200 with every list empty **[live]**. This holds even for a
  `request_book` user, because the policy gate only drops sources and there are none to drop.
- **Policy refusal:** if every enabled source is refused, 403
  `{"error":"Release listing not allowed by policy","code":"policy_requires_request"|"policy_blocked","required_mode":"request_book"|"blocked"}`
  **[source]**.
  - Do not rely on this; decide the mode first from `/api/request-policy` (§8).
- **Partial failure:** results plus `errors[]` **[source]**.
- **Total failure:** when every searched source fails and nothing is found, 503 with the
  first error **[source]**.
- **Missing parameters:** 400 "Parameters 'provider' and 'book_id' are required" **[live]**.
- **Duration:** the search is synchronous and capped by `release_search_timeout`
  (300 s budget, shared across sources). Use a request timeout of at least
  `release_search_timeout + 15` s.

Release fields **[source]**:

| Field | Notes |
|---|---|
| `source`, `source_id` | Both required to queue; `source_id` is opaque |
| `title` | |
| `format` | `epub`/`pdf`/`mobi`/`azw3`/…/null |
| `language` | ISO 639-1 or null |
| `size` | human string |
| `size_bytes` | int or null |
| `download_url`, `info_url` | |
| `protocol` | `http`/`torrent`/`nzb`/`dcc`/`soulseek` (open enum) |
| `indexer` | display name |
| `seeders` | int |
| `peers` | `"s/l"` string |
| `content_type` | |
| `extra{}` | Source-specific. Prowlarr: `publish_date, categories, indexer_id, files, grabs, author, book_title, indexer_flags, vip, freeleech`. Direct download: `preview, year, ...` |

`column_config` describes how the web UI lays out a source's table (`columns`,
`grid_template`, `supported_filters`, `cache_ttl_seconds`, …). Colophon ignores it except for
`supported_filters`.

### Queue a release

`POST /api/releases/download`, login required. The body is the Release object as returned,
plus:

- book context: `author`, `year`, `preview`, `series_name`, `series_position`, `subtitle`;
- release context: `content_type`, `language`, `search_mode: "universal"`;
- optional: `priority`, `request_id`, `on_behalf_of_user_id` (admin).

Results:

| Status | Body |
|---|---|
| 200 | `{"status":"queued","priority":0}` **[source]** |
| 400 | "No data provided" / "source_id is required" / "source is required" **[live]** |
| 403 | `{"error":"Download not allowed by policy","code":"policy_requires_request","required_mode":"request_book"|"request_release"}` **[live]** (`request_book` user), or `code:"policy_blocked"` |
| 500 | queue failure, e.g. "Prowlarr is unavailable. Enable and configure the source in Settings." **[live]** |

The response does not return the new task id. To find the task, match `source_id` against
the next `/api/status`: the task id equals `source_id` for every built-in source **[source]**.
If no task matches, match by title. Colophon records `source_id` when it queues.

## 5. Queue and status

### Routes

`GET /api/status` (login) returns seven buckets, each a map `task_id → Task` **[live]**
(empty) **[source]** (populated):

`queued, resolving, locating, downloading, complete, error, cancelled`

Task fields (`_task_to_dict`) **[source]**:

| Field | Notes |
|---|---|
| `id` | |
| `title`, `author` | |
| `format`, `size` | |
| `downloads` | |
| `preview` | relative cover URL |
| `content_type` | |
| `source`, `source_display_name` | |
| `priority` | |
| `added_time` | epoch float |
| `progress` | 0–100 float |
| `status` | |
| `status_message` | Free text; see below |
| `download_path` | |
| `user_id`, `username` | |
| `request_id`, `request_attempt_id` | |
| `retry_available` | |
| `reattached` | |
| `finished_at` | epoch float or null |

The `status_message` text depends on the stage:

- Downloads through an external client: `"42% (1.2 MB/s) - 3m left"` (`_build_progress_message`).
- HTTP sources: `"Bypassing protection..."`, `"Server busy, trying next"`, and the like.
- Failures: `"Download failed: ConnectionError"`.

**There is no structured speed or ETA field.** Colophon shows `status_message` verbatim. It
does not parse the text into numbers.

Non-admins see only their own tasks **[source]**. Downloads they queued directly keep the
real id (`source_id`). A download queued by an admin approving a request appears to the
requester as an opaque `dl_<hmac>` id; its `download_path` is reduced to a file name and links
are stripped from `status_message`. Cancel and retry accept the opaque id (`viewer_redaction.py`).

Other queue routes:

| Route | Response |
|---|---|
| `GET /api/downloads/active` | `{active_downloads:[task_id]}` **[live]** |
| `GET /api/queue/order` | `{queue:[...]}` **[live]** |
| `PUT /api/queue/<id>/priority`, `POST /api/queue/reorder` | admin ordering; not used |
| `GET /api/localdownload?id=` | streams the finished file (only in browser-download output mode); 404 "File not found" **[live]**; not used |

### State machine

```
queued → resolving → locating → downloading → complete
   │          │           │           └──────→ error
   └──────────┴───────────┴──────────────────→ cancelled / error
error | cancelled --(retry)--> queued
```

- `complete`, `error` and `cancelled` are terminal.
- `locating` covers "waiting for completed files" after an external client finishes. It can
  show `progress == 100` before `complete`.
- A task leaves `/api/status` once it is dismissed. Finished tasks then live on in the
  activity history (§6).
- When `/api/status` does not list a task Colophon is watching, check
  `/api/activity/snapshot`. That merges persisted terminal rows back into the `complete`,
  `error` and `cancelled` buckets.
- After a server restart, active tasks may come back with `reattached: true` **[source]**.

### Cancel and retry

**Cancel:** `DELETE /api/download/<id>/cancel` **[source]**.

| Status | Body |
|---|---|
| 200 | `{"status":"cancelled","book_id"}` |
| 404 | "Failed to cancel download or book not found" **[live]** |
| 403 | `{"error":"Forbidden","code":"download_not_owned"}` |
| 403 | `{"error":"Forbidden","code":"requested_download_cancel_forbidden"}` (a non-admin cancelling a download that fulfils a request) |

**Retry:** `POST /api/download/<id>/retry` **[source]**.

| Status | Body |
|---|---|
| 200 | `{"status":"queued","book_id"}` |
| 404 | "Download not found" **[live]** |
| 409 | "Download cannot be retried" (or a more specific message) |
| 403 | `requested_download_retry_forbidden` / `download_not_owned` |

Offer retry only when `retry_available == true`.

### Polling

Neither the web UI nor Colophon uses the WebSocket push (`/socket.io`). Colophon polls
`/api/status`:

- every 2 s while something is in flight;
- backing off ×1.5 to 30 s while nothing changes;
- stopped while the view is hidden or the app is in the background.

## 6. Activity (dismiss, history, clear)

| Route | Response |
|---|---|
| `GET /api/activity/snapshot` | `{status: <buckets incl. persisted terminal rows>, requests: [RequestRecord], dismissed: [{item_type, item_key}]}` **[live]** |
| `POST /api/activity/dismiss` | `{item_type:"download"|"request", item_key:"download:<task_id>"|"request:<id>"}` → `{"status":"dismissed","item":{item_type,item_key}}` **[live]**; 400 "item_key must be in the format download:<task_id>"; 404 "Download not found" **[live]** |
| `POST /api/activity/dismiss-many` | `{items:[...]}` **[source]** |
| `GET /api/activity/history?limit=&offset=` | `[{id, user_id, item_type, item_key, dismissed_at, snapshot:{kind, download|request}, origin, final_status, terminal_at, request_id, source_id}]` **[live]** |
| `DELETE /api/activity/history` | `{"status":"cleared","cleared_count":N}` **[live]** |

"Clear finished" in Colophon dismisses each terminal download, using `dismiss-many`.

## 7. Library check

- The server's library check (`LIBRARY_CHECK_CALIBRE_ENABLED` + `CALIBRE_LIBRARY_DB_PATH`, or
  ABS/Grimmory) fills `Book.library` **[live]**.
- The test server reads the CWA test library's `metadata.db` read-only, and "Pride and
  Prejudice" shows `{"ebook":"owned"}`.
- On the owner's server this may be off, so Colophon's own matcher is the source of truth
  (ISBN, then normalised title + author, from Phase 5).

## 8. Requests and approval

### Request policy

`GET /api/request-policy` (session) **[live]**:

```
{ "requests_enabled": true, "is_admin": false, "allow_notes": true,
  "allow_book_request_with_download": false,
  "defaults": {"ebook": "download", "audiobook": "download"},
  "rules": [{source, content_type, mode}],
  "source_modes": [{source, supported_content_types, browse_results_are_releases, modes:{ebook?: mode, audiobook?: mode}}] }
```

- **Modes:** `download | request_release | request_book | blocked`, from most to least
  permissive.
- **Admins and `auth_mode: none` bypass the policy entirely.** With the API key, `is_admin`
  is `true` **[live]**.
- **Resolution (server side):**
  1. Start from the content-type default (the ceiling).
  2. Look for a rule in this order: (source, type), (source, *), (*, type), (*, *).
  3. Cap the rule's mode at the ceiling. A source whose browse results are releases turns
     `request_book` into `request_release`.
- `source_modes[].modes` is already resolved for the current user, so Colophon reads it
  directly.
- **Colophon's book-level mode for a content type:**
  1. Admin: `download`.
  2. Else the most permissive mode among the *enabled* sources' `modes[type]`.
  3. If no source is enabled, `defaults[type]`.
- **Per release:** `modes[type]` of `release.source`:
  - `download` → queue;
  - `request_release` → request this release;
  - `request_book` → book request;
  - `blocked` → hide.

The test server's users exercise this:

- `reader`: defaults `download`.
- `requester`: per-user `request_book`, and every source reports `request_book` except
  sources whose results are releases, which report `request_release` **[live]**.

### Create a request

`POST /api/requests`:

```
{ "book_data": {title, author, content_type, provider, provider_id, year, preview, series_name?, series_position?, series_count?, subtitle?, source_url?},
  "release_data": Release | null,
  "note": "..." | omitted,
  "context": {"source": "*" | release.source, "content_type": "ebook", "request_level": "book" | "release"} }
```

Responses:

| Status | Body |
|---|---|
| 201 | RequestRecord **[live]** |
| 200 | `{kind:"download", status:"queued", priority, title, source, source_id, content_type}` when the policy is `download` and a release was given; the server queues it straight away **[source]** |
| 400 | "book_data must be an object" **[live]** |
| 400 | "Download policy requires a concrete release" (a `download`-mode user sending a book-level request) **[live]** |
| 400 | `policy_requires_download`, `policy_source_mismatch` **[source]** |
| 403 | "Policy requires book-level requests" (a release-level request under `request_book`) **[live]** |
| 403 | `requests_unavailable` (auth none / requests disabled), `policy_blocked`, `user_identity_unavailable` **[source]** |
| 409 | "Duplicate pending request exists for this title/author/content_type" **[live]** |
| 409 | `{code:"queue_failed"}` **[source]** |

Batch: `POST /api/requests/batch` takes `{requests:[...]}`; not used.

### RequestRecord

Fields **[live]**:

| Field | Values |
|---|---|
| `id` | |
| `user_id` | |
| `status` | `pending | fulfilled | rejected | cancelled` |
| `delivery_state` | `none | queued | resolving | locating | downloading | complete | error | cancelled` |
| `delivery_updated_at` | |
| `last_failure_reason` | |
| `source_hint` | `"*"` or source |
| `content_type` | |
| `request_level` | `book | release` |
| `policy_mode` | |
| `book_data`, `release_data` | |
| `note`, `admin_note` | |
| `reviewed_by`, `reviewed_at` | |
| `created_at`, `updated_at` | |
| `username`, `reviewer_username` | on some routes |
| `delivery_attempt_id` | |

### User routes

| Route | Response |
|---|---|
| `GET /api/requests?status=&limit=&offset=` | own requests, newest first **[live]**; 400 "Invalid request status: bogus" **[live]** |
| `DELETE /api/requests/<id>` | cancel own pending request → record with `status:"cancelled"` **[live]**; 409 "Request is already in a terminal state" **[live]**; 404 "Request not found" **[live]** |

### Admin routes

All return 403 "Admin access required" otherwise **[live]**.

| Route | Response |
|---|---|
| `GET /api/admin/requests?status=` | list with `username` **[live]** |
| `GET /api/admin/requests/count` | `{pending, total, by_status:{pending, fulfilled, rejected, cancelled}}` **[live]** |
| `POST /api/admin/requests/<id>/fulfil` | `{release_data?, admin_note?, manual_approval?}`. A book-level request needs `release_data` (the admin picks a release) or `manual_approval: true` (mark fulfilled without downloading); otherwise 400 "release_data is required to fulfil requests" **[live]**. A release-level request queues its own `release_data` **[source]** |
| `POST /api/admin/requests/<id>/reject` | `{admin_note?}` → record **[live]**; 409 if terminal **[live]** |
| `POST /api/admin/requests/<id>/reopen` | → record back to `pending` **[live]** |

### Colophon's approve flow

- Release-level request: Approve sends `fulfil` with no body changes.
- Book-level request: Approve offers "Approve without download" (`manual_approval: true`),
  or "Choose a release…" (release search for that book, then fulfil with `release_data`).

## 9. Version-specific notes (v1.8.0)

- `/api/releases` budgets the whole search against `release_search_timeout`. Older versions
  could hang behind a proxy.
- Proxy and OIDC auth, request policies, the activity history and multi-book packs
  (`/api/releases/inspect`, `PackPlan`) are all newer features. Colophon ignores packs.
- `/api/users/me/edit-context` uses camelCase keys, unlike every other route.
- Request routes check the session themselves. They do not use `login_required`.
- Requests created and then cancelled cannot be deleted. The spike leaves one cancelled and
  dismissed request (id 1) on the test server. The contract tests dismiss what they create.

## 10. Not exercised live (and why)

The test server has no release source. Configuring Prowlarr, Jackett, Newznab, IRC,
Soulseek, AudiobookBay, Libgen or Direct Download would mean querying piracy sources, which
the brief forbids. Shelfmark v1.8.0 has no "plain URL" or manual source that could fetch a
public-domain Gutenberg EPUB.

So the following are **[source]**, with synthetic fixtures:

- release results;
- a successful queue;
- progress in every state;
- cancel and retry success;
- download-mode request auto-queue;
- fulfilled requests and their delivery states;
- the file arriving in CWA's ingest folder.

The first run against the real server (see `docs/STATUS.md`) is where these get verified.
