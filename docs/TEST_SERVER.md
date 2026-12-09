# Local CWA test server

A disposable Calibre-Web-Automated **v4.0.8** server (`crocodilestick/calibre-web-automated:v4.0.8`) for the API spike, fixture recording and the contract suite. It is the only CWA server development may touch: never point scripts or the app at the owner's real server.

## At a glance

| | |
|---|---|
| URL | `http://127.0.0.1:18083` (loopback only) |
| Managed by | `devctl` (mac-mini-dev), service `colophon-cwa-test`, namespace `colophon`, opt-in |
| Container | `colophon-cwa-test`, label `com.jackabee.colophon=cwa-test`, no `--rm`, no restart policy |
| Data | Docker named volumes `colophon-cwa-config` (`/config`, app.db and settings), `colophon-cwa-library` (`/calibre-library`, metadata.db and book files), `colophon-cwa-ingest` (`/cwa-book-ingest`) |
| Docker | colima (`colima start`; do not change its configuration) |
| Credentials | untracked `.env.test` at the repo root |
| Settings | `test-server/cwa.env` (image, container, port, volume names) |

## Everyday use

```sh
colima status || colima start
devctl start colophon-cwa-test     # or: devctl start colophon
devctl status                      # colophon-cwa-test should read Running / Ready
devctl logs colophon-cwa-test      # container log
devctl stop colophon-cwa-test      # docker stop with a 45 s grace period; data kept
```

`devctl` runs `mac-mini-dev/bin/colophon-cwa.sh`, which only starts and stops the existing container. Readiness is "container running and `GET /login` returns 200", with up to ten minutes allowed for a cold start (the first boot of a fresh volume takes about a minute while CWA initialises the library). Start, stop and restart never delete volumes, reset data or seed.

## Accounts

All passwords are in `.env.test` (`CWA_*` variables).

| User | Roles | Purpose |
|---|---|---|
| `admin` | admin (all roles; bitmask 479) | Seeding, admin routes, owner of the seed shelves |
| `editor` | download, upload, edit, edit shelves, change password, viewer (350); no delete, no admin | The account the app should normally be tested with. E-reader address `editor-reader@example.invalid` |
| `probe` | download, viewer (258) | Created by the spike to test role denials and session behaviour |

**Login budget.** CWA rate-limits `POST /login` to 3 per minute and 40 per day per username. Scripts log in at most once per run, persist cookies in `.cache/cookies-<name>.txt` (MozillaCookieJar format) and record attempts in `.cache/login-attempts.json`; the shared helper (`spike/cwa.py`) refuses a third attempt in a minute or a 31st in a day. A successful login resets the server's counter. If the session cookies are deleted, the next run logs in once and saves new ones. The daily count survives a restart of the server container; when it is used up ("Too many sign-in attempts. Try again in N seconds"), wait for it to reset. Keep the User-Agent fixed: the server runs in "strong" session protection and a different User-Agent or client IP logs the session out and invalidates the remember-me cookie.

## The seed library

`test-server/seed.sh` (stdlib Python under `mise exec`) builds the library through the server's own routes, so the server state matches what real use produces. It is safe to re-run: it skips books, users, shelves and columns that already exist and re-applies all metadata, read state and shelf membership. It takes a few minutes on a fresh server.

Book files go to `test-server/books/` (gitignored; untrusted downloaded data, never commit). Sources: Project Gutenberg EPUBs and one TXT, plus generated files from `test-server/gen.py` (a PDF with a known text, minimal EPUBs).

36 books, chosen for variety:

