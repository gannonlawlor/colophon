# App Store listing (draft for the owner)

> **Ready for owner review**, 2026-12-12 (release plan item 1.15). Decisions left to the owner are marked **[OWNER: …]** and summarized in the checklist below. Lengths were verified with Python; Apple's limits are from *Creating your product page* (<https://developer.apple.com/app-store/product-page/>) and *Platform version information* (<https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information>): name 30 characters, subtitle 30, promotional text 170 (changeable at any time without a new version), description 4,000, keywords 100, What's New 4,000. Verify limits in App Store Connect when entering the text.
>
> Sentences that state the supported server versions are marked ⟨versions⟩: they follow the current code (`ServerSupport`: CWA 4.x and 5.x, tested with 4.0.6, 4.0.7, 4.0.8 and 5.0.0; Calibre-Web-NextGen 4.x, tested with 4.1.121; Calibre-Web 0.6.28 and later, tested with 0.6.28; other versions of these read-only until editing is turned on; older ones refused). Named since 2027-01-01 by the owner's decision. They need build 0.1 (21) or later and must be updated whenever `docs/COMPATIBILITY.md` changes the tested set.

## Owner pre-submission checklist

| Item | Status / Action | Where |
|---|---|---|
| Final app name & trademark check | **[OWNER: confirm `Colophon` or pick final name]** | App Store Connect → App Information |
| Support URL | **[OWNER: publish `docs/store/SUPPORT.md` and enter URL]** | App Store Connect → Version Information |
| Privacy Policy URL | **[OWNER: publish `docs/store/PRIVACY_POLICY.md` and enter URL]** | App Store Connect → App Privacy |
| Marketing URL (optional) | **[OWNER: GitHub repo URL or leave blank]** | App Store Connect → Version Information |
| Public demo CWA server for App Review | **[OWNER: host HTTPS demo server + fill credentials below]** | App Store Connect → App Review Information |
| App Review contact (name, phone, e-mail) | **[OWNER: fill in App Store Connect]** | App Store Connect → App Review Information |
| Privacy label ("Data Not Collected") | **[OWNER: confirm answers from `PRIVACY_LABEL.md`]** | App Store Connect → App Privacy |
| Age rating (expected `4+`) | **[OWNER: confirm questionnaire answers below]** | App Store Connect → App Information |
| Export compliance (`ITSAppUsesNonExemptEncryption: false`) | **[OWNER: confirm `false` with CryptoSwift SHA-1 note below]** | App Store Connect → Build compliance |
| Screenshots | Ready under `docs/store/screenshots/` (`iphone-6.3`, `iphone-6.9`, `ipad-13`); see `SCREENSHOTS.md` | App Store Connect → Version Information |

## Name

"Colophon" is a working name. **[OWNER: choose the name.]** Whether a name is free to use (App Store availability, trademarks) is the owner's check (release plan item 1.13); nothing here asserts it. Options in the same spirit, each to be checked the same way: Colophon, Colophon for Calibre-Web, Colophon Library. Using "Calibre" or "Calibre-Web" in the name itself is a trademark question as well: describe compatibility in the description instead.

## Subtitle (30)

Pick one:

- `Your self-hosted book library` (29)
- `Manage your home ebook server` (29)

## Promotional text (170)

> Your own ebook server, native on iPhone and iPad. Works with Calibre-Web-Automated 4 and 5, Calibre-Web-NextGen and Calibre-Web. Browse, edit and read, even offline. (165)

## Description

(3,645 characters without the ⟨versions⟩ marks; limit 4,000. Leave the marks out when entering it.)

