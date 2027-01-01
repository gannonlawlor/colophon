# Public release plan

Written 2026-12-10 after an analysis of what must change before Colophon can be used on other people's servers. Progress on each item is recorded in `docs/STATUS.md`; this file is the list and the decisions.

Effort: S is a day or two, M about a week, L several weeks.

## Decisions

The owner delegated these on 2026-12-10 ("do whatever you think is best"). Each can be reversed.

| Decision | Choice | Why |
|---|---|---|
| Untested CWA versions | Read-only until the user enables editing, after a reversible write self-check | The write pipeline relies on 4.0.8 bugs; a stranger's library must not be the test. |
| Supported CWA versions | Tested (writes on): 4.0.6, 4.0.7 and 4.0.8. Other 4.x: read-only until editing is turned on. 3.x: refused. Set by the version matrix of 2026-12-10 and the 4.0.6 rerun of 2026-12-11 (`docs/COMPATIBILITY.md`) | 4.0.6 passed every step on a fresh server once its two test-side differences were explained (Kobo refusal limit, an unguarded admin status route); 4.0.0 lacks routes the edit pipeline uses; 3.1.4 differs in `/health`, sessions, shelves and upload. |
| Plain Calibre-Web | Follow-up release, not the first public one | It adds a large item to the launch path. The capability model (0.2) is built so it can be added. |
| Plain HTTP to named hosts | Allow, keeping the per-address "Use Plain HTTP" acceptance | Self-hosted users have names like `books.lan`; iOS blocks them today. Needs a review justification. |
| Source | No LICENSE file for now, so all rights are reserved even where the code can be read | Adding a licence later is easy; withdrawing one is not. |
| Crash reporting | MetricKit, exported through the diagnostics file; no third-party SDK | No new dependency, nothing leaves the device unless the user shares it. |

## P0: before anyone else's server is touched

| # | Item | Done when | Effort |
|---|---|---|---|
| 0.1 | Read-only by default on untested versions, with an opt-in that runs a write self-check | An untested server cannot be edited without the opt-in and a passing check | M |
| 0.2 | Capability model: probe features per server instead of reading the version number | No feature decision reads the version except for display | L |
| 0.3 | Quirk workarounds (read/archive toggle, first description, full-form round trip) keyed to observed behaviour | Each has tests for "bug present" and "bug fixed" | M |
| 0.4 | Fail safe on pages that do not parse: disable the feature, never guess | Altered fixtures never lead to a write or a local deletion | M |
| 0.5 | Locale-independent parsing (flash messages, language names, unknown-author placeholders) | The contract suite passes with a non-English test account | M |
| 0.6 | Consent for server side effects: "Download Kobo Edition" off by default, reading-state storage explained | A fresh install changes nothing on the server by reading | S |

## P1: required for a public launch

Compatibility:

| # | Item | Done when | Effort |
|---|---|---|---|
| 1.1 | Version test matrix: several CWA images, fixtures per version, `make test-contract` by image | Green on every supported version; a new release is one command | L |
| 1.2 | State the support range on the connection screen | Policy is in plain words | S |
| 1.3 | Plain Calibre-Web (follow-up release) | Sign-in, sync, browse, read and verified edits pass against it | L |
| 1.4 | Large-library sync measured at 20,000 and 50,000 books; lighter details pass if needed | Usable within minutes; browsing works before enrichment ends | M |
| 1.5 | Library shapes: comma tags at scale, every custom column type, comics, PDFs, non-Latin titles, restricted users, anonymous browsing | Each has a seeded case and a known behaviour | M |

Networking:

| # | Item | Done when | Effort |
|---|---|---|---|
| 1.6 | Plain HTTP to named hosts (see Decisions) | Policy in `DISTRIBUTION.md`; Test Address explains it | S |
| 1.7 | `NSLocalNetworkUsageDescription`, and a diagnosis for a denied permission | A LAN user who denies the prompt sees how to fix it | S |
| 1.8 | Neutral connection copy (no Tailscale-first examples) | No screen assumes Tailscale | S |
| 1.9 | Real gateways: Authelia, Authentik, Cloudflare Access, one real OIDC provider | Each has a documented result | M |

Store and legal:

| # | Item | Done when | Effort |
|---|---|---|---|
| 1.10 | Privacy manifests for the app and both extensions | Archive validation has no privacy warnings | S |
| 1.11 | Privacy policy and support page; audit public log statements | URLs in App Store Connect; nothing personal logged as public | S |
| 1.12 | Acknowledgements screen | In Settings | S |
| 1.13 | Final name: App Store availability and trademarks (owner) | Reserved in App Store Connect | S |
| 1.14 | Public demo server for review (owner hosts it) | Review notes have working credentials | M |
| 1.15 | Store listing: screenshots, description, age rating, export compliance | Complete | S |

Quality:

| # | Item | Done when | Effort |
|---|---|---|---|
| 1.16 | Device pass over everything `STATUS.md` lists as unverified (owner's hands needed) | Each item ticked or filed | M |
| 1.17 | The two flaky tests (bulk-job ordering, grid scroll) | Repeated green runs | S |
| 1.18 | Export Diagnostics in Settings, secrets and host names redacted | One file a user can attach to a support request | M |
| 1.19 | Crash and hang reports through MetricKit, included in the diagnostics file | Crashes from public builds can reach the owner | S |
| 1.20 | Onboarding: what server is needed, where the address is, why a feature is hidden | A new user connects without reading docs | M |

## P2: soon after launch

| # | Item | Effort |
|---|---|---|
| 2.1 | Multiple profiles (Keychain item, database and preferences per profile; a switcher) | L |
| 2.2 | Fetch Metadata that works out of the box (clear first-use message, or Open Library and Google Books from the phone) | M |
| 2.3 | Client certificates (mTLS) | M |
| 2.4 | Login guard that follows the server's observed limits | S |
| 2.5 | A real Kobo and real e-mail delivery | S |
| 2.6 | String catalog and no interpolation-built sentences | M |
| 2.7 | Reader R3: search, highlights, bookmarks, two-page spreads | L |
| 2.8 | Scheduled contract run against each new CWA image | S |

## P3: later, separate decisions

| # | Item | Effort |
|---|---|---|
| 3.1 | Generic OPDS, read-only (needs a backend-neutral layer) | L |
| 3.2 | Other backends: Calibre content server, Kavita, Komga, BookLore, Audiobookshelf | L each |
| 3.3 | Translations | M per language |
| 3.4 | Wishlist sync across devices | M |
| 3.5 | Lower minimum iOS | L |

## Order of work

1. First batch, in parallel worktrees (started 2026-12-10): 0.1–0.3; 0.4–0.5; 0.6, 1.7, 1.8, 1.10, 1.12, 1.17; 1.18–1.19.
2. After merging: a live contract run for 0.1–0.3, then 1.6 and 1.2.
3. Then 1.1 (which sets the support range), 1.4 and 1.5: they share the test server, so one at a time.
4. Then 1.20, 1.11, 1.15, and the owner's items (1.13, 1.14, 1.16).
5. P2 starts with 2.1.
