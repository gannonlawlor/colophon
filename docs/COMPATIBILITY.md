# CWA version compatibility (release plan 1.1 and 1.2)

Colophon is developed against CWA v4.0.8, the version the owner runs. This page records what
other CWA releases do with the same seed library and the same contract suite. Each run used a
short-lived local server (`test-server/matrix.sh`, docs/TEST_SERVER.md "Other CWA versions").
To check a new release, run `make test-matrix VERSIONS=<tag>`.

Matrix run: 2026-12-10, on images `crocodilestick/calibre-web-automated:<tag>`; 4.0.6 rerun on
2026-12-11 (four fresh servers; the last passed every step).

## CWA 5 (2026-12-30)

CWA 5.0.0 (`v5.0.0`) passed every step of the contract suite: **tested**. It has a new JSON API in place
of the pages, which the client uses there (`docs/API_NOTES.md` §18). What a user notices compared with 4.0.8:

- Add Format is not offered: the server has no way to add a file to an existing book.
- The app shows the library the account has as its own on the server. There is no switch between libraries.
- For an account without the edit role, the first sync after each start of the app reads each book on its own, so it is slower in a large library.
- With header-only sign-in, feeds are not available (as on NextGen).

A server upgraded from 4.0.8 with the seeded library and accounts (`matrix.sh upgrade v4.0.8 v5.0.0`) passed every step too.

Not checked: several libraries, LDAP and OAuth sign-in, gateways.

## Other servers of the family (2026-12-30)

The same seed library and contract suite on the two other servers Colophon supports. What each
does differently, and what the client does about it, is in `docs/API_NOTES.md` §16 and §17.

