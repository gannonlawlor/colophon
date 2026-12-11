# CWA version compatibility (release plan 1.1 and 1.2)

Colophon is developed against CWA v4.0.8, the version the owner runs. This page records what
other CWA releases do with the same seed library and the same contract suite. Each run used a
short-lived local server (`test-server/matrix.sh`, docs/TEST_SERVER.md "Other CWA versions").
To check a new release, run `make test-matrix VERSIONS=<tag>`.

Matrix run: 2026-12-10, on images `crocodilestick/calibre-web-automated:<tag>`.

## Releases around 4.0.8

| Tag | Released | Notes from the release (relevant to Colophon) |
|---|---|---|
| v4.0.8 | 2026-09-28 | Kobo and ingest fixes. Same digest as `latest`. No later 4.x release exists; only `dev-*` tags. |
| v4.0.7 | 2026-09-27 | Security fixes |
| v4.0.6 | 2026-02-04 | |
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
| v4.0.6 | ✅ | 200 ok | ✅ | ✅ | ✅ | ⚠️ n | ✅ | ✅ | ✅ | ✅ | ❌ e | ✅ | read-only until opted in |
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
  server (4.0.7 and 4.0.8 answer). Only the admin screen's job status reads it. 3.1.4 has none of the CWA admin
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

- **n. 4.0.6, one unexplained change.** In the English run of `everySingleFieldRouteRoundTrips`,
  The Great Gatsby ended the test with two files instead of one. Every field was restored, and
  the German run of the same test passed. This looks like a background ingest or conversion
  finishing during the test, not an edit difference, but one run cannot show that. A second
  4.0.6 run (`make test-matrix VERSIONS=v4.0.6`) is needed before 4.0.6 can join the tested set.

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

## Support policy (1.2)

- **Tested: 4.0.7 and 4.0.8** (`ServerVersion.testedVersions`). Both passed every step of the
  contract run on a freshly seeded server. Editing is available at once.
- **Other 4.x: read-only until the owner opts in** (`.untested`), as before. The evidence
  supports this. On 4.0.6 everything except one admin status route passed in one run. On 4.0.0
  reading and syncing work, while several writes are rejected. Because
  every write is read back, those rejections show up as failed changes instead of silent damage.
  Opting in runs the write self-check first, as before.
- **3.x and earlier: refused** (`.unsupported`). Sign-in, session behaviour, shelves, upload and
  admin all differ, and `/health` reports the server as degraded.
- **Next major (5.x): refused** until it is run through the matrix.

The wording comes from one place, `ServerSupport` ("tested with 4.0.7 and 4.0.8"), and is used
by the connection screen, Settings → Editing and the plain-HTTP summary.

## Gateways (1.9)

Sign-in gateways and reverse proxies tested in front of a local CWA v4.0.8 (fixtures under
`test-server/gateways/`, all on 127.0.0.1, names under `*.gw.localhost`). Run on 2026-12-11.
The run stopped part way: the Mac's disk filled and the Docker VM's disk went read-only, so
only the Authelia fixture was exercised. Rows marked "not run" are still open.

| Setup | Method | Detected by Test Address | Sign-in | Sync | Covers / download | Edit | Upload | Expiry → Sign In Again | Kobo | Second address |
|---|---|---|---|---|---|---|---|---|---|---|
| Authelia 4.39 + Caddy, mode A (gateway, then CWA login) | Web Page | yes, "Authelia", suggests Web Page (app) | passed (app, incl. private-CA trust in the sheet) | first listing passed (35 books); the next sync hit a 500 as the Docker disk failed | not run | not run | not run | not run | 401 + Location → "stops Kobo requests" (unit tests on recorded answers) | failover rule unit-tested only |
| Authelia 4.39 + Caddy, mode B (Remote-User → CWA header login) | Web Page, or Headers Only + proxy password | yes (curl; same answers as mode A) | `/me` 200 with the gateway's cookie and with `Authorization: Basic` (curl) | not run in the app | not run | `OPTIONS` 200 (curl) | not run | not run | `/kobo/` bypass passes through (curl) | not run |
| Authelia, path prefix `/books/` | Web Page | yes (curl: `rd` keeps `/books/health`) | `/books/me` reaches CWA's login (curl) | not run | not run | not run | not run | not run | not run | not run |
| authentik (proxy provider), both modes | Web Page | outpost redirect recognised (unit tests on recorded answers) | not run | not run | not run | not run | not run | not run | not run | not run |
| oauth2-proxy + Dex | Web Page | 403 sign-in page recognised (unit tests) | not run | not run | not run | not run | not run | not run | not run | not run |
| CWA's own generic OIDC login | Web Page | not run | not run | not run | not run | not run | not run | not run | not run | not run |
| HTTP Basic at a proxy | Password + Add Proxy Password | `WWW-Authenticate: Basic` → "The proxy asks for a password" (unit tests) | not run | not run | not run | not run | not run | not run | not run | not run |
| TLS with a private CA (Caddy `tls internal`) | any | certificate trust offered in Test Address and in the sign-in sheet (app) | passed (app) | — | — | — | — | — | — | — |
| Cloudflare Access | Web Page, or service-token headers | `*.cloudflareaccess.com` / `/cdn-cgi/access/` recognised (unit tests) | not verified: needs Cloudflare's service | | | | | | | |
| Tailscale Serve / Funnel | Password, or Headers Only with `Tailscale-User-Login` header login | nothing to detect (no gateway answer) | not verified: needs a tailnet | | | | | | | |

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
