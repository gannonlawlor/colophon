# Local CWA test server

A disposable Calibre-Web-Automated **v4.0.8** server (`crocodilestick/calibre-web-automated:v4.0.8`) for the API spike, fixture recording and the contract suite. It is the only CWA server development may touch: never point scripts or the app at the owner's real server.

## At a glance

| | |
|---|---|
| URL | `http://127.0.0.1:18083` (loopback only) |
| Started with | `docker start colophon-cwa-test`. The owner's Mac uses a service manager, `devctl`, for the same container; where these documents say `devctl start\|stop\|restart`, use `docker` |
| Container | `colophon-cwa-test`, label `com.jackabee.colophon=cwa-test`, no `--rm`, no restart policy |
| Data | Docker named volumes `colophon-cwa-config` (`/config`, app.db and settings), `colophon-cwa-library` (`/calibre-library`, metadata.db and book files), `colophon-cwa-ingest` (`/cwa-book-ingest`) |
| Docker | any Docker engine |
| Credentials | untracked `.env.test` at the repo root (template: `.env.test.example`) |
| Settings | `test-server/cwa.env` (image, container, port, volume names) |

## First setup

```sh
cp .env.test.example .env.test       # the test accounts
test-server/create-container.sh      # once: the container and its three volumes
docker start colophon-cwa-test       # the first start initialises the library (about a minute)
test-server/seed.sh                  # accounts, books, metadata, shelves (a few minutes; downloads from Project Gutenberg)
```

## Everyday use

```sh
docker start colophon-cwa-test
docker logs -f colophon-cwa-test
docker stop -t 45 colophon-cwa-test  # data is kept
```

Ready means `GET /login` returns 200. Start, stop and restart never delete volumes, reset data or seed.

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
- **Ingest routes:** 24 books uploaded through `/upload`, 8 dropped into the ingest folder (as a download tool would), the PDF uploaded and then reduced to PDF only.
- **Series:** Sherlock Holmes 1–6, Alice 1–2, a fractional index (Wells, "Scientific Romances" 1 and 1.5).
- **Formats:** EPUB everywhere; EPUB + TXT (Pride and Prejudice); EPUB + PDF (Frankenstein); PDF only (The Gettysburg Address).
- **Languages:** English, French (Candide is French + English), German (Die Verwandlung), Spanish (Don Quijote).
- **Metadata gaps:** two books without covers (A Modest Proposal, The Yellow Wallpaper), books without description, tags, publisher or identifiers.
- **Ratings:** whole and half stars (Gatsby 3.5). **Identifiers:** ISBN, goodreads, amazon, google on some books.
- **Authors with a comma (Phase 7):** two generated EPUBs, "The Souls of Black Folk (Comma Author Test)" by `Du Bois, W. E. B.` and "Comma Author Anthology" by `Martin Luther King, Jr. & Mark Twain & Du Bois, W. E. B.` (calibre stores `Du Bois| W. E. B.`; the comma author is shared by two books, next to an ordinary one). Authors are set through `/ajax/editbooks/authors` with `checkA=true`, so the stored names and author sort are what the web UI would produce.
- **Kobo (Phase 7, as on the owner's server):** Kobo sync on server-wide; the editor syncs selected shelves only (one private Kobo shelf with one book); admin and probe sync the whole library (CWA's default). Set by `seed.py` (`ensure_kobo`, then the shelf flag in `ensure_shelves`); recorded by `snapshot.py` under `kobo`. `test-server/kobo_sync_check.py` (run by `make test-contract`) calls the Kobo sync endpoint with the editor's device token and checks that adding a book to the shelf offers it to the device. `test-server/kobo_token.py` prints the editor's Kobo token (read from the "Create/View" page with the stored session, never regenerated); `make test-ui` passes it to `ReaderTests`, which plays the Kobo by reading and writing Emma's reading state, restores Emma's previous position afterwards, and leaves the KEPUB format it caused for `uitest_cleanup.py` to delete.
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
docker start colophon-cwa-test      # first boot initialises the library (about a minute)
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

## Other CWA versions: the version matrix (release plan 1.1)

The results and the support policy they decided are in `docs/COMPATIBILITY.md`. The tooling:

```sh
make test-matrix                         # every tag in test-server/matrix-versions.txt, then 4.0.8 (about 15 minutes a version)
make test-matrix VERSIONS=v4.0.9         # one new CWA release: up, seed, the whole contract suite, remove
make test-contract CWA_VERSION=v4.0.7    # the contract suite against a matrix server that is already up and seeded
test-server/matrix.sh up v4.0.7          # create/start one (pulls the image), then: seed, env, down, remove, list
```