| Server (matrix tag) | Sign-in | Sync | Browse | Edit pipeline | Shelves | Upload | Send | Kobo | Admin | Covers, identifiers | Policy |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Calibre-Web-NextGen 4.1.121 (`ng-v4.1.121`) | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | tested |
| Calibre-Web 0.6.28 (`cw-0.6.28`) | ⚠️ 1 | ✅ | ⚠️ 2 | ✅ | ⚠️ 3 | ✅ | ✅ | ⚠️ 4 | — 5 | ⚠️ 6 | tested; read-only until opted in where the version is hidden (every account but an administrator's) |

1. With strong session protection a change of network ends the session; the app signs in again.
2. The date added of an edited book is that of a newer neighbour; the order is right.
3. No magic shelves on the server.
4. The device sync works. The app does not open the token page (it can convert the library), so the token is pasted.
5. The server has none of CWA's admin tools.
6. Covers are re-encoded by the server; a missing cover shows its generic picture.

Calibre-Web was run in both of its themes (standard and caliBlur). Not checked on either server: LDAP and OAuth sign-in, a server
behind a gateway, Google Drive libraries, and the UI tests (they run against CWA 4.0.8). Refused:
CWA 3, and Calibre-Web before 0.6.28 (not recognised).

## Releases around 4.0.8

| Tag | Released | Notes from the release (relevant to Colophon) |
|---|---|---|
| v4.0.8 | 2026-09-28 | Kobo and ingest fixes. Same digest as `latest`. No later 4.x release exists; only `dev-*` tags. |
| v4.0.7 | 2026-09-27 | Security fixes |
| v4.0.6 | 2026-02-04 | (4.0.7's security fixes include role checks on CWA's job routes: see e below) |
| v4.0.5 | 2026-02-02 | Skips ImageMagick for JPEG covers, so covers are stored as sent |
| v4.0.4 | 2026-02-01 | Fixes for the Add to Shelf and Remove from Shelf buttons |
| v4.0.3 | 2026-01-31 | OPDS magic-shelf routes; book details page redesign |
| v4.0.0–4.0.2 | 2026-01-29/30 | First 4.x releases |
| V3.1.4 | 2025-08-12 | Last 3.x release (3.x tags use a capital V) |
| V3.0.4 | 2025-02-11 | |

## Results

✅ means every contract test in that area passed. ⚠️ means the area works with the differences
listed below. ❌ means the area does not work, or works differently in a way Colophon would get
wrong. "—" means not run.

| Version | Seed | `/health` | Sign-in | Sync | Browse | Edit pipeline | Shelves | Upload | Send | Kobo | Admin | Metadata (covers, identifiers) | Policy |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| v4.0.8 | ✅ | 200 ok | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | tested |
| v4.0.7 | ✅ | 200 ok | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | tested |
| v4.0.6 | ✅ | 200 ok | ✅ | ✅ | ✅ | ✅ n | ✅ | ✅ | ✅ | ⚠️ o | ⚠️ e | ✅ | tested (since 2026-12-11) |
| v4.0.0 | ⚠️ ¹ | 200 ok | ⚠️ a | ✅ | ⚠️ b | ⚠️ c | ⚠️ b | ❌ d | ✅ | ✅ | ❌ e | ⚠️ f | read-only until opted in |
| V3.1.4 | ⚠️ ² | **503 degraded** g | ❌ h | ✅ | ⚠️ a | ❌ c | ❌ i | ❌ j | ⚠️ k | — l | ❌ m | ❌ f | refused |
| v4.0.1–4.0.5, V3.0.4 | — | — | — | — | — | — | — | — | — | — | — | — | (as their series) |

¹ The seed needed the add-format workaround (d). ² The seed needed five workarounds (see "Seeding").

"Sync" is the LibrarySync write self-check: one small change, verified and undone, with the
library snapshot unchanged afterwards. It passed on every version that was run.

### Known differences

- **a. Book page details (browser sign-in fallback).** Before 4.0.3 the book page has no
  `data-uuid`, so `BookPageParser.details` returns nil. Only a browser sign-in whose OPDS feeds
  are blocked uses this fallback. Server difference; needs a uuid source other than the page
  (for example, matching against OPDS) to support it.
- **b. Magic shelves.** 4.0.0 has magic shelves in the web UI, but no OPDS magic-shelf index
  (added in 4.0.3). The capability probe reads the redirect to the trailing-slash path as absent,
  and `shelfIndex(.magic)` returns no shelves (fixed in this branch; before the fix, shelves
  failed). The sidebar still lists the magic shelves, so the HTML and OPDS shelf lists differ.
  Server difference.
- **c. Single-field edit routes.** 4.0.0 and 3.1.4 have no `/ajax/editbooks/rating` (4.0.6 has
  it); the server answers "Parameter not found", translated in German. Colophon reports it as a rejected
  change, so nothing is written wrongly. A server difference: supporting it would need rating
  through the full edit form.

  The 4.0.0 run had more edit failures, which this run cannot pin on 4.0.0:
  - custom-column edits answered 500;
  - one full-form edit failed with `UNIQUE constraint failed: books_authors_link`;
  - `checkT=false` recomputed the title sort;
  - an identifier left out of the form was not removed.

  The last two are exactly the CWA state that API_NOTES §7 records (the "prepared" state). The
  final 4.0.8 verification of this branch hit it too: the German step failed the same way, right
  after the upload suite's admin delete. After `devctl restart colophon-cwa-test`, the full
  4.0.8 run passed. The 4.0.0 server had been through such a delete before its rerun and was not
  restarted. Every one of these failures surfaced as a rejected or unverified change, because the
  pipeline reads each change back. A 4.0.0 run on a freshly restarted server would show which,
  if any, belong to 4.0.0.
- **d. Upload.** On 4.0.0, adding a format to an existing book creates a stray new book
  (`format_<id>_…`). Duplicate auto-resolution also deleted the contract's own throwaway
  duplicate. Server bugs. On 3.1.4, uploads are off server-wide by default
  (`config_uploading=0`), the duplicates route answers 405, and an admin route answers 500.
- **e. Admin.** 4.0.0 and 4.0.6 answer 500 on `/convert-library-status` on a freshly seeded
  server (4.0.7 and 4.0.8 answer). Cause, from 4.0.6's source (`cps/cwa_functions.py`
  `get_status`): the route opens `/config/convert-library.log` without checking that it exists,
  and the file is only written by a library conversion, so every server that never ran one
  answers 500. On 4.0.6 the route also has no login or admin check (nor do
  `/convert-library-cancel` and the other job routes of that blueprint), so the editor gets the
  same 500 instead of 403; 4.0.7 added `@login_required_if_no_ano @admin_required` and the
  missing-file fallback. Only the admin screen's job status reads it, and it shows "Not
  Reported" with an explanation for a route that fails (`AdminModel`); non-admins never see the
  screen. The contract test expects exactly this below 4.0.7. 3.1.4 has none of the CWA admin
  routes the client probes.