> Colophon is a fast, native library manager and offline reader for the ebook server you host yourself: Calibre-Web-Automated, Calibre-Web-NextGen or Calibre-Web. It keeps a copy of your library's catalogue on your iPhone or iPad, so browsing and searching are instant and keep working when you're away from home.
>
> Colophon requires your own server and an account on it: Calibre-Web-Automated 4 or 5, Calibre-Web-NextGen 4, or Calibre-Web 0.6.28 or later. It does not include, sell or find books: it shows, curates and reads the library you already have. ⟨versions⟩
>
> BROWSE, FAVORITE AND SEARCH
> • Start on Home with Continue Reading, Favorites, Recently Added, Recent Series, Shelves and popular tags
> • Mark favorites on any book and keep them synced with a private Favorites shelf on your server
> • Browse your full Library in grid or list view, sorted by date added, title, author or series
> • Search your whole library instantly in the Search tab, and filter by author, series, tag, format, language, publisher, and read or archived state
> • Works offline, with covers saved for offline use if you choose
>
> EDIT WITH CONFIDENCE
> • Edit titles, authors, series, tags, descriptions, ratings, identifiers, publishers, languages and your server's custom columns
> • Every change is checked against the server after it saves, so you see exactly what was stored
> • Replace covers from Photos, the camera, the clipboard or a web address
> • Fetch Metadata compares results from the metadata sources your server offers, field by field
> • Needs Attention finds books with missing covers, descriptions, tags and more, and walks you through them one by one
> • Auto-Tag suggests tags with Apple Intelligence, on the device (on supported devices)
> • Bulk edits for many books at once: tags, series, author, publisher, language, shelves, read state
>
> READ AND SYNC
> • Download EPUB, Kobo edition (KEPUB) or PDF files and read them offline with Light, Sepia and Dark themes, typography and margin controls, chapter navigation and an uncluttered reading canvas
> • Reading positions sync with your server's Kobo sync, so a Kobo e-reader and Colophon can pick up where the other left off
> • Send books to your e-reader through your server's e-mail settings, or add them to Kobo sync shelves
>
> ADD BOOKS
> • Upload books from Files or from the share sheet in other apps, in the background
> • Scan a book's barcode to see whether it's already in your library, and keep a wishlist of the ones that aren't
>
> MADE FOR IPHONE AND IPAD
> • iPad sidebar, keyboard shortcuts and drag and drop to shelves
> • Recently Added widget, Spotlight search and Shortcuts actions
> • Dynamic Type, VoiceOver and dark mode
>
> YOUR SERVER, YOUR WAY
> • Sign in with a password, through your server's own sign-in page (for example behind a single sign-on gateway), or with access headers
> • Several addresses for one server, such as one at home and one for when you're away; Colophon uses the one that answers
> • HTTPS with your own certificate (trusted after you check its fingerprint), or plain HTTP on networks you trust, after a clear warning
> • On a server version Colophon hasn't been tested with, it starts read-only and lets you turn editing on after a quick, reversible check ⟨versions⟩
> • Some features depend on your server: for example, smart shelves and server administration need Calibre-Web-Automated or NextGen ⟨versions⟩
>
> PRIVATE BY DESIGN
> Colophon has no account, no analytics and no tracking. It talks to your server and nothing else of ours. Your library stays between your device and your server.
>
> Calibre-Web-Automated, Calibre-Web-NextGen and Calibre-Web are independent open-source projects; Colophon is not affiliated with them.

Checks before entering it:

- **[OWNER: confirm the last sentence and how to name the projects]**; keep "Calibre-Web-Automated", "Calibre-Web-NextGen" and "Calibre-Web" spelled as the projects spell them.
- Every bullet was checked against `docs/STATUS.md` and the code on 2026-12-12. The server names and the line on server-dependent features were checked against `docs/COMPATIBILITY.md` on 2027-01-01. Features not claimed on purpose: servers outside the Calibre-Web family, OPDS catalogues, in-book search/highlights (reader R3 is not built), multiple profiles, iCloud sync.
- "Works offline": browsing, search and reading are offline; edits need the server (the app says so when offline).

## Keywords (100)

`ebook,library,metadata,epub,kepub,self-hosted,homelab,books,catalog,shelves,isbn,scanner,tags,reader` (100)

Apple's guidelines restrict other companies' trademarks in keywords; "calibre", "cwa" and "kobo" were left out for that reason. **[OWNER: decide whether to use any of them; the App Review Guidelines were not re-read for this draft.]**

## What's New in 1.0

> The first release. Browse, search, edit and read the library on your own Calibre-Web-Automated, Calibre-Web-NextGen or Calibre-Web server, from your iPhone or iPad. ⟨versions⟩

## URLs

- Support URL (required): **[OWNER: URL of the published `docs/store/SUPPORT.md` text]**
- Marketing URL (optional): **[OWNER: URL or leave empty]**
- Privacy policy URL (required): **[OWNER: URL of the published `docs/store/PRIVACY_POLICY.md` text]**

## Category