**Checking a new CWA release** is one command: `make test-matrix VERSIONS=<tag>` (the Docker Hub tag, for example `v4.0.9`). It pulls `crocodilestick/calibre-web-automated:<tag>`, starts a fresh server on its own port, seeds the test library, runs every step of `make test-contract` against it without stopping at the first failure, prints the failed steps and removes the server again. The log is `.cache/matrix/<tag>-check.log`. `KEEP=1` keeps the server for a closer look (`test-server/matrix.sh remove <tag>` afterwards). If it passes, add the tag to `matrix-versions.txt` and to `ServerVersion.testedVersions`, and a row to `docs/COMPATIBILITY.md`.

**NextGen and Calibre-Web** use the same commands with the tags `ng-v<version>` and `cw-<version>` (`make test-matrix VERSIONS="ng-v4.1.121 cw-0.6.28"`); the image names are in `test-server/cwa.env`. The Calibre-Web server gets its library and settings from the seed as well; steps that need a CWA-only feature expect its absence there. After any change to a route or parser, run all four: `make test-contract`, these two and `v5.0.0`.

**CWA 5** (`make test-matrix VERSIONS=v5.0.0`) has no pages for the scripts to read: `spike/cwa.py` notices it (`CWA.api5`) and the scripts then go through `test-server/api5.py`. The seed turns personal libraries off, so every account sees all 35 books. UI tests against a matrix server: `CWA_VERSION=v5.0.0 scripts/test-ui.sh -only-testing:…`.