- **f. Covers.** Before 4.0.5 an uploaded JPEG is re-encoded, so it is not stored byte for byte
  and restoring the original cover is not byte-exact. On 3.1.4 a missing cover returns a
  placeholder image instead of an error, and a local cover URL is not refused the same way.
  Server difference.
- **g. `/health` on 3.1.4** always answers 503 `degraded`: it joins the library path and
  "metadata.db" without a slash. The body still names the version, so the client now accepts a
  503 `/health` that has JSON (`ResponseClassifier`, `AddressProbe`) and can say why it refuses
  the server. Server bug.
- **h. Session protection on 3.1.4.** A write from a changed user agent is redirected to
  `/login`, the original client is signed out too, and a remembered session does not survive the
  change. This differs from API_NOTES §1.4. Password, header and TLS sign-in otherwise passed.
- **i. Shelves on 3.1.4.** There are no magic shelves. The sidebar links have no `title`
  attribute (the seed reads the link text instead), and the public-shelf check in German found
  no public shelf.
- **j. Upload on 3.1.4:** see d.
- **k. Send on 3.1.4.** In German, `classifySendRefusal` did not recognise "mail not
  configured". Server text difference.
- **l. Kobo on 3.1.4.** `test-server/kobo_sync_check.py` finds the shelf through the 4.x sidebar
  markup and stopped before testing anything. This is a test that assumes 4.x, not a result.
- **m. Edit role on 3.x.** The 3.x layout has no `cwaUserData.canEditBooks`. The client now
  reads the role from the book page's Edit button (`id="edit_book"`) when the layout flag is
  missing.

- **n. 4.0.6, the "two files" change (explained, fixed in the app).** In the first matrix run The
  Great Gatsby ended `everySingleFieldRouteRoundTrips` with two files. CWA up to 4.0.6 (and 3.x)
  converts every book to KEPUB whenever the Kobo "Create/View" token page is rendered
  (`cps/kobo_auth.py`; gone in 4.0.7), and the app used to open that page to read the token.
  `koboAuthToken()` now refuses below 4.0.7 (`KoboSyncError.tokenPageChangesLibrary`; the user
  pastes the token in Settings → Reading). Reruns on 2026-12-11, each on a fresh server:
  - run 1: seed failed (this Mac's TLS interception broke the Gutenberg download; the books are
    now taken from the local cache, nothing to do with 4.0.6);
  - run 2: every write step passed; two failures, both explained below (o, and the admin route e);
    no "Permission denied" this time;
  - run 3: invalid (the harness compiled a half-edited source file);
  - run 4: everything passed except the editor's call of the job status route (e);
  - run 5: **every step passed** (English, write self-check with the snapshot unchanged,
    German, header sign-in, TLS, Kobo device sync, session protection, UploadKit/admin).

  The "Permission denied" on the upload test's admin delete, seen once in the run cut short by
  the disk incident, did not come back in four runs; the library volume is owned by `abc`
  throughout (`find /calibre-library ! -user abc` prints nothing). It is most likely a casualty of
  the failing disk at the time; it is not reproducible.