- Primary: **Books** (the app manages and reads a book library).
- Secondary: **Productivity** or **Utilities**. **[OWNER: choose.]**

## Age rating

Apple's questionnaire as of 2026-12-10 (*Age ratings values and definitions*, <https://developer.apple.com/help/app-store-connect/reference/app-information/age-ratings-values-and-definitions>, and *Set an app age rating*, <https://developer.apple.com/help/app-store-connect/manage-app-information/set-an-app-age-rating>). These pages were read partly through a summary; the group and item names below are from it, and the answer options of some items (Parental Controls, Age Assurance) could not be confirmed. Ratings on iOS 26 and later: 4+, 9+, 13+, 16+, 18+.

| Group | Item | Answer | Why |
|---|---|---|---|
| In-App Controls | Parental Controls | No | None in the app |
| | Age Assurance | No | The app does not check ages |
| Capabilities | Unrestricted Web Access | **No** (see below) | |
| | User-Generated Content | **No** (see below) | |
| | Social Media; Messaging and Chat; Shared Location; Advertising | No | None |
| Mature Themes | Profanity or Crude Humor; Horror/Fear Themes; Alcohol, Tobacco, or Drug Use or References; Dating and Relationships | None | The app ships no such content (see below) |
| Medical or Wellness | Medical or Treatment Information; Health or Wellness Topics | None | |
| Sexuality or Nudity | all items | None | |
| Violence | all items | None | |
| Chance-Based Activities | Gambling; Simulated Gambling; Contests; Loot Boxes | None / No | |

Expected result: **4+**. **[OWNER: confirm each answer in App Store Connect.]**

- **Unrestricted Web Access.** Apple: "Users can navigate to any webpage within the app or freely browse the web. May include: embedded browser functionality or browser app." (yields 16+). Colophon has two web views, neither with an address field: the web sign-in sheet (`BrowserSignIn.swift`), which opens the user's own server and follows its sign-in redirects (plain-HTTP pages only on that server's host), and Server Administration's "On the Web" pages (`SFSafariViewController` on the user's server, `AdminView.swift`). A user cannot type an address in either. However, the sign-in sheet follows any HTTPS link a page offers, and Safari View Controller offers "Open in Safari". The draft answer is **No** because the app does not let users navigate to a page of their choosing. If Apple disagrees, the answer becomes Yes and the rating 16+; restricting the sign-in sheet to the server's host and the gateway hosts it redirects to would remove the question (not done here: it would change sign-in behaviour that the UI suite covers).
- **User-Generated Content.** Apple: "the broad distribution of content created by users as a component of the app's intended user experience." Colophon shows each user only their own server's library; nothing is distributed to other users through the app. **No.**
- **The user's own library.** A library can contain any book its owner stores, as with a file manager or a reader app; the app ships none. Apple's pages do not address content the user supplies privately. **[OWNER: decide whether to raise the rating voluntarily.]**

## Export compliance

