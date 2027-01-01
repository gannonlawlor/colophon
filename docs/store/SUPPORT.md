# Support page (draft for the owner)

> **Draft**, 2026-12-12 (release plan item 1.11). Publish at the support URL given in App Store Connect. Placeholders: **[OWNER: …]**. Sentences marked ⟨versions⟩ follow the current code (`ServerSupport`: tested with CWA 4.0.6, 4.0.7, 4.0.8 and 5.0.0, Calibre-Web-NextGen 4.1.121 and Calibre-Web 0.6.28; updated 2027-01-01). Menu names follow the code on 2026-12-12.

---

## Colophon support

Colophon is an iPhone and iPad app for **your own Calibre-Web-Automated, Calibre-Web-NextGen or Calibre-Web server**. It does not provide books or a server. For help: **[OWNER: contact e-mail or form]**. Please include a diagnostics file if you can (see the last question).

### What do I need?

One of these servers, which your iPhone or iPad can reach, and an account on it: ⟨versions⟩

| Server | Works with | Tested with |
|---|---|---|
| [Calibre-Web-Automated](https://github.com/crocodilestick/Calibre-Web-Automated) (CWA) | 4.x and 5.x | 4.0.6, 4.0.7, 4.0.8 and 5.0.0 |
| [Calibre-Web-NextGen](https://github.com/new-usemame/Calibre-Web-NextGen) | 4.x | 4.1.121 |
| [Calibre-Web](https://github.com/janeczku/calibre-web) | 0.6.28 and later | 0.6.28 |

Other versions in the second column connect read-only until you turn editing on (below). Older versions are not supported; Colophon tells you when it finds one. This page says CWA for all three unless they differ.

Some features depend on the server. On CWA 5, a format can't be added to an existing book, and Colophon shows the library assigned to your account. Calibre-Web has no magic shelves and none of CWA's administration tools, and its Kobo token has to be pasted.

### What address do I type?

The address you use for CWA's web page in a browser, for example `https://books.example.com` or `http://192.168.1.20:8083`. Include the port if your browser needs one (CWA's default is 8083), and the path if CWA runs below one (for example `https://example.com/calibre`). Tap **Which Address?** on the sign-in screen for help, and **Test Address** to check it before signing in. You can add more addresses for the same server later (**Settings → Server**), for example one at home and one for when you're away; Colophon uses the first one that answers.

If your server is on your home network, iOS asks whether Colophon may find devices on your local network. Allow it; if you said Don't Allow, turn it on in Settings → Privacy & Security → Local Network → Colophon. Test Address tells you when this is the problem.

### My server uses plain HTTP, or its own certificate

- **Plain HTTP** (`http://`): Colophon sends nothing to the address until you turn on **Use Plain HTTP** for it, after a warning that your password and library travel unencrypted. That is reasonable on a network you trust or over a VPN such as Tailscale; over the internet, set up HTTPS instead.
- **A certificate iOS doesn't trust** (self-signed, or from your own certificate authority): Test Address shows the certificate's SHA-256 fingerprint. Compare it with your server's and trust it for that address. If the certificate later changes, Colophon stops and asks again, because a changed certificate can mean someone is intercepting the connection. Renewing a certificate from a public authority (for example Let's Encrypt) needs nothing from you. Colophon forgets a trusted certificate when you sign out or remove that address, so after signing in again it shows the certificate and asks once more.

### How can I sign in?

- **Password**: CWA's user name and password. Colophon keeps them in the iOS Keychain so it can sign in again when the session ends.
- **Web Page**: for servers behind a sign-in page such as a single sign-on gateway (Authelia, authentik and similar) or CWA's own OAuth. You sign in in a web view; Colophon keeps the resulting session cookies, not a password, and asks you again when the session ends.
- **Headers Only**: for gateways that sign in requests with a header (for example Authelia with its user name and password as a header, or a service token) together with CWA's reverse-proxy header login. Add the headers to the address; no password is used.

Which one fits which gateway: see *Sign-in gateways* below.

CWA limits sign-in attempts (by default 3 a minute and 40 a day per user), so Colophon reuses its session and spaces out attempts.

### Sign-in gateways (Authelia, authentik, oauth2-proxy, Cloudflare Access, a proxy password)

Many servers put a sign-in gateway or a password-protected reverse proxy in front of CWA. **Test Address** recognises the common ones and suggests a method; tap **Use …** to take it. The table says what to choose. "Gateway + CWA login" means the gateway checks you first and CWA's own sign-in page still follows; "single sign-on" means the gateway tells CWA who you are with a header (CWA: Admin → Configuration → **Allow Reverse Proxy Authentication**, with the header the gateway sends).

| Your setup | Choose | Notes |
|---|---|---|
| Authelia, gateway + CWA login | **Web Page** | Sign in at Authelia, then on CWA's page. Verified (Authelia 4.39 behind Caddy, also with CWA under a path such as `/books/`). |
| Authelia, single sign-on (Remote-User) | **Web Page**, or **Headers Only** with **Add Proxy Password** (your Authelia user name and password) | Web Page verified: you sign in at Authelia only. Authelia also accepts its own user name and password as an `Authorization` header, so Headers Only works without a web page and without the session ending (checked against Authelia, not run in the app). |
| authentik proxy provider (forward auth) | **Web Page** | Not verified: Test Address recognises its sign-in, but the full sign-in was not run. |
| oauth2-proxy (with any OpenID Connect provider) | **Web Page** | Verified (oauth2-proxy 7.12 with Dex). The provider may ask you to allow access once (oauth2-proxy's default `--approval-prompt=force`); CWA's own page follows unless CWA trusts a header from oauth2-proxy. |
| CWA's own OAuth/OpenID Connect button | **Web Page** (choose it yourself: Test Address sees CWA and suggests Password) | Verified with CWA's generic OpenID Connect and Dex: tap the provider's button on CWA's page. GitHub works the same way; Google refuses sign-in inside apps. See *CWA's own OpenID Connect* below for the server side. |
| A proxy that asks for a user name and password (HTTP Basic: nginx `auth_basic`, Caddy `basic_auth`, Traefik `basicAuth`) | **Password** (CWA's account) + **Add Proxy Password** under Custom Headers (the proxy's account) | Verified (Caddy `basic_auth`). The proxy's password goes on every request to that address only. Colophon then reads book details from CWA's pages instead of its OPDS feeds, because those use the same header for CWA's own password. |
| Cloudflare Access, people sign in | **Web Page** | Not verified (cannot be run locally). Sign-in goes to `<team>.cloudflareaccess.com`; Colophon keeps the `CF_Authorization` cookie. |
| Cloudflare Access with a service token | **Password** (or Headers Only if the gateway also signs you in to CWA) + two custom headers `CF-Access-Client-Id` and `CF-Access-Client-Secret` | Not verified. The token never expires the way a web session does. |
| Tailscale Serve | **Password** (or **Headers Only** with CWA's header login set to `Tailscale-User-Login`) | Not verified. Serve adds the signed-in tailnet user's login as a header and removes any copy a client sends. Funnel (public) traffic carries no identity: use Password there. |

**What to let through the gateway.** Colophon sends these requests to the same address; a gateway must pass them with the session or headers above:

- everything under the address (pages, `/ajax/…`, covers, `/download/…`, `/upload`, `/opds/…`), including `OPTIONS` requests (Colophon uses them to learn which features the server has) and uploads in the background;
- **`/kobo/…` without the gateway's sign-in.** Reading positions and a Kobo e-reader both use these routes, and neither can sign in at a web page; the token in the path still protects them. In Authelia add a rule `resources: ['^/kobo/']` with `policy: bypass`; in authentik add `^/kobo/` to the provider's *Unauthenticated Paths*; in Cloudflare Access add a bypass or "public path" for `/kobo/*`; for oauth2-proxy use `--skip-auth-route=^/kobo/`. If a gateway stops them, **Settings → Kobo Sync** says "A sign-in gateway in front of the server … stops Kobo requests" and positions stay on the device.

**Single sign-on safety.** With Allow Reverse Proxy Authentication on, anyone who can reach CWA without the gateway can claim to be any user by sending that header. Make CWA reachable only through the gateway, and make the gateway remove the header from incoming requests (Caddy: `request_header -Remote-User` inside the same `route` as `forward_auth`; nginx: `proxy_set_header Remote-User $user;` from the auth answer). A second address in Colophon that skips the gateway (for example `http://192.168.1.20:8083` at home) then needs its own sign-in, and with single sign-on it should not exist at all.

**Its own certificate.** If the gateway uses a private certificate authority or a self-signed certificate (Caddy's `tls internal`, a home CA), Colophon asks you to trust the server's certificate in Test Address, and the gateway's sign-in page's certificate in the sign-in sheet. Compare each fingerprint with the server's. Installing your CA on the device (Settings → General → VPN & Device Management, then General → About → Certificate Trust Settings) avoids both questions.

**When the session ends.** With Web Page, Colophon asks you to **Sign In Again** when the gateway's session or CWA's ends, and the page then needs only the part that ended. A change you were making when it ended is not sent twice; repeat it after signing in.

**A second address** (for example the server's address at home, without the gateway). A web sign-in belongs to the address it was made at. When Colophon switches to the other address, it asks you to sign in there once (on CWA's page); with Password it signs in there by itself. If the gateway's proxy answers "Bad Gateway" (502, 503 or 504) because the server behind it is down, Colophon tries the other address too. If the gateway's sign-in page uses a private certificate you trusted in the sign-in sheet, that trust stays with the address it belongs to and goes when you remove the address.

**CWA's own OpenID Connect** (Admin → Configuration → Login type OAuth, generic provider). Three things on the server side decide whether it works, in Colophon as in a browser:

- the provider must be at an `https://` address: CWA refuses a plain-HTTP provider;
- CWA must trust the provider's certificate: with a private CA, add it to the CA bundle of CWA's container (CWA checks it);
- CWA reads the user name from the claim set in the provider's settings (`preferred_username` unless changed); if the provider does not send it, sign-in fails with "missing required fields".

Two side effects matter for Colophon. Turning OAuth login on makes CWA mark its session cookie *Secure*, so **no sign-in can last at a plain-HTTP address** (`http://…`) of that server: use its `https://` address (with Password, Colophon says so when you connect). And setting CWA's **OAuth redirect host** sends every sign-in, from any address, to that one host, which breaks a second address and a gateway on another name: leave it empty unless you have a single address.

### Why can't I edit books?

There are three possible reasons; Colophon says which on the button you tap:

1. **Your account lacks the permission.** Editing, uploading, deleting and admin tasks follow your CWA account's roles. Ask the server's administrator, or see **Settings → Server & Editing → Permissions**.
2. **The server version hasn't been tested with Colophon.** ⟨versions⟩ On a version other than those listed under [What do I need?](#what-do-i-need), Colophon starts read-only, because some edits rely on exactly how the server behaves. So it does on a Calibre-Web server when your account isn't an administrator's, because Calibre-Web shows its version to administrators only. Go to **Settings → Server & Editing → Turn On Editing…**. This runs a quick check (below) and, if it passes, turns editing on for that version. After a server update, Colophon asks again.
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

### How do Favorites work?

Tap **Favorite** on any book's detail page (or long-press a book in Home, Library, or Search) to favorite it. Colophon syncs favorites using a private **Favorites** shelf on your CWA server (creating one automatically the first time you favorite a book, or reusing an existing `Favorites` / `Favourites` shelf). Your favorited books appear in the **Favorites** row on the **Home** tab and stay in sync across your devices and CWA's web interface.

### Kobo position sync and the Kobo edition

- **Sync Position with Kobo** (**Settings → Kobo Sync**) shares your reading position with your server's Kobo sync, so a Kobo e-reader synced with the same CWA account and Colophon pick up where the other left off. Your server needs Kobo sync turned on. Colophon reads your Kobo token from the server; if it can't, paste it under **Settings → Kobo Sync** (the token or the whole `api_endpoint` line). Positions are stored on your server.
- **Download Kobo Edition** (off by default) downloads books as KEPUB, the format Kobo devices use, so both land on the same sentence. The first time, CWA converts the book and **adds a KEPUB file to it in your library**. Without it, Colophon reads the EPUB and shares positions as percentages.

### Where is my data, and how do I remove it?

Colophon has no server of its own and collects nothing (see the privacy policy: **[OWNER: privacy policy URL]**). On your device it keeps your sign-in in the Keychain, a copy of your library's catalogue and covers, books you downloaded, your wishlist and settings.

- **Sign Out** (bottom of Settings) removes the sign-in, the certificates you trusted, the catalogue, covers and cover previews, downloads, pending uploads and the Spotlight and widget entries. It keeps the wishlist and your settings.
- **Clear Caches** (**Settings → Offline & Storage**) removes downloaded covers, offline covers and cover previews from providers.
- **Deleting the app** removes everything. (If you install it again, it removes any sign-in an earlier installation left in the Keychain.)
- Changes you made and books you uploaded are on your server, and stay there.

### How do I send diagnostics, and what's in the file?

**Settings → Diagnostics → Export Diagnostics…** shows the whole file before you share it. It contains the app, iOS and server versions; counts (books, shelves, downloads), sync and connection states and recent errors; your sign-in method and permissions; which features are on (for example Load Cover Previews from Providers); recent log lines from this launch; and crash and hang reports iOS gave the app. Passwords, tokens, cookies, header values, server addresses (replaced by "host-1" and so on), user names, e-mail addresses, file paths and your books' titles, authors and series are removed or replaced. Nothing is sent until you share the file yourself. Crash reports stored on the device can be deleted there too (**Delete Reports**).