- **o. Kobo on 4.0.6.** Two differences, neither caused by the app:
  - CWA allows 3 failed Kobo token checks a minute per address and resets the count only on a
    successful check (same code in 4.0.8). Without a token (below 4.0.7 the suite does not open
    the page) the English and German refusals can fall in one minute, and the server answers
    429. The contract test waits out the window once.
  - A Kobo device's `/v1/library/sync` on 4.0.6 stores a KEPUB conversion for every synced book
    that has an EPUB and no KEPUB (`cps/kobo.py` 281: `helper.convert_book_format(…, 'EPUB',
    'KEPUB')`); 4.0.8 converts on the fly instead and stores nothing. In the run, the Kobo check
    added a KEPUB to the two books on the editor's Kobo shelf. The app never calls that route
    (only a Kobo device does), and Send To → Kobo only puts a book on the Kobo shelf; on 4.0.6
    the device's next sync then adds the KEPUB to the library. That is the server's normal Kobo
    behaviour on that version, recorded here so a changed file count is not mistaken for an
    edit.

### Test bugs found and fixed (not server differences)

- `CWAWriteContractTests.shelfLifecycle` matched a shelf by id only. On a fresh server a magic
  shelf can have the same id as the new regular shelf. The test now matches kind and id.
- The capability test's "no POST" check counted the suite's own first sign-in on a fresh server.
- Version expectations in the contract suites now come from `CWA_CONTRACT_VERSION`.
- `scripts/test-contract.sh` now fails a step whose Swift suites skipped for want of a server.
  The TLS suite's own skip counts only in the TLS step. On 3.1.4 they had
  skipped silently, because `isAvailable` required `/health` to answer 200.

### Seeding other versions

`test-server/seed.py` works on every version that was run. It falls back:

- to the full edit form when the rating route is missing;
- to a direct `has_cover=0` update when a local cover URL is refused;
- to the sidebar link text for shelf names;
- past missing magic shelves;
- to `calibredb add_format` when an uploaded format turns into a stray book (4.0.0).

A fresh matrix server also needs the ingest folder owned by `abc` (`matrix.sh up` does this),
and the `probe` account, which the seed now creates.

## Library shapes (1.5)

Libraries other people have that the seed library does not: each shape has a reproducible case on
a disposable CWA 4.0.8 server (`test-server/shapes.py`, docs/TEST_SERVER.md "Library shapes"),
recorded answers with parser tests (`Fixtures/cwa-4.0.8/shapes/`, `LibraryShapesTests`), and,
where the server's behaviour matters, a contract test (`CWAShapesContractTests`,
`CWA_CONTRACT_SHAPES=1`). Checked on 2026-12-11.