Current setting: `ITSAppUsesNonExemptEncryption: false` (`project.yml`, app target; the extensions inherit the question from the app record). Apple (*ITSAppUsesNonExemptEncryption* and *Complying with encryption export regulations*, read 2026-12-10 through Apple's documentation JSON) says to set it to NO when the app, "including any third-party libraries you link against", "either uses no encryption, or only uses encryption that's exempt", and that "the use of encryption that's built into the operating system — for example, when your app makes HTTPS connections using URLSession — is exempt from export documentation upload requirements, whereas the use of proprietary encryption is not." The help page *Export compliance documentation for encryption* (read only through a summary) distinguishes: encryption within the Apple operating system (no documentation), "an industry standard algorithm, not provided within the Apple operating system" (French declaration, only for distribution in France), and proprietary algorithms (CCATS and French declaration).

What the app uses (searched 2026-12-10):

| Use | Provided by | Kind |
|---|---|---|
| HTTPS to the user's server, metadata images | `URLSession` (Apple) | OS encryption |
| Keychain storage of the account | Security framework (Apple) | OS encryption |
| SHA-256 of certificates (fingerprints) and of crash reports (deduplication) | CryptoKit (Apple), `CertificateTrust.swift`, `CrashReportStore.swift` | Hashing, OS |
| EPUB font de-obfuscation (IDPF/Adobe: XOR with a SHA-1 of the book's identifier) | **CryptoSwift 1.10.0**, through Readium's `EPUBDeobfuscator.swift` | Hashing, non-Apple library |
| Readium LCP (DRM decryption) | not linked (`ReadiumLCP` is not a dependency of the app target) | none |

CryptoSwift is linked into the app and **contains** standard ciphers (AES, ChaCha20, …) even though the app only calls SHA-1, through Readium, to undo font obfuscation (not to keep anything confidential). Whether unused library code is removed from the Release binary was not checked. Draft answer: **keep `false`**: the only encryption in use is the operating system's (HTTPS, Keychain); the non-Apple code is used only for hashing for de-obfuscation, which is not encryption for confidentiality. Apple's text does not address this case directly ("uses, accesses, contains, implements, or incorporates encryption" could be read to include a library that merely contains ciphers). **[OWNER: confirm `false`, or answer App Store Connect's questions with CryptoSwift in mind; if in doubt, ask Apple or an export-control adviser. If the app is distributed in France and the answer changes, the French declaration applies.]** Apple also mentions a possible year-end self-classification report to the U.S. government for apps using exempt encryption; not established whether it applies here. **[OWNER]**

## App Review notes

Paste into App Store Connect → App Review Information → Notes (fill the placeholders; the demo server is release plan item 1.14):

> Colophon is a client for Calibre-Web-Automated (CWA) and its relatives Calibre-Web-NextGen and Calibre-Web, open-source ebook servers that people host themselves. The app has no server or account of its own and does nothing without such a server, so please use our demo server, which runs CWA:
>
> Server address: [OWNER: https://demo address]
> User name: [OWNER]   Password: [OWNER]
>
> On first launch, skip or read the short introduction, enter the address, choose "Password", enter the user name and password and tap Connect. The library (public-domain books) syncs in a few seconds.
>
> In five minutes:
> 1. Home & Search tabs: browse Continue Reading, Favorites, and Recently Added on Home; switch to the Search tab, search for "Holmes", tap Filters and pick a series or tag.
> 2. Open "Dracula": toggle Favorite in the action row (syncs with a private Favorites shelf on the server), then tap the top-right "…" menu → Edit Metadata…, add a tag, tap Save (the app re-reads the book from the server to confirm the change), and remove the tag again.
> 3. Tap Read on a book: it downloads and opens in the offline reader; swipe to turn pages, tap the middle to show/hide the floating controls, and tap "…" at the bottom right for Contents and Themes & Settings.
> 4. On the book detail page, tap the top-right "…" menu → Fetch Metadata…: results come from the metadata sources the demo server is configured with, and can be compared field by field before anything is saved.
> 5. Settings → Wishlist (in the Library section) → Scan ISBN: point the camera at any book barcode to see whether it is in the library (needs a device with a camera).
> 6. The share extension: in Files, share an .epub file to "Add to Colophon" to upload it. [OWNER: say whether the demo account may upload, and that the demo server is reset regularly]
>
> App Transport Security: Colophon is a client for Calibre-Web-Automated, Calibre-Web-NextGen and Calibre-Web, servers people host themselves, usually at home. Users type their own server's address, and such servers are often reachable only over plain HTTP at a name we cannot know in advance (for example http://books.lan, http://books.home.arpa or a private VPN name). App Transport Security exceptions must name domains in the Info.plist, and NSAllowsLocalNetworking does not cover these names, so NSAllowsArbitraryLoads is the only setting that lets these users connect. The app does not use plain HTTP silently: for every address other than the device itself, the user must turn on "Use Plain HTTP" after a warning that the password and library travel unencrypted (a stronger warning for addresses that look like they are on the internet), and the app recommends HTTPS. Nothing is sent to a plain-HTTP address before that. HTTPS servers are verified as usual. The app contacts no server of ours; it only connects to the address the user enters. The review demo server uses HTTPS with a public certificate.
>
> Camera: used only to scan ISBN barcodes and to photograph a book cover. Local network: used only to reach the user's own server at home.
>
> Contact: [OWNER: name, phone, e-mail for App Review]

Before submitting: check each step against the demo server ([OWNER]: menus and names above follow the code on 2026-12-12, `docs/STATUS.md`); make sure the demo account has the edit and upload permissions the notes promise, and that "Dracula" exists there or change the example.
