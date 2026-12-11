# Privacy policy (draft for the owner)

> **Draft.** Written 2026-12-10 from the code at the commit that added it (release plan item 1.11). Every statement is backed by the appendix, which names the files. Before publishing: fill the placeholders marked **[OWNER: …]**, publish the text at a public URL and enter that URL in App Store Connect. Re-check the appendix whenever a feature that stores or sends data changes. This is not legal advice; if the app is offered in regions with specific requirements (for example the EU/UK GDPR or California), have the wording checked.

---

## Colophon privacy policy

**Effective date:** [OWNER: date]
**App:** Colophon for iPhone and iPad ("the app"). [OWNER: final app name, if it changes]
**Developer:** [OWNER: name or company, and country]
**Contact:** [OWNER: e-mail address or web form for privacy questions]

### The short version

Colophon is a client for a **Calibre-Web-Automated server that you run yourself** (or that someone you trust runs for you). It has no server of its own. The developer does not receive your account, your library, your reading or anything else you do in the app: there is no account with us, no analytics, no advertising, no tracking and no crash reporting service. What the app sends goes to the server address you type in. A few features you choose to use contact other services directly; they are listed below.

### What the app keeps on your device

- **Your sign-in.** The server address(es) you entered, your user name and password (or, if you signed in with a web page, the session cookies the server and any sign-in gateway gave the app; or the header names and values you entered for a gateway), and, if you use reading-position sync, your server account's Kobo sync token. These are kept in the iOS Keychain on this device. They are not synced through iCloud Keychain. Like other Keychain items, they are included in an encrypted device backup.
- **A copy of your library's catalogue.** Titles, authors, series, tags, descriptions, shelves, identifiers and the other details your server shows, so you can browse and search offline. Covers are cached so they do not have to be downloaded again.
- **Books you download to read**, your reading positions, and books waiting to be uploaded to your server.
- **Your wishlist** (books you scanned or typed in to buy later), a short list of recently sent books, and the progress of bulk edits.
- **Settings** for the app, and the certificates you chose to trust for servers that use their own certificates (the server's name and the certificate's fingerprint).
- **Diagnostics** that stay on the device unless you export them: the app's log messages in the system log (which the app writes so that values such as titles, search words, names and addresses are hidden), and crash and hang reports that iOS gives the app (MetricKit), at most the newest 10.

### What the app sends, and to whom

