# App Store screenshots

> **Captured and verified**, 2026-12-12 (release plan item 1.15). All screenshots were captured on iOS 27.2 simulators from the **public-domain test library** on the disposable local CWA test server (`http://127.0.0.1:18083`, never the owner's servers), using clean vintage/first-edition public-domain covers, proper titles and metadata, `9:41` status bars, zero server addresses/usernames/tokens on screen, and **24-bit opaque RGB PNGs (`hasAlpha: no`)** ready for direct upload to App Store Connect.

## Captured sets & verified dimensions

| App Store Connect size class | Simulator | Directory | Resolution | Count | Alpha |
|---|---|---|---|---|---|
| **iPhone 6.3-inch** (Dynamic Island medium, required) | iPhone 18 Pro | [`screenshots/iphone-6.3/`](screenshots/iphone-6.3/) | `1206 × 2622` | 7 | `no` |
| **iPhone 6.9-inch** (Dynamic Island large) | iPhone 18 Pro Max | [`screenshots/iphone-6.9/`](screenshots/iphone-6.9/) | `1320 × 2868` | 6 | `no` |
| **iPad Pro 13-inch** (required for iPad) | iPad Pro 13-inch (M5) | [`screenshots/ipad-13/`](screenshots/ipad-13/) | `2064 × 2752` | 4 | `no` |

Web-sized copies for the GitHub README live in [`docs/images/`](../images/).

Apple's *Screenshot specifications* (<https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications>) allow 1 to 10 opaque `.png` or `.jpeg` images per size class. Note: Apple's page also notes a future "iPhone Duo" size class starting April 2027 for apps built with the iOS 27.1 SDK or later — **[OWNER: verify in App Store Connect before submission if it applies.]**

## Shot list & suggested captions

### iPhone (`iphone-6.3/` and `iphone-6.9/`)

| # | File | Screen | Suggested App Store caption |
|---|---|---|---|
| 1 | `01-home.png` | **Home** — Continue Reading (*Pride and Prejudice*, 6%), Favorites (*Dracula*, *The Great Gatsby*, *Alice's Adventures in Wonderland*), and Recently Added | Your whole library, instantly |
| 2 | `02-library.png` | **Library Grid** — Classic covers in a clean 3-column grid with the compact `•••` overflow menu | Browse offline, grid or list |
| 3 | `03-book-detail.png` | **Book Detail (Light)** — *Pride and Prejudice* with cover, 5★ rating, Favorite badge, capsule Continue Reading CTA, 4-up action row (`Favorited`, `Mark Read`, `Shelves`, `Download`), description and tags | Every detail, beautifully laid out |
| 4 | `04-reader.png` | **Offline Reader** — *Pride and Prejudice* in Sepia theme with floating `×`, centered title, bottom chapter scrubber (`CHAPTER VI. · 6%`) and `•••` controls | Read offline, synced with your Kobo |
| 5 | `05-search.png` | **Search** — Instant local FTS5 search for `"Holmes"` showing all six Sherlock Holmes volumes with Sort, Filters and Select | Find any book in a keystroke |
| 6 | `06-metadata-editor.png` *(6.3-inch)* | **Edit Details** — Verified metadata editor for *Dracula* (`Bram Stoker`, tags `Classics`, `Gothic`, `Horror`) | Edits checked against your server |
| 7 | `07-book-detail-dark.png` *(6.3)* / `06-book-detail-dark.png` *(6.9)* | **Book Detail (Dark Mode)** — *The Hound of the Baskervilles* in Dark Mode with series link and *More in Sherlock Holmes* shelf | Native dark mode throughout |

### iPad Pro 13-inch (`ipad-13/`)

| # | File | Screen | Suggested App Store caption |
|---|---|---|---|
| 1 | `01-ipad-home.png` | **iPad Home + Sidebar** — NavigationSplitView sidebar (Home, Library, Shelves including Favorites, Smart Shelves) alongside Continue Reading, Favorites, Recently Added, and Recent Series | Made for iPad, too |
| 2 | `02-ipad-library.png` | **iPad Library Grid** — Full 5-column classic cover grid alongside the persistent sidebar | Your entire collection at a glance |
| 3 | `03-ipad-book-detail.png` | **iPad Book Detail** — *The Hound of the Baskervilles* in split view showing full metadata, action row, *More in Sherlock Holmes* strip, Details, Formats, and Identifiers | Curate metadata, series and shelves |
| 4 | `04-ipad-reader.png` | **iPad Reader** — *The Hound of the Baskervilles* ("Chapter 1. Mr. Sherlock Holmes") on a spacious typographic reading canvas | Distraction-free offline reading |

## Public-domain provenance & content check

Every book visible in every screenshot is a **public-domain classic** (pre-1928 works from Project Gutenberg / Standard Ebooks public-domain texts, including Jane Austen, Bram Stoker, Mary Shelley, Arthur Conan Doyle, F. Scott Fitzgerald, Charles Dickens, H. G. Wells, Joseph Conrad, Franz Kafka, Herman Melville, Lewis Carroll, Mark Twain, and Miguel de Cervantes):

- Zero non-public-domain titles or third-party copyrighted covers.
- Zero test titles (`Comma Author Test`, `Spike Throwaway`, etc.), test notes (`Test note:`), blank generated covers, or neon Gutenberg placeholder banners.
- Zero server URLs, usernames, e-mail addresses, or tokens visible anywhere on screen.
- Every shot portrays a self-hosted library manager and reader only (`docs/DISTRIBUTION.md` checklist item 1).
- Caption note on shot 4: use *"Read offline, synced with your Kobo"* when Kobo sync is highlighted, or *"Read offline, right in the app"* otherwise.