- **Isolation.** Each version gets the container `colophon-cwa-matrix-<tag>` (label `com.jackabee.colophon=cwa-matrix`), the volumes `colophon-cwa-matrix-<tag>-config|library|ingest` (same label), its own port on 127.0.0.1 (from `matrix-versions.txt`; 18099 for an unlisted tag) and its own cache directory `.cache/matrix/<tag>/` for sessions, login attempts and saved state. The everyday server, its volumes and its sessions are never touched: `matrix.sh` refuses `colophon-cwa-test` and its port, and stops or deletes only containers and volumes with the matrix label. No `--rm`, no restart policy, not a devctl service: a matrix server lives for one run.
- **An upgraded server.** `MATRIX_INSTANCE=upg MATRIX_PORT=18111 test-server/matrix.sh upgrade v4.0.8 v5.0.0` starts and seeds the first version, then starts the second on the same volumes. Use the same two variables for `env` and `remove`, and for `scripts/test-contract.sh`.
- **How the scripts find it.** `matrix.sh env <tag>` prints the variables the tooling reads: `COLOPHON_CWA_URL` (overrides `CWA_URL` from `.env.test` in `spike/cwa.py`), `COLOPHON_CWA_CONTAINER` (the container `docker exec` targets), `COLOPHON_CACHE_DIR` (the Python helpers' cache) and `CWA_CONTRACT_CACHE_DIR` (the Swift contract suites' cache). `scripts/test-contract.sh` sets them itself for `CWA_VERSION=<tag>`, and passes the tag to the Swift suites as `CWA_CONTRACT_VERSION` (the version `/health` must report).
- **Seeding a fresh server.** `seed.py` creates the `editor` and `probe` accounts (the Phase 0 spike made `probe` on the everyday server). `matrix.sh up` gives the ingest folder to CWA's `abc` user (CWA 3.x leaves a fresh volume root-owned; a real deployment bind-mounts a folder owned by `PUID`), and `matrix.sh seed` restarts the server after seeding: the seed's direct `metadata.db` writes leave stale custom-column values in a running CWA (a `TypeError` on Dracula's edit page), as the everyday server needed once too.
- **Login budget.** Each fresh server has its own (3 a minute, 40 a day per account); a check signs each account in about once per suite step.
- **Reading a failure.** Before blaming a version, check the server for these two CWA states.
  - *The "prepared" state* (API_NOTES §7): `checkT=false` recomputes the title sort, and an
    identifier left out of the form is not removed. It follows an admin delete of a
    just-uploaded book, which the upload suite does, so a repeat run on the same server can hit
    it. Restart the server (`docker restart colophon-cwa-matrix-<tag>`, or
    `devctl restart colophon-cwa-test`) and run again.
  - *A stale ingest marker.* A restart during an ingest leaves
    `/tmp/cwa_ingest_processing/<hash>.processing` in the container. CWA 4.0.8 then blocks every
    duplicate scan ("Manual full scan blocked while ingest is active"), and the upload suite's
    duplicates flow fails. Seen on the everyday server on 2026-12-10, from a restart at
    01:39:45 UTC six seconds after an upload began. When no ingest process runs and the ingest
    folder holds only `*.failed.json`, remove the marker:
    `docker exec -u abc <container> rm /tmp/cwa_ingest_processing/<hash>.processing`.
- **Disk.** Each image is 2.3–2.8 GB inside colima (40 GB disk, shared with other projects). `matrix.sh remove` keeps the image; `MATRIX_REMOVE_IMAGES=1 make test-matrix` deletes each image after its check (never the everyday server's).

## Large libraries: the sync benchmark (release plan 1.4)

Results and method: `docs/PERFORMANCE.md`.

```sh
make bench-sync                                   # 20,000 books on a matrix server of its own (instance "bench", port 18190), removed afterwards
KEEP=1 make bench-sync                            # keep the server, then grow it:
KEEP=1 make bench-sync BENCH_BOOKS=50000
MATRIX_INSTANCE=lgl MATRIX_PORT=18142 KEEP=1 BENCH_FILTER=firstFullSync scripts/bench-sync.sh   # one benchmark, your own instance and port
```

- `test-server/biglib.py load` adds generated books through calibre's library API inside the container (about 130 books a second; 20,000 take 285 MB on the volume). `biglib.py users` creates the editor; `biglib.py change --add 5 --edit 3` uploads five books and retitles three, for the quick-sync-after-changes measurement.
- The whole suite runs a first full sync (with a second client reading a page every second), an interrupted sync and its resume, then `quickSyncAfterChanges`. At 20,000 books it takes about 50 minutes, mostly the server answering one `/ajax/book` per book; at 50,000 the first full sync alone takes 45 minutes.
- Each run appends one JSON line per benchmark, with the server's CPU per sync phase, to `.cache/bench/results.jsonl`.

## Library shapes (release plan 1.5)

Results: `docs/COMPATIBILITY.md` "Library shapes". On a matrix server of its own, after the usual seed:

```sh
export MATRIX_INSTANCE=shapes MATRIX_PORT=18143
test-server/matrix.sh up v4.0.8 && test-server/matrix.sh seed v4.0.8
eval "$(test-server/matrix.sh env v4.0.8)"
mise exec -- python test-server/shapes.py seed               # 325 shape books, two custom columns, the restricted account
mise exec -- python test-server/record_shapes_fixtures.py    # re-record Fixtures/cwa-4.0.8/shapes/ (anonymous browsing off)
mise exec -- python test-server/shapes.py anon on            # anonymous browsing on (restarts CWA); then:
mise exec -- python test-server/record_shapes_fixtures.py anon
eval "$(mise exec -- python test-server/shapes.py accounts)" # CWA_CONTRACT_RESTRICTED_* for the contract suite
(cd Packages/CWAClient && CWA_CONTRACT_SHAPES=1 CWA_CONTRACT_URL="$CWA_URL" CWA_CONTRACT_USER="$CWA_EDITOR_USER" \
  CWA_CONTRACT_PASSWORD="$CWA_EDITOR_PASSWORD" CWA_CONTRACT_CACHE_DIR="$COLOPHON_CACHE_DIR" \
  mise exec -- swift test --no-parallel --filter CWAShapesContractTests)   # after: set -a; . ./.env.test; set +a
test-server/matrix.sh remove v4.0.8
```

The restricted account's password is generated by `shapes.py` and kept in the server's cache
directory (`shapes-accounts.json`, mode 600), never in the repository. `shapes.py` refuses any
container without the matrix label.

## Sign-in gateways (release plan 1.9)

`test-server/gateways/` holds fixtures that put real gateways (Authelia, and later authentik,
oauth2-proxy, HTTP Basic) in front of a matrix CWA of their own (`MATRIX_INSTANCE=gw`, port
18120). See `test-server/gateways/README.md`; results are in `docs/COMPATIBILITY.md`.

## Settings switched on only during a test run (Phase 7, B3)

- **Reverse-proxy header login** stays **off** on the test server (as on the owner's). `test-server/header_login.py enable|restore|check` switches it on with the header `X-Colophon-User` and back; the previous values wait in `.cache/header-login-previous.json` until restored. `make test-contract` (check and the Swift header test) and `make test-ui` (the header-only UI test) switch it on and restore it on exit, also after a failure. If a run was killed, run `mise exec -- python test-server/header_login.py restore`.
- **SSO gateway stand-in**: `test-server/gateway_fixture.py` listens on `127.0.0.1:18085` in front of the test server: a request without its cookie is sent to its sign-in form on `localhost:18085` (another host name, as an SSO redirect is), any account name with the run's fixture password passes, and every path (covers, downloads, `/health`) needs the cookie. `POST /_gateway/expire` ends its sessions. `make test-ui` starts it for the run and stops it; it is not a devctl service and keeps no state.
- **Self-signed HTTPS stand-in**: `test-server/tls_fixture.py` serves `https://127.0.0.1:18086` in front of the test server with a throwaway self-signed certificate made at start (none is stored), and `POST /_tls/rotate` switches new connections to a second one. `make test-contract` starts it for the certificate checks and stops it.
