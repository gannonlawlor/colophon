# App Store listing (draft for the owner)

> **Draft**, 2026-12-10 (release plan item 1.15). Decisions left to the owner are marked **[OWNER: …]**. Lengths were counted with a script; Apple's limits are from *Creating your product page* (<https://developer.apple.com/app-store/product-page/>) and *Platform version information* (<https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information>), read 2026-12-10: name 30 characters, subtitle 30, promotional text 170 (changeable at any time without a new version), description 4,000, keywords 100 (bytes on one page, characters on the other; the drafts below fit both), What's New 4,000. Parts of those pages were read only through a summary, so check the limits in App Store Connect when entering the text.
>
> Sentences that state the supported server versions are marked ⟨versions⟩: they follow the current code (`ServerSupport`: CWA 4.x, tested with 4.0.6, 4.0.7 and 4.0.8 since the version matrix of 2026-12-10 and the 4.0.6 rerun of 2026-12-11, other 4.x read-only until editing is turned on; 3.x refused) and must be updated whenever `docs/COMPATIBILITY.md` changes the tested set.

## Name

"Colophon" is a working name. **[OWNER: choose the name.]** Whether a name is free to use (App Store availability, trademarks) is the owner's check (release plan item 1.13); nothing here asserts it. Options in the same spirit, each to be checked the same way: Colophon, Colophon for Calibre-Web, Colophon Library. Using "Calibre" or "Calibre-Web" in the name itself is a trademark question as well: describe compatibility in the description instead.

## Subtitle (30)

Pick one:

- `Your self-hosted book library` (29)
- `Manage your home ebook server` (29)

## Promotional text (170)

> Browse, edit and read the library on your own Calibre-Web-Automated server, even offline. Fix metadata, organise shelves, upload books and sync reading positions. (162)

## Description

(About 2,300 characters.)

> Colophon is a fast, native library manager for Calibre-Web-Automated, the ebook server you host yourself. It keeps a copy of your library's catalogue on your iPhone or iPad, so browsing and searching are instant and keep working when you're away from home.
>
> Colophon requires your own Calibre-Web-Automated server (version 4) and an account on it. It does not include, sell or find books: it shows and manages the library you already have. ⟨versions⟩
>
> BROWSE AND SEARCH
> • Search your whole library instantly, and filter by author, series, tag, format, language, publisher, and read or archived state
> • Grid or list, sorted by date added, title, author or series
> • Recently Added, shelves and a Continue Reading row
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
> • Download EPUB, Kobo edition (KEPUB) or PDF files and read them in the app, offline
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
>
> PRIVATE BY DESIGN
> Colophon has no account, no analytics and no tracking. It talks to your server and nothing else of ours. Your library stays between your device and your server.
>
> Calibre-Web-Automated is an independent open-source project; Colophon is not affiliated with it.

Checks before entering it:

- **[OWNER: confirm the last sentence and how to name the projects]**; keep "Calibre-Web-Automated" spelled as the project spells it.
- Every bullet was checked against `docs/STATUS.md` and the code on 2026-12-10. Features not claimed on purpose: plain Calibre-Web, other servers, OPDS catalogues, in-book search/highlights (reader R3 is not built), multiple profiles, iCloud sync.
- "Works offline": browsing, search and reading are offline; edits need the server (the app says so when offline).

## Keywords (100)

`ebook,library,metadata,epub,kepub,self-hosted,homelab,books,catalog,shelves,isbn,scanner,tags,reader` (100)

Apple's guidelines restrict other companies' trademarks in keywords; "calibre", "cwa" and "kobo" were left out for that reason. **[OWNER: decide whether to use any of them; the App Review Guidelines were not re-read for this draft.]**

## What's New in 1.0

> The first release. Browse, search, edit and read the library on your own Calibre-Web-Automated server, from your iPhone or iPad.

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

> Colophon is a client for Calibre-Web-Automated (CWA), an open-source ebook server that people host themselves. The app has no server or account of its own and does nothing without a CWA server, so please use our demo server:
>
> Server address: [OWNER: https://demo address]
> User name: [OWNER]   Password: [OWNER]
>
> On first launch, skip or read the short introduction, enter the address, choose "Password", enter the user name and password and tap Connect. The library (public-domain books) syncs in a few seconds.
>
> In five minutes:
> 1. Library tab: scroll, search for "Holmes", open Filters and pick a series or tag.
> 2. Open "Dracula": the detail page shows the metadata; tap Edit, add a tag, tap Save (the app re-reads the book from the server to confirm the change), then remove the tag again.
> 3. On a book, tap Read: it downloads and opens in the reader; swipe to turn pages, tap the middle for the controls.
> 4. On the same page, tap Fetch Metadata: results come from the metadata sources the demo server is configured with, and can be compared field by field before anything is saved.
> 5. Settings → Wishlist (in the Library section) → Scan ISBN: point the camera at any book barcode to see whether it is in the library (needs a device with a camera).
> 6. The share extension: in Files, share an .epub file to "Add to Colophon" to upload it. [OWNER: say whether the demo account may upload, and that the demo server is reset regularly]
>
> App Transport Security: [paste the justification from docs/DISTRIBUTION.md, "Review notes justification"]. The demo server uses HTTPS with a public certificate.
>
> Camera: used only to scan ISBN barcodes and to photograph a book cover. Local network: used only to reach the user's own server at home.
>
> Contact: [OWNER: name, phone, e-mail for App Review]

Before submitting: check each step against the demo server ([OWNER]: menus and names above follow the code on 2026-12-10, `docs/STATUS.md`); make sure the demo account has the edit and upload permissions the notes promise, and that "Dracula" exists there or change the example.