- **Authors:** multiple books per author (Austen ×4, Doyle ×6, Twain ×3, Dickens ×3, Carroll ×2, Wells ×2, Kafka ×2), multiple authors on one book (The Federalist Papers; The Gilded Age), one lower-case Gutenberg title ("The war of the worlds"), the same work in two languages (Die Verwandlung / Metamorphosis).
- **Ingest routes:** 24 books uploaded through `/upload`, 8 dropped into the ingest folder (as the owner's Shelfmark would), the PDF uploaded and then reduced to PDF only.
- **Series:** Sherlock Holmes 1–6, Alice 1–2, a fractional index (Wells, "Scientific Romances" 1 and 1.5).
- **Formats:** EPUB everywhere; EPUB + TXT (Pride and Prejudice); EPUB + PDF (Frankenstein); PDF only (The Gettysburg Address).
- **Languages:** English, French (Candide is French + English), German (Die Verwandlung), Spanish (Don Quijote).
- **Metadata gaps:** two books without covers (A Modest Proposal, The Yellow Wallpaper), books without description, tags, publisher or identifiers.
- **Ratings:** whole and half stars (Gatsby 3.5). **Identifiers:** ISBN, goodreads, amazon, google on some books.
- **Authors with a comma (Phase 7):** two generated EPUBs, "The Souls of Black Folk (Comma Author Test)" by `Du Bois, W. E. B.` and "Comma Author Anthology" by `Martin Luther King, Jr. & Mark Twain & Du Bois, W. E. B.` (calibre stores `Du Bois| W. E. B.`; the comma author is shared by two books, next to an ordinary one). Authors are set through `/ajax/editbooks/authors` with `checkA=true`, so the stored names and author sort are what the web UI would produce.
- **Kobo (Phase 7, as on the owner's server):** Kobo sync on server-wide; the editor syncs selected shelves only (one private Kobo shelf with one book); admin and probe sync the whole library (CWA's default). Set by `seed.py` (`ensure_kobo`, then the shelf flag in `ensure_shelves`); recorded by `snapshot.py` under `kobo`. `test-server/kobo_sync_check.py` (run by `make test-contract`) calls the Kobo sync endpoint with the editor's device token and checks that adding a book to the shelf offers it to the device.
- **Mail:** SMTP is not configured; the editor has an `example.invalid` e-reader address, admin and probe have none (the owner's case: no SMTP and no address).
- **Tags:** many Gutenberg subject tags; one tag that contains a comma (`Holmes, Sherlock`, written directly into metadata.db because calibre's own API turns commas in tags into `;`).
- **Custom columns** (one of every type CWA exposes; Phase 5): `#mood` (enumeration Happy/Sad/Tense), `#readcount` "Times Read" (integer), `#genre` (text, multiple values), `#finished` (yes/no), `#price` (float), `#acquired` (date), `#notes` (comments, HTML), `#myrating` "My Rating" (rating), `#source` (text, single value). Ids 1–9 in that order (`custom_column_1` … `_9`). Dracula has a value in all nine; Pride and Prejudice in six; Frankenstein in Genre (two values) and Source. CWA never exposes series or composite columns, so none are seeded. `snapshot.py` records every book's custom column values.
- **Per-user state:** admin has read five books and archived Moby Dick; editor has read two.
- **Shelves:** admin's `Detective Fiction` (public, 6 books), `To Read`, `Favourites`; editor's `Editor Picks` and `Kobo Reading` (private, Kobo sync, Emma only); magic shelf `Doyle (magic)` plus five system magic shelves CWA creates itself.

Book ids are written to `.cache/seed-book-ids.json`. A book titled **"Colophon Spike Throwaway"** may also exist: the spike creates it for upload, delete and cover tests. Ignore or delete it.

**The spike changes the library** (edits, toggles, shelves, deletions, uploads). It restores what it touches where it can, but run `test-server/seed.sh` after a spike run before recording anything that depends on the seed state.

## Reset and reseed

```sh
test-server/reset.sh --yes          # stop, remove container and the three volumes, recreate empty container
devctl start colophon-cwa-test      # first boot initialises the library (about a minute)
test-server/seed.sh                 # users, columns, books, metadata, shelves
```

`reset.sh` refuses to act on a container that does not carry the `com.jackabee.colophon=cwa-test` label. It also clears the cookie jars in `.cache/`. A fresh server starts with CWA's published default admin login; `.env.test` holds it.

`test-server/create-container.sh` creates the container once (`docker create`, port `127.0.0.1:18083:8083`, `PUID/PGID=1000`, `TZ=Etc/UTC`, the three named volumes). Run it only when the container does not exist.

## Spike and fixtures

```sh
mise exec -- python spike/run_spike.py                 # all sections, about 80 s
mise exec -- python spike/run_spike.py auth shelves    # selected sections
```

Sections: auth, csrf, listbooks, bookdata, editbooks, editform, toggles, bulk, shelves, metadata, upload, covers, send, autocomplete, identity, customcols, admin, kobo, perf. Each writes redacted, pretty-printed responses and a `summary.json` to `Fixtures/cwa-4.0.8/<section>/`. Scratch output goes to `spike/out/` (gitignored). The `metadata` section calls the real metadata providers through the test server (outbound internet); the others stay local. The `auth` section deliberately trips the login rate limit for the `probe` user only.

## Settings switched on only during a test run (Phase 7, B3)

- **Reverse-proxy header login** stays **off** on the test server (as on the owner's). `test-server/header_login.py enable|restore|check` switches it on with the header `X-Colophon-User` and back; the previous values wait in `.cache/header-login-previous.json` until restored. `make test-contract` (check and the Swift header test) and `make test-ui` (the header-only UI test) switch it on and restore it on exit, also after a failure. If a run was killed, run `mise exec -- python test-server/header_login.py restore`.
- **SSO gateway stand-in**: `test-server/gateway_fixture.py` listens on `127.0.0.1:18085` in front of the test server: a request without its cookie is sent to its sign-in form on `localhost:18085` (another host name, as an SSO redirect is), any account name with the run's fixture password passes, and every path (covers, downloads, `/health`) needs the cookie. `POST /_gateway/expire` ends its sessions. `make test-ui` starts it for the run and stops it; it is not a devctl service and keeps no state.
- **Self-signed HTTPS stand-in**: `test-server/tls_fixture.py` serves `https://127.0.0.1:18086` in front of the test server with a throwaway self-signed certificate made at start (none is stored), and `POST /_tls/rotate` switches new connections to a second one. `make test-contract` starts it for the certificate checks and stops it.

# Local Shelfmark test server (Phase 6)

A disposable **Shelfmark v1.8.0** server (`ghcr.io/calibrain/shelfmark-lite:v1.8.0`, MIT) for the Shelfmark spike, fixtures, the `ShelfmarkClient` contract tests and the live Shelfmark UI test. Never point anything at the owner's Shelfmark.

| | |
|---|---|
| URL | `http://127.0.0.1:18084` (loopback only) |
| Managed by | `devctl`, service `colophon-shelfmark-test`, namespace `colophon`, opt-in (`mac-mini-dev/bin/colophon-shelfmark.sh`) |
| Container | `colophon-shelfmark-test`, label `com.jackabee.colophon=shelfmark-test`, no `--rm`, no restart policy |
| Data | named volume `colophon-shelfmark-config` (`/config`: users, settings, request history). It shares `colophon-cwa-ingest` (Shelfmark's download destination) and mounts `colophon-cwa-library` read-only, and **`colophon-cwa-config` read-only at `/auth`** (CWA's `app.db`, for CWA sign-in) |
| Auth | `AUTH_METHOD=cwa` (Phase 7, as on the owner's server): sign in with the CWA test server's accounts. The API key is still set here (the owner's server has none) so the key path keeps its tests |
| Settings | `test-server/shelfmark.env` (image, container, port, volumes) |
| Credentials | `.env.test`: `SHELFMARK_URL`, `SHELFMARK_API_KEY`, `SHELFMARK_ADMIN_*`, `SHELFMARK_READER_*`, `SHELFMARK_REQUESTER_*` |

**No release source is enabled, and none may be.** Torrent, Usenet, IRC, Soulseek and shadow-library "direct download" sources all stay off; nothing in this project searches them or downloads a book. Metadata comes from Open Library only (no key). As a result, release searches return empty lists, and the release → queue → ingest path is tested with fixtures (`Fixtures/shelfmark-1.8.0/source-derived/`) and the app's DEBUG stub server (`COLOPHON_UITEST_SHELFMARK=1`), not live.

Accounts are the CWA test server's (CWA sign-in; `test-server/shelfmark_setup.py` syncs them into Shelfmark and sets the policies):

| CWA user | Shelfmark role | Policy | Phase 6 name in scripts |
|---|---|---|---|
| `admin` | admin (CWA admin role) | bypasses the policy | admin |
| `editor` | user | may download directly | reader |
| `probe` | user | ebooks: request the book (every attempt becomes a request an admin approves) | requester |

Signing in to Shelfmark never spends CWA's login budget (Shelfmark checks `app.db` itself). The built-in accounts from Phase 6 (`SHELFMARK_ADMIN_USER`, `reader`, `requester`) are still in Shelfmark's users.db but cannot sign in under CWA auth. Requests stay enabled here so the request flow keeps its tests (the owner's server has them off). The API key acts as the first built-in admin. The spike left one request (id 1) cancelled and dismissed: v1.8.0 cannot delete requests. The contract tests create and cancel a request each run and leave nothing pending.

```sh
devctl start colophon-shelfmark-test
curl -s http://127.0.0.1:18084/api/health          # {"coordinator":"running","status":"ok"}
mise exec -- python spike/shelfmark_spike.py        # re-record live fixtures (redacted)
mise exec -- python spike/shelfmark_synthetic.py    # rewrite the source-derived fixtures
test-server/create-shelfmark-container.sh --recreate # rebuild the container only (env/mounts changed); volumes kept
test-server/reset-shelfmark.sh --yes                # DESTRUCTIVE: empty config volume, recreate the container
mise exec -- python test-server/shelfmark_setup.py  # after a reset or recreate: sync CWA users, policies, requests on
```

`create-shelfmark-container.sh` creates the container once; `reset-shelfmark.sh` refuses a container without the test label and never touches the CWA volumes. API reference: `docs/SHELFMARK_API_NOTES.md`.