- **To your own server, and only there:** your sign-in, requests to read your library, the changes you make (metadata, covers, shelves, read status), files you upload or share to the app, metadata searches, "Send to e-reader" requests and, if you turn on reading-position sync, your reading positions (to your server's Kobo sync). Whoever runs that server can see what it receives, as with its own web interface. If your server is set up to search metadata providers (for example Google Books or Amazon), it is your server, not the app, that sends your search to them; likewise, when you choose a provider's cover for a book, your server downloads it.
- **Cover images from metadata providers.** When you use *Fetch Metadata* or look up a scanned ISBN, and when you view wishlist items that came from such a lookup, the app loads the cover images in the results directly from the provider's image address (for example Google's or Amazon's image servers). Those services then receive your device's IP address and the address of the image, which identifies the book. The same happens when you type a web address for a new cover. No sign-in or library data is sent with these requests.
- **Links you open.** Tapping an identifier on a book (ISBN, Goodreads, Amazon, Google Books, Open Library, DOI, …) opens that website in your browser. Server administration pages open in a browser view inside the app, connected to your own server.
- **Nothing else.** The app contains no analytics, advertising or tracking code, and none of the libraries it is built with contacts the developer or any other service.

### Features that work on your device only

- **Auto-Tag** suggests tags with Apple's on-device language model (Apple Intelligence). The book's title, authors, description and tags are processed on your device and are not sent anywhere by the app. Only the tags you choose to save go to your server.
- **Spotlight search** and the **Recently Added widget** keep book titles, authors and covers on your device so they appear in system search and on your Home Screen.
- **The camera** is used only while you scan a book's barcode or take a photo for a new cover. Barcode scanning happens on the device; a cover photo is uploaded to your server when you save it and is not kept by the app. Photos you pick from your library are used the same way.

### Data the developer receives

None, unless you send it yourself. If you choose **Settings → Diagnostics → Export Diagnostics** and share the file (for example with a support request), the recipient sees what the file contains. The app shows you the whole file before you share it. It contains app and system versions, counts and states (how many books, sync status, errors), and recent log lines and crash reports, with passwords, tokens, cookies, server addresses, titles, authors, series, e-mail addresses and file paths removed or replaced by placeholders. [OWNER: say what you do with diagnostics files you receive, how long you keep them, and that you delete them on request.]

### Your choices and how to delete your data

- **Sign out** (the Sign Out button at the bottom of Settings) removes from the device: the sign-in (Keychain item, including the Kobo token and cookies), the library catalogue, cached and offline covers, downloaded books and reading positions, pending uploads, the recent-sends list, the bulk-edit history, the Spotlight entries and the widget's contents. It keeps your wishlist, your app settings and the certificates you trusted, so you can sign in again.
- **Delete the app** to remove everything else, including the wishlist and the stored crash reports. If the app is installed again, it removes any sign-in an earlier installation left in the Keychain before doing anything else.
- **On your server**, the data belongs to the server: changes you made in the app, uploaded books, the reading positions sent through Kobo sync and the server's own logs are managed there by whoever runs it.
- You can turn off reading-position sync and the Kobo edition download in Settings → Reading, and remove downloaded books at any time.

### Children

The app is not directed at children and has no features for them. It does not knowingly collect information from anyone, including children, because it does not send information to the developer at all. [OWNER: confirm, and adjust if the age rating changes.]

### Changes to this policy

If the app starts handling data differently, this policy will be updated before that version is released, and the effective date above will change. [OWNER: say where earlier versions can be found, if you keep them.]

### Contact

[OWNER: e-mail address or contact form, and postal address if required where you are.]

---

## Appendix: the facts this policy rests on

Checked in the code on 2026-12-10. Paths are relative to the repository.

### Stored on the device

| Data | Where | Removed by sign-out? | Source |
|---|---|---|---|
| Account: addresses (URL, label, custom header names and values, plain-HTTP acceptance), user name, password, sign-in method, browser cookies, Kobo token, server capabilities, write-access grant | Keychain, generic password `com.jackabee.colophon.account`, shared access group; `kSecAttrAccessibleAfterFirstUnlock`, no `kSecAttrSynchronizable` (not in iCloud Keychain; included in encrypted backups) | Yes (`accountStore.delete()`) | `App/Support/AccountStore.swift` (`StoredAccount`, `KeychainAccountStore`) |
| Account left by an earlier installation | Keychain | Deleted at the first launch of a new installation | `App/Support/ReinstallCleanup.swift`, called from `AppDependencies.live()` |
| Library index (books, details, shelves, custom columns, sync state, reading positions, downloaded-book records) | GRDB database in the App Group: `Library/Application Support/Colophon/library.sqlite` | Yes (`store.eraseAll()`), except the wishlist | `Packages/LibraryStore/Sources/LibraryStore/LibraryStore.swift` |
| Wishlist (ISBN, title, authors, publisher, year, provider cover URL, note) | Same database | **No** (kept by design: `eraseAll(keepingWishlist: true)`) | `LibraryStore+Wishlist.swift`, `LibraryStore.eraseAll` |
| Cover cache | Nuke disk cache `com.jackabee.colophon.covers` (Caches, up to 300 MB) and memory | Yes (`coverPipeline.cache.removeAll()`) | `App/Features/Books/Covers.swift`, `AppModel.eraseLocalState` |
| Offline covers | `Application Support/Colophon/OfflineCovers`, excluded from backup | Yes | `App/Features/Offline/OfflineCoverStore.swift` |
| Downloaded books | `Application Support/Colophon/Books/<id>/`, excluded from backup | Yes (`reading.files.removeAll()`) | `App/Features/Reader/BookFileStore.swift` |
| Upload inbox (staged files from the app and the share extension) | App Group `Colophon/Uploads` | Yes (`uploads.reset` → `inbox.removeAll()`) | `Packages/UploadKit/Sources/UploadKit/UploadInbox.swift`, `App/Features/Uploads/UploadCenter.swift` |
| Recent sends | App Group `Colophon/RecentSends.json` | Yes (`SendCenter.reset`) | `App/Features/SendTo/SendCenter.swift` |
| Bulk-edit journal (book ids and titles, the action with its tags/series/shelf names) | App Group `Colophon/BulkJobs/*.json` | Yes (since this change: `bulk.eraseJournal()`) | `App/Features/Bulk/BulkJobCenter.swift`, `BulkJobJournal.deleteAll` |
| Widget snapshot (titles, authors, dates, small covers of recent books) | App Group `Colophon/Widget` | Yes (`clearSystemIntegration`) | `Shared/RecentlyAddedSnapshot.swift`, `App/AppModel/AppModel+SystemIntegration.swift` |
| Spotlight entries (title, authors, description, tags, series) | System Spotlight index on the device | Yes (`SpotlightIndexer.removeAll`) | `App/Features/SystemIntegration/SpotlightIndexer.swift` |
| Certificate pins (host:port, SHA-256 fingerprint, subject, date trusted) | App Group user defaults `tls.pins` | **No** (until the address is forgotten or the app deleted) | `Packages/CWAClient/Sources/CWAClient/Transport/CertificateTrust.swift`, `CertificatePins` |
| Active address record | App Group defaults | Yes (`ActiveAddressRecord.save(nil)`) | `App/Features/Connectivity/ConnectionCoordinator.swift` |
| Login attempt times (no names) | App Group defaults `CWAClient.loginAttempts` | No (timestamps only) | `Packages/CWAClient/Sources/CWAClient/LoginRateLimiter.swift` |
| Preferences (layout, sort, reader settings, tabs, provider order) | App's user defaults | Mostly kept; the recent-visit entry and dismissed duplicates are removed | `BrowsingPreferences.resetForSignOut`, `AppModel.eraseLocalState` |
| Log messages | iOS unified log (system-managed retention) | No (system) | Every `Logger(subsystem: "com.jackabee.colophon", …)`; public values restricted by `scripts/check-log-privacy.py` |
| MetricKit crash/hang reports (exception messages and arguments removed before writing) | `Application Support/Colophon/Diagnostics`, excluded from backup, newest 10 within 2 MB | No; Settings → Diagnostics → Delete Reports | `App/Features/Diagnostics/CrashReportStore.swift`, `DiagnosticReports.swift` |
| Web sign-in sheet's website data | `WKWebsiteDataStore.nonPersistent()`: nothing written; the cookies it obtains are copied into the account | n/a | `App/Features/Connection/BrowserSignIn.swift` |
| Provider cover images and typed cover URLs | `URLSession.shared` and SwiftUI `AsyncImage` use the shared URL cache (system-managed, in Caches) | Not explicitly | `MetadataFetchService.live` (`remoteImage`), `CoverEditorView.loadURL`, `RemoteCoverThumbnail`, `RemoteCover` |

### Sent off the device

| What | To | When | Source |
|---|---|---|---|
| Everything the app does with the library: sign-in, sync, edits, covers, shelves, uploads (app and share extension), Send To, admin actions, metadata search queries, capability probes, the write self-check | The server address the user entered (and its other addresses) | On use | `Packages/CWAClient`, `Packages/UploadKit`, `ShareUpload/` |
| Kobo reading positions (`GET`/`PUT /kobo/<token>/v1/library/<uuid>/state`), Kobo token page | The same server | When reading, if Sync Position with Kobo is on | `CWAClient+Kobo.swift`, `App/Features/Reader/ReadingCenter.swift` |
| Provider cover image requests (IP address, image URL; `Accept: image/*`, no credentials) | The provider's image host named in the result (e.g. Google Books, Amazon) | Automatically when Fetch Metadata or ISBN lookup results, the metadata editor's proposed covers or wishlist items are shown; when a proposal's cover is compared | `RemoteCoverThumbnail` (`MetadataFetchView.swift`), `RemoteCover` (`ISBNScanView.swift`, used by `WishlistView.swift`), `ProposalComparisonModel`, `MetadataEditorView.swift:140` |
| A cover URL the user types | That address | When the user loads it | `CoverEditorView.loadURL` |
| Identifier links | worldcat.org, goodreads.com, amazon.com, books.google.com, doi.org, openlibrary.org, lccn.loc.gov, or a link in the book's data | Only when tapped (opens the browser) | `App/Features/BookDetail/IdentifierLinks.swift`, `BookDetailScreen.swift` (`Link`) |
| Server web pages | The user's server, in `SFSafariViewController` | When the user opens one from Server Administration | `App/Features/Admin/AdminView.swift` (`SafariView`) |
| Hard-coded third-party endpoints | **None** other than the identifier links above (search of `App`, `Packages/*/Sources`, `ShareUpload`, `Widgets`, `Shared` for URL literals and `URLSession.shared`) | | |

### Processed on the device only

- **Auto-Tag**: `FoundationModels`, `SystemLanguageModel(useCase: .contentTagging)` (`App/Features/AutoTagging/AutoTagEngine.swift`). The framework runs Apple's on-device model; the app sends nothing elsewhere.
- **Barcode scanning and camera**: `NSCameraUsageDescription` (`project.yml`); cover photos through `UIImagePickerController` and the Photos picker (`App/Features/Editing/CoverEditorView.swift`) are uploaded to the server as the new cover and not written to disk by the app.
- **Spotlight and the widget**: see the storage table; the widget extension makes no network requests (`docs/DISTRIBUTION.md`).

### Never collected

- No analytics, advertising, attribution or crash-reporting SDK. No server of the developer's. `NSPrivacyTracking` is false and no data types are declared in the three privacy manifests (`App/PrivacyInfo.xcprivacy`, `ShareUpload/…`, `Widgets/…`).
- Dependencies linked into the app (from `App/Support/Acknowledgements.json`, `shipped: true`) and what they do on the network:

| Package | Network use |
|---|---|
| GRDB 7.12.1 | None (SQLite) |
| SwiftSoup 2.14.8 | None (HTML parsing) |
| Nuke 13.2.3 | Loads the image requests the app gives it (covers from the user's server) |
| Readium Swift Toolkit 3.11.1 (`ReadiumShared`, `ReadiumStreamer`, `ReadiumNavigator`) | None of its own for local files; LCP, the GCDWebServer adapter and OPDS modules are not linked |
| CryptoSwift 1.10.0 | None (used by Readium's streamer for SHA-1 in EPUB font de-obfuscation) |
| ZIPFoundation 3.0.2, Zip 2.1.2 | None (archives) |
| Fuzi 4.0.1 | None (XML) |
| DifferenceKit 1.3.0 | None (list diffs, Readium) |

  GCDWebServer and SQLite.swift are resolved but not linked (`shipped: false`).
- **Not verified**: whether an EPUB whose pages refer to images or fonts on the web makes the reader's web view load them (Readium serves the book through its own URL scheme; external references were not tested). Typical EPUBs are self-contained.

### Logging

- Public log values are limited to counts, durations, states, status codes, fixed words, provider ids and book ids (the server's row numbers); `scripts/check-log-privacy.py` (run by `make test`) fails on any other public value not on the reviewed allow-list `scripts/log-privacy-allowlist.txt`. Error texts, titles, search queries, file names, paths and addresses are logged private, which iOS shows as `<private>` unless the device has a logging profile installed.
- The diagnostics export rebuilds log lines from format strings and drops or redacts every public string (`App/Features/Diagnostics/DiagnosticsLog.swift`); see `docs/ARCHITECTURE.md` → Diagnostics.
