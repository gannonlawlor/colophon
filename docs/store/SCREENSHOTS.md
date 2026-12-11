# App Store screenshots: shot list (draft for the owner)

> **Draft**, 2026-12-10 (release plan item 1.15). Not taken: they need the local test server, which is in use for the version test matrix. Take them from the **public-domain test library** (`test-server/seed.py`: Project Gutenberg texts such as Pride and Prejudice, Emma, Dracula, Frankenstein, the Sherlock Holmes books, Alice's Adventures in Wonderland) on the local test server only, never the owner's library. Their covers are CWA's generated covers or Gutenberg's own; check each one shows nothing else's branding before uploading.

## Sizes

From Apple's *Screenshot specifications* (<https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications>, read 2026-12-10, partly through a summary, so check the page before uploading):

- 1 to 10 screenshots per size, `.jpeg`, `.jpg` or `.png`, no transparency; portrait or landscape.
- When the interface is the same across sizes, Apple scales the highest required resolution down to the smaller ones.
- **iPhone.** The summary listed "at least one screenshot for iPhone with Dynamic Island (medium display)" (1206 × 2622 or 1179 × 2556 portrait) as required, and the large-display class (1320 × 2868, 1290 × 2796 or 1260 × 2736) as optional with fallbacks. That differs from earlier years, when the 6.9-inch size was the required one, and could not be confirmed verbatim. **Take both** to be safe:
  - large: **iPhone 18 Pro Max** simulator (or iPhone Air, 1260 × 2736);
  - medium: **iPhone 18 Pro** simulator (1206 × 2622).
- **iPad** (the app runs on iPad): "at least one screenshot for iPad 13-inch display", 2064 × 2752 (or 2048 × 2732) portrait: **iPad Pro 13-inch (M5)** simulator.
- The summary also mentioned a future requirement (from April 2027, apps built with the iOS 27.1 SDK or later) for a new "iPhone Duo" size class (1398 × 2034 and 2007 × 2853). **[OWNER: check before the first submission whether it applies.]**

Simulator screenshots are taken at the device's native resolution (`xcrun simctl io booted screenshot`, or the device tools); drive the app there through a UI test or the T3 device tools, as `CLAUDE.md` asks.

## Preparation

- Light appearance (one dark-mode shot at most), default text size, status bar cleaned (`xcrun simctl status_bar booted override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3`).
- Signed in as `editor` on `http://127.0.0.1:18083`. The address must not appear on any screen used (Settings shows it: avoid those rows).
- Seed state: `test-server/seed.sh` freshly run; a few books opened in the reader so Continue Reading and progress bars show; offline covers on.
- Turn on the Recently Added and Shelves tabs (Settings → Tab Bar) for shots 1 and 5 only if the owner wants the four-tab bar shown; default is off.

## Shots, in order

| # | Screen | How to get there | Caption (≤ ~40 characters, owner to edit) |
|---|---|---|---|
| 1 | Library, grid layout with covers and the Continue Reading row | Library tab, grid | Your whole library, instantly |
| 2 | Library search with a filter applied (e.g. "holmes", series "Sherlock Holmes") | Search field, Filters | Find any book in a keystroke |
| 3 | Book detail: Dracula (cover, rating, series, tags, description, action row with Read / Edit / Fetch Metadata) | Tap Dracula | Every detail, beautifully laid out |
| 4 | Metadata editor after a save, showing each field's saved state in its footer | Edit on a book | Edits checked against your server |
| 5 | Fetch Metadata: results with the side-by-side comparison | Fetch Metadata on a book with providers configured on the test server | Better metadata, field by field |
| 6 | Needs Attention: rules with counts, or the one-by-one fix view | Recently Added → Needs Attention | Fix what's missing, one by one |
| 7 | Reader: a page of Pride and Prejudice in Sepia with the controls showing | Read on the book | Read offline, synced with your Kobo |
| 8 | Bulk edit: selection in the list with the bulk menu open | Select books in the list | Change many books at once |
| 9 | iPad: sidebar, library grid and a book's detail in the split view | iPad Pro 13-inch | Made for iPad too |
| 10 | Widget and Spotlight (Home Screen with the Recently Added widget) | Add the widget on the simulator's Home Screen | Recently Added on your Home Screen |

For the iPad set, shots 1, 3, 5, 7 and 9 work best in landscape.

## Rules

- Show a library manager only; no screen suggests the app provides or finds books (`docs/DISTRIBUTION.md` checklist, item 1).
- No server address, user name, e-mail address or token on screen.
- Captions must describe what the app does today (`docs/store/LISTING.md`). Shot 5 needs metadata providers enabled on the test server; if they return nothing there, skip it rather than staging results.
- Shot 7's "synced with your Kobo" is true only with Kobo sync on; otherwise caption it "Read offline, right in the app".
