# Status

| Phase | State | Notes |
|---|---|---|
| 0 API spike and fixtures | done 2026-12-09 | Against a local CWA v4.0.8 test server, not the owner's server. Reference: `docs/API_NOTES.md`. Fixtures: `Fixtures/cwa-4.0.8/`. Server: `docs/TEST_SERVER.md`. |
| 1 Foundation | not started | |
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
