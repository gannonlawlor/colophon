# Support page (draft for the owner)

> **Draft**, 2026-12-10 (release plan item 1.11). Publish at the support URL given in App Store Connect. Placeholders: **[OWNER: …]**. Sentences marked ⟨versions⟩ follow the current code (`ServerSupport`) and must be updated when the version test matrix (release plan item 1.1) sets the supported range. Menu names follow the code on 2026-12-11.

---

## Colophon support

Colophon is an iPhone and iPad app for **your own Calibre-Web-Automated server**. It does not provide books or a server. For help: **[OWNER: contact e-mail or form]**. Please include a diagnostics file if you can (see the last question).

### What do I need?

A [Calibre-Web-Automated](https://github.com/crocodilestick/Calibre-Web-Automated) (CWA) server that your iPhone or iPad can reach, and an account on it. ⟨versions⟩ Colophon works with CWA **4.x** and is tested with **4.0.7 and 4.0.8**. Other 4.x versions connect read-only until you turn editing on (below). Other major versions and plain Calibre-Web (without "Automated") are not supported yet; Colophon tells you when it finds one.

### What address do I type?

The address you use for CWA's web page in a browser, for example `https://books.example.com` or `http://192.168.1.20:8083`. Include the port if your browser needs one (CWA's default is 8083), and the path if CWA runs below one (for example `https://example.com/calibre`). Tap **Which Address?** on the sign-in screen for help, and **Test Address** to check it before signing in. You can add more addresses for the same server later (Settings → Server Addresses), for example one at home and one for when you're away; Colophon uses the first one that answers.

If your server is on your home network, iOS asks whether Colophon may find devices on your local network. Allow it; if you said Don't Allow, turn it on in Settings → Privacy & Security → Local Network → Colophon. Test Address tells you when this is the problem.

### My server uses plain HTTP, or its own certificate

- **Plain HTTP** (`http://`): Colophon sends nothing to the address until you turn on **Use Plain HTTP** for it, after a warning that your password and library travel unencrypted. That is reasonable on a network you trust or over a VPN such as Tailscale; over the internet, set up HTTPS instead.
- **A certificate iOS doesn't trust** (self-signed, or from your own certificate authority): Test Address shows the certificate's SHA-256 fingerprint. Compare it with your server's and trust it for that address. If the certificate later changes, Colophon stops and asks again, because a changed certificate can mean someone is intercepting the connection. Renewing a certificate from a public authority (for example Let's Encrypt) needs nothing from you. Colophon forgets a trusted certificate when you sign out or remove that address, so after signing in again it shows the certificate and asks once more.

### How can I sign in?

- **Password**: CWA's user name and password. Colophon keeps them in the iOS Keychain so it can sign in again when the session ends.
- **Web Page**: for servers behind a sign-in page such as a single sign-on gateway (Authelia, Authentik and similar) or CWA's own OAuth. You sign in in a web view; Colophon keeps the resulting session cookies, not a password, and asks you again when the session ends.
- **Headers Only**: for gateways that sign in requests with a header (for example a service token) and CWA's reverse-proxy header login. Add the headers to the address; no password is used.

CWA limits sign-in attempts (by default 3 a minute and 40 a day per user), so Colophon reuses its session and spaces out attempts.

### Why can't I edit books?

There are three possible reasons; Colophon says which on the button you tap:

1. **Your account lacks the permission.** Editing, uploading, deleting and admin tasks follow your CWA account's roles. Ask the server's administrator, or see Settings → Account → Permissions → What You Can Do.
2. **The server version hasn't been tested with Colophon.** ⟨versions⟩ On a CWA 4.x version other than 4.0.7 and 4.0.8, Colophon starts read-only, because some edits rely on exactly how that version behaves. Go to **Settings → Editing → Turn On Editing…**. This runs a quick check (below) and, if it passes, turns editing on for that version. After a server update, Colophon asks again.
3. **You're offline or the server can't be reached.** Browsing works; changes wait until the server is back.

### What does the editing check change?

It picks the oldest book in your library that has no series, raises its series number by one, checks that exactly that change arrived, and writes the original value back, checking again. Nothing else is touched. Two side effects can't be avoided: the book's "modified" time changes, and CWA may rewrite the metadata stored inside that book's file. Your account needs the edit permission for the check. If the check fails, editing stays off and Colophon tells you what it found.

### Fetch Metadata finds nothing

Fetch Metadata asks the metadata sources **your server** offers (CWA's providers, such as Google Books or Amazon), through your server. If it finds nothing:

- The providers may be switched off for your account or for the whole server (CWA's admin settings). Colophon says so.
- You may have skipped them in Colophon (Fetch Metadata → Providers).
- Your server may not be able to reach the providers, or they may have no record of the book. Try a shorter title, or the ISBN.
- The **Search Details** screen shows what was asked of each provider and how it answered; **Share Details** sends that to someone helping you.

### Why do metadata results show a placeholder instead of a cover?

The covers in Fetch Metadata and ISBN results are on the provider's own website (for example Google's or Amazon's). Loading one tells that website your device's IP address and which book you looked up, so Colophon doesn't load them by itself. Tap **Load Preview** to see one cover, or turn on **Settings → Privacy → Load Cover Previews from Providers** to always load them. You can apply a provider's cover without a preview: your server downloads it.

### A book shows no pictures, or a different font, from the web

The reader shows only what is inside the book file. If a book refers to pictures, fonts or pages on the web, Colophon doesn't load them, and scripts in books don't run, so the website can't learn what you're reading. A web link you tap in a book opens in Safari.

### Kobo position sync and the Kobo edition

- **Sync Position with Kobo** (Settings → Reading) shares your reading position with your server's Kobo sync, so a Kobo e-reader synced with the same CWA account and Colophon pick up where the other left off. Your server needs Kobo sync turned on. Colophon reads your Kobo token from the server; if it can't, paste it under Settings → Reading (the token or the whole `api_endpoint` line). Positions are stored on your server.
- **Download Kobo Edition** (off by default) downloads books as KEPUB, the format Kobo devices use, so both land on the same sentence. The first time, CWA converts the book and **adds a KEPUB file to it in your library**. Without it, Colophon reads the EPUB and shares positions as percentages.

### Where is my data, and how do I remove it?

Colophon has no server of its own and collects nothing (see the privacy policy: **[OWNER: privacy policy URL]**). On your device it keeps your sign-in in the Keychain, a copy of your library's catalogue and covers, books you downloaded, your wishlist and settings.

- **Sign Out** (bottom of Settings) removes the sign-in, the certificates you trusted, the catalogue, covers and cover previews, downloads, pending uploads and the Spotlight and widget entries. It keeps the wishlist and your settings.
- **Clear Caches** (Settings → Offline) removes downloaded covers, offline covers and cover previews from providers.
- **Deleting the app** removes everything. (If you install it again, it removes any sign-in an earlier installation left in the Keychain.)
- Changes you made and books you uploaded are on your server, and stay there.

### How do I send diagnostics, and what's in the file?

**Settings → Diagnostics → Export Diagnostics…** shows the whole file before you share it. It contains the app, iOS and server versions; counts (books, shelves, downloads), sync and connection states and recent errors; your sign-in method and permissions; which features are on (for example Load Cover Previews from Providers); recent log lines from this launch; and crash and hang reports iOS gave the app. Passwords, tokens, cookies, header values, server addresses (replaced by "host-1" and so on), user names, e-mail addresses, file paths and your books' titles, authors and series are removed or replaced. Nothing is sent until you share the file yourself. Crash reports stored on the device can be deleted there too (**Delete Reports**).