| Shape | What CWA does | What Colophon does | Tests |
|---|---|---|---|
| Comma tags at scale (300 books, tags such as "Fiction, Historical" next to "Fiction" and "Historical") | The listing joins tags with "," (no space); OPDS and `/ajax/book` give each tag whole. Calibre's own API stores a comma in a tag as ";", so comma tags come from CWA's web editor | The listing's string is split and ", " glued back; the OPDS pass then stores the exact tags (it ran 1,000 s earlier than the details pass did before 1.4). All 300 agree between OPDS and the listing. The full-form save still refuses a book with a comma tag (it would split it) | `commaTagsAtScale`, `commaTagsStayWholeInEverySource`, `theOPDSPassKeepsTagsWithCommasWhole` |
| Authors and series with punctuation (O'Brien, Flann; J. R. R. Tolkien & bell hooks; ¿Quién Soy?; series with "/", ":", quotes, "#1", index 0, 1.5 and 100) | A comma inside an author's name is stored and sent as "\|" by the listing, OPDS and the download's file name; `/ajax/book` and the pages send ",". Series names come through as typed | Authors read back with their comma; "&" separates authors; series names and indexes exact | `punctuationInAuthorsAndSeries`, `CommaAuthorTests` |
| Every custom column type | The nine types CWA edits (text, multiple text, enumeration, yes/no, integer, decimal, rating, date, long text) are in the listing, the edit form and the single-field route. **Series-like and composite columns are hidden everywhere** (`cc_exceptions` in CWA's db.py): no page, feed or route shows or writes them | The nine are shown, filtered and edited (round trip and clearing per type). The two hidden types cannot be shown; a full-form save leaves them untouched in metadata.db | `everyColumnTypeRoundTripsAndClears` (seed), `seriesAndCompositeColumnsAreInvisible`, `aFullFormSaveLeavesHiddenColumnsAlone` |
| CBZ, CBR, PDF | Listed with their format; covers when calibre has one (CBZ with a cover image); downloads with `application/vnd.comicbook+zip` / `-rar` and the book's file name | Listed and shown with formats and covers. **Read** opens EPUB, KEPUB and PDF in the reader; a CBZ- or CBR-only book has no Read button (Readium is not set up for comics) and is downloaded from Formats and opened in another app through the share sheet | `downloadsOfEveryShape`, `comicsPDFsAndManyFormats` |
| Non-Latin text (Japanese, Chinese, Korean, Russian, Greek, Arabic, Hebrew; one title composed and one decomposed) | Sent as stored; a decomposed (NFD) title stays decomposed. Download names keep the script (`filename*=UTF-8''…`) | Shown as sent; right-to-left titles follow the system's bidi layout. Sort uses the device's localized comparison, which puts the two accent forms together. Search matches decomposed and composed accents alike and folds Latin and Cyrillic case. **Fixed:** words inside Chinese and Japanese titles were not found (the full-text index treats an unspaced run as one word); they are now matched as substrings. **Fixed:** a long non-Latin title could make a file name over the file system's 255 bytes, so its download failed; names are cut to 200 bytes. Known limit: Greek must be searched with its accents. The library has no section index (A–Z scrubber) in any script | `NonLatinTextTests`, `nonLatinTitlesArriveUnchanged`, `downloadNamesKeepNonLatinText`, `longFileNamesAreCutToFitTheFileSystem` |
| A restricted account (viewer role only; one tag denied) | The listing and OPDS leave out the two books with the denied tag; downloads answer 403. **`/ajax/book` still returns a hidden book's details** to that account (a CWA gap; Colophon only asks for books the listing showed) | Signs in and syncs 2 fewer books. **Fixed:** the account read as able to download, because the sidebar's "Downloaded Books" link (`/download/stored/`) counted as a download link; Read and Download then failed with 403. Editing, upload and admin are off | `aRestrictedAccount`, `restrictedAccountSeesFewerBooksAndCannotDownload`, sign-in UI smoke test as `restricted` |
| Anonymous browsing on, signed in or not | `/ajax/listbooks` and `/me` still redirect a request without a session to sign-in. OPDS and `/ajax/book` answer a request without credentials as Guest (200) but refuse a wrong password (401). HTML pages (`/`, `/book/<id>`) show the Guest's view to a lost session | Colophon always signs in; it has no guest mode. A lost session is still noticed at the listing, which every sync reads first, and the client never sends a Basic route without credentials. **Fixed:** a shelf page that redirects (a lost session, or a shelf made private) was read as an empty shelf; it is now an error, so local shelves are kept. Sign-in and the first sync pass for the editor and the restricted account with anonymous browsing on | `theListingNeverAnswersWithoutASession` (both settings), `anonymousBrowsingStillSendsLostSessionsToSignIn`, `aShelfPageThatRedirectsIsNotAnEmptyShelf` |
| No cover, no author, a 593-character title, ten formats, a 300 KB description | No cover: `has_cover` 0. No author: calibre files the book under "Unknown". The long title is sent whole; CWA cuts it in the download's file name. Ten formats all listed. The description is sent whole | Generated cover; "Unknown" as the author (the Needs Attention list flags it); the title is cut to two lines in the grid and the list (more at accessibility sizes) and shown whole on the detail screen; every format offered for download; the description is cut to 200,000 characters and renders in 0.07 s | `oddBooks`, `comicsPDFsAndManyFormats`, `aHugeDescriptionIsCutAndStaysQuick` |

## Support policy (1.2)

- **Tested: 4.0.6, 4.0.7, 4.0.8 and 5.0.0** (`ServerVersion.testedVersions`). Each passed every step of
  the contract run on a freshly seeded server (4.0.6 on 2026-12-11, with the differences e and o
  above, which the app handles or which do not involve it). Editing is available at once.
- **Other 4.x and 5.x: read-only until the owner opts in** (`.untested`), as before. The evidence
  supports this. On 4.0.0
  reading and syncing work, while several writes are rejected. Because
  every write is read back, those rejections show up as failed changes instead of silent damage.
  Opting in runs the write self-check first, as before.
- **3.x and earlier: refused** (`.unsupported`). Sign-in, session behaviour, shelves, upload and
  admin all differ, and `/health` reports the server as degraded.
- **Next major (6.x): refused** until it is run through the matrix.

The wording comes from one place, `ServerSupport` ("tested with CWA 4.0.6, 4.0.7, 4.0.8 and 5.0.0, …"), and is used
by the connection screen, Settings → Editing and the plain-HTTP summary.

## Gateways (1.9)

Sign-in gateways and reverse proxies tested in front of a local CWA v4.0.8 (fixtures under
`test-server/gateways/`, all on 127.0.0.1, names under `*.gw.localhost`, every HTTPS name on
Caddy's private CA). Run on 2026-12-11 with `scripts/test-gateways.sh` (XCUITest suite
`GatewayTests`, iPhone 18 Pro simulator, iOS 26). "Passed" means the UI test drove it in the
app against the real containers. Each life-cycle row ends with Sign Out. The share extension
was not driven (XCUITest cannot reach another app's share sheet reliably); it uses the same
upload path and headers as the in-app upload, which passed.
The Authelia and oauth2-proxy rows ran before the last two fixes below (sync again after a
failover; continue at the provider's page after trusting its certificate), which are covered by
unit tests and by the HTTP Basic and CWA OpenID Connect runs.

| Setup | Method | Test Address | Sign-in | Sync | Download | Edit (CSRF) | Upload (background) | Gateway session ends | CWA session ends | Kobo | Second address without the gateway |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Authelia 4.39 + Caddy, mode A (gateway, then CWA's form) | Web Page | passed: "Authelia", suggests Web Page | passed, incl. trusting the portal's private certificate in the sheet | passed (35 books) | passed | passed | passed | passed: Sign In Again, gateway step only | passed: Sign In Again, CWA's form only | passed: no `/kobo/` bypass, Settings says the gateway stops Kobo requests | passed: asked to sign in at the direct address, then synced there |
| Authelia, mode B (Remote-User → CWA's reverse-proxy login) | Web Page | passed | passed (gateway only) | passed | passed | passed | passed | passed | passed (the header signs CWA in again by itself) | passed: `/kobo/` bypass, "Linked" | passed |
| Authelia, CWA under `/books/` | Web Page | passed (prefix kept) | passed | passed | passed | passed | passed | passed | passed | passed (stopped, named) | passed |
| oauth2-proxy 7.12 + Dex 2.44 | Web Page | passed: "oauth2-proxy", suggests Web Page | passed, incl. Dex's consent page | passed | passed | passed | passed | passed (cookie secret rotated) | passed | passed: `--skip-auth-route=^/kobo/`, "Linked" | passed: proxy stopped → 502 → `https://cwa.gw.localhost` with its own sign-in |
| CWA's own generic OpenID Connect (Dex) | Web Page, chosen by hand | passed: CWA answers, Password suggested | passed: CWA's button → Dex → back | passed | passed | passed | passed | — (no gateway) | passed: Sign In Again through Dex | passed: "Linked" | not run: the only other address is behind oauth2-proxy, and plain HTTP cannot keep CWA's Secure cookie (unit-tested) |
| HTTP Basic at Caddy (`basic_auth`) | Password + Add Proxy Password | passed: "The proxy asks for a password", suggests Add Proxy Password | passed | passed | passed | passed | passed | — (Basic has no session) | passed: signs in again by itself, no sheet | passed: `/kobo/` exempt, "Linked" | passed: proxy stopped → `http://127.0.0.1` (direct CWA), signs in by itself and syncs |
| TLS with a private CA (Caddy `tls internal`) | any | passed: trust offered with the fingerprint | passed: separate trust for a sign-in host in the sheet; kept with its address after sign-in | — | — | — | — | — | — | — | — |
| Plain HTTP | any | loopback only (`http://127.0.0.1`, which needs no acceptance); the acceptance flow for another machine is covered by unit tests | | | | | | | | | |
| authentik (proxy provider), both modes | Web Page | outpost redirect recognised (unit tests on recorded answers) | not verified: skipped for the Docker disk budget (server image ~1.8 GB plus PostgreSQL) | | | | | | | | |
| Cloudflare Access | Web Page, or service-token headers | `*.cloudflareaccess.com` / `/cdn-cgi/access/` recognised (unit tests) | not verified: needs Cloudflare's service | | | | | | | | |
| Tailscale Serve / Funnel | Password, or Headers Only with `Tailscale-User-Login` header login | nothing to detect (no gateway answer) | not verified: needs a tailnet | | | | | | | | |

What the run established, and what the app now does about it:

- **Authelia answers the app's own requests with 401, not a redirect.** Only requests that
  accept `text/html` get a 302; `/health`, JSON and XHR get 401 with the same `Location`. The
  probe used to read that as a gateway refusing a service token and suggested Headers Only. It
  now recognises the sign-in (another host, or a known gateway path on the same host, in a
  3xx/401/403 `Location`) and suggests Web Page, naming the product.
- **Same-host gateway sign-ins** (authentik's `/outpost.goauthentik.io/`, oauth2-proxy's
  `/oauth2/`, Cloudflare's `/cdn-cgi/access/`, Pomerium's `/.pomerium/`) were read as "not a
  CWA server". They are now gateway sign-ins everywhere (probe, response classifier).
- **Kobo requests behind a gateway** were reported as a refused token (GET) or silently dropped
  as an unknown book (PUT → 303). They now fail with a message that names the gateway and
  says to let `/kobo/` through.
- **Failover skipped a gateway-fronted address** because the anonymous probe always meets the
  sign-in. An address the account has already been verified on now counts as reachable when
  its gateway answers.
- **HTTP Basic at a proxy collided with CWA's Basic routes** (OPDS, `/ajax/book`): CWA's
  credentials replaced the proxy's `Authorization` header. When an address carries its own
  `Authorization` header, those routes are skipped and the HTML fallbacks used. The connection
  screen offers **Add Proxy Password…**, and Test Address diagnoses `WWW-Authenticate: Basic`.
- **A private-CA sign-in host** stopped the web sign-in with a dead end. The sheet now offers
  the same trust-on-first-use question as Test Address, for that host only.
- With CWA's header login on, a header sent by a client is only safe if the proxy removes it:
  with Caddy, `request_header -Remote-User` must sit in the same `route` as `forward_auth`,
  otherwise Caddy's directive order runs it after the copy and deletes the real header.
- **A web sign-in at a second address.** A Web Page profile has no session at an address
  without the gateway, so failover found it "not reachable". The round now marks it as
  needing its own sign-in and the app asks for one there (on CWA's page; never a password post).
- **oauth2-proxy answers the app's own requests with a bare 401** (`{}`, no `Location`). The
  probe now asks once more as a browser, finds the redirect to the provider and names
  oauth2-proxy.
- **CWA's Secure session cookie over plain HTTP.** With OAuth login or "Use via HTTPS" on, CWA
  4.x marks its cookie Secure, and the password post then failed with a CSRF 400. The app now
  says why, before posting the password.
- **A stopped server behind a reverse proxy** showed "Server error 502" and stayed there. A
  502/503/504 at the active address now starts a failover round (at most one per 15 s).
- **After a failover the sync did not run again.** The failing sync that started the round left
  "could not be reached" until the next manual sync (the web-profile runs only passed because
  the sign-in sheet started one). The app now syncs again at the new address.
- **Trusting an identity provider's certificate in the sheet** restarted the sign-in at the
  server's start page (CWA's form again) instead of the provider's page. It now continues at
  the page that was stopped.
- **The pin of a sign-in host trusted in the sheet** was removed by the pin cleanup after
  sign-in. It is now kept as part of its address (`signInHosts`) and goes with it.
- CWA's OIDC side needs an `https://` provider whose certificate CWA trusts, and the username
  claim it is configured for (Dex's static users have no `preferred_username`); setting CWA's
  OAuth redirect host sends every address's sign-in to that host. See SUPPORT.md.
