# Distribution

Colophon builds one variant: a Calibre-Web library manager, configurations `Debug` and `Release`. Until 2026-12-10 there was a second, `Store`, configuration that left out the Shelfmark integration (search and download through a second server) for App Store review; that integration was removed from the app altogether, and the `Store` configuration and `make build-store` with it.

## Building

Simulator, Debug:

```sh
make build            # scripts/build.sh
make test             # unit tests
make test-optimized   # the same unit tests compiled with optimisation, as Release is
```

On a device or for TestFlight: `make testflight BUILD=<n>` archives Release and uploads it; or open the generated `Colophon.xcodeproj` (`make generate`), choose the `Colophon` scheme, Release configuration (Product → Archive uses Release), and sign with team `6EFWX7FRKP`. See "Run on your iPhone" in `docs/STATUS.md`.

## Network security (App Transport Security)

Colophon talks to a server the user runs, at an address the user types. Many such servers have no certificate and a name nobody can list in advance: `http://192.168.1.20:8083`, `http://nas.local`, `http://books.lan`, `http://books.home.arpa`, a Tailscale or other mesh-VPN name, or a public name that resolves to a home address on the home network (split DNS). Plain HTTP to named hosts is allowed (release plan item 1.6, decided 2026-12-10).

**ATS configuration** (`project.yml` → `App/Info.plist` and `ShareUpload/Info.plist`, identical; the widget makes no network requests):

| Key | Value |
|---|---|
| `NSAllowsArbitraryLoads` | `true`, and nothing else in `NSAppTransportSecurity` |

Why nothing narrower works (Apple's `NSAppTransportSecurity`, `NSAllowsArbitraryLoads`, `NSAllowsLocalNetworking` and `NSExceptionDomains` pages, read 2026-12-10):

- `NSAllowsLocalNetworking` covers only IP addresses, unqualified names and `.local` names. `books.lan`, `books.home.arpa` and VPN names are none of these.
- `NSExceptionDomains` names domains (or, since iOS 17, IP addresses and CIDR ranges) in the `Info.plist`; it cannot be extended at run time, so it cannot cover a name the user types. Listing private-use suffixes (`lan`, `home.arpa`, `internal`) would still miss VPN domains and split-DNS names.
- On iOS 10 and later, `NSAllowsArbitraryLoads` is **ignored** when `NSAllowsLocalNetworking`, `NSAllowsArbitraryLoadsInWebContent` or `NSAllowsArbitraryLoadsForMedia` is present. So the earlier `NSAllowsLocalNetworking` key (and the `ts.net` exception, which arbitrary loads make redundant) had to go, and none of the three may be added back. `PlainHTTPGateTests.atsAllowsArbitraryLoadsAndNothingThatWouldCancelIt` checks the built app's `Info.plist`.
- `NSAllowsArbitraryLoadsInWebContent` is not needed for the web sign-in sheet: with arbitrary loads and none of the keys above, ATS does not restrict `WKWebView` either, and adding it would switch arbitrary loads off for everything else.

What ATS no longer does, and what the app does instead:

- **Plain HTTP needs an explicit acceptance per address** ("Use Plain HTTP", with what travels unencrypted), except to this device itself (`127.0.0.1`, `localhost`). Until it is given, nothing is sent to that address: not Test Address's probe, not Connect, not the failover probes, not the share extension (`ServerAddress.isAllowed`; `PlainHTTPGateTests`, `ConnectionSecurityTests`). Addresses stored by earlier builds count as accepted. This acceptance is now the only gate, so its wording follows the address (`PlainHTTPExposure`): Tailscale (encrypted by WireGuard), a private address (private and link-local IPs, single-label names, `.local`, `.lan`, `.home.arpa`, `.internal` and similar: "only on a network you trust"), or anything else, which reads as an address on the internet and gets the strongest text ("Use Plain HTTP over the Internet", in red: the password, session and library cross the internet unencrypted; use https://). Every variant recommends https.
- **The web sign-in sheet** follows plain-HTTP pages only on the accepted server's own host (and this device); a gateway's redirect to an `http://` sign-in page elsewhere is refused with an explanation (`BrowserSignInModel.allowsPage`).
- **HTTPS is unchanged** for trust: the system's evaluation still applies, and self-signed certificates are **trusted on first use**. A certificate the system trusts is used as usual (not pinned, so renewals keep working). One it does not trust is refused until the user trusts it for that address after seeing its SHA-256 fingerprint (Test Address). A later, different certificate at that address is refused with a warning until the user explicitly trusts the new one. The pins live in the App Group's defaults, shared by the app, its background uploads, the share extension and the web sign-in sheet; they are fingerprints, not secrets. What arbitrary loads do relax for HTTPS is ATS's *extended* checks (minimum TLS 1.2, forward secrecy); URLSession's own defaults still negotiate TLS 1.2 or later.
- Requests that carry no credentials and were blocked before when plain: a cover preview from a metadata provider's result and a cover URL the user types (`URLSession.shared`) may now load over `http://`.

**Review notes justification** (paste into App Review notes; Apple asks for one when `NSAllowsArbitraryLoads` is set):

> Colophon is a client for Calibre-Web-Automated, a server people host themselves, usually at home. Users type their own server's address, and such servers are often reachable only over plain HTTP at a name we cannot know in advance (for example http://books.lan, http://books.home.arpa or a private VPN name). App Transport Security exceptions must name domains in the Info.plist, and NSAllowsLocalNetworking does not cover these names, so NSAllowsArbitraryLoads is the only setting that lets these users connect. The app does not use plain HTTP silently: for every address other than the device itself, the user must turn on "Use Plain HTTP" after a warning that the password and library travel unencrypted (a stronger warning for addresses that look like they are on the internet), and the app recommends HTTPS. Nothing is sent to a plain-HTTP address before that. HTTPS servers are verified as usual. The app contacts no server of ours; it only connects to the address the user enters. The review demo server uses HTTPS with a public certificate.

## Privacy manifests

Each bundle has a `PrivacyInfo.xcprivacy` (`App/`, `ShareUpload/`, `Widgets/`; XcodeGen copies each into its target's resources because it sits in the target's source folder). Checked in the built products: `Colophon.app/PrivacyInfo.xcprivacy`, `Colophon.app/PlugIns/ShareUpload.appex/PrivacyInfo.xcprivacy`, `Colophon.app/PlugIns/Widgets.appex/PrivacyInfo.xcprivacy`.

All three: `NSPrivacyTracking` false, no tracking domains, no collected data types. Colophon has no analytics, crash reporter, ads or server of its own; everything it sends goes to the user's own Calibre-Web server (and Kobo positions to that server's Kobo sync), which Apple's definition of collection ("transmitting data off the device" to the developer or third parties) does not cover. The App Store privacy label should then be "Data Not Collected"; that is the owner's call to confirm.

Required-reason APIs, from a search of the app's code, the local packages and the linked third-party sources (reason codes from Apple's "NSPrivacyAccessedAPIType" page, read 2026-12-10):

| Bundle | Category | Reason | Why |
|---|---|---|---|
| App | `UserDefaults` | `CA92.1` | The app's own preferences (browsing, reader, Kobo, providers). |
| App | `UserDefaults` | `1C8F.1` | The App Group suite shared with the extensions: the active address, certificate pins, login attempts. |
| App | `FileTimestamp` | `C617.1` | Linked code without a manifest of its own: `Zip` (marmelroy, pulled in by Readium) reads and sets `creationDate`/`modificationDate` on book files inside the app container. The app's own code only reads file sizes (`attributesOfItem`, `fileSizeKey`), which are not on Apple's list. |
| ShareUpload | `UserDefaults` | `1C8F.1`, `CA92.1` | The App Group suite (address, pins, login attempts) and `AppConfiguration`'s own-defaults switches, compiled into the extension. |
| Widgets | none | | Reads the App Group snapshot file; no listed API. |

Not used anywhere: system boot time (`systemUptime`, `mach_absolute_time`), disk space, active keyboards.

Third-party manifests (in `SourcePackages/checkouts`, as resolved): **GRDB** 7.12.1 ships one (empty: no APIs, no data) as `GRDB_GRDB.bundle`; **ZIPFoundation** 3.0.2 ships one (file timestamps, `3B52.1`) as `ReadiumZIPFoundation_ReadiumZIPFoundation.bundle`; **CryptoSwift** 1.10.0 ships one (empty); **UnrarKit** 2.11.0-beta2 ships one (file timestamps, `C617.1` and `3B52.1`; no tracking, no data collected) as `UnrarKit_UnrarKit.bundle`. **Nuke** 13.2.3, **SwiftSoup** 2.14.8, **Readium** 3.11.1, **Zip** 2.1.2, **Fuzi** 4.0.1 and **DifferenceKit** 1.3.0 ship none; of these only Zip uses a listed API (covered in the app's manifest above) and Readium references `UserDefaults.standard` in a legacy-preferences helper Colophon does not call (covered by the app's `UserDefaults` entry anyway). Nuke's disk cache uses `contentAccessDateKey`, which is not on the list. GCDWebServer and SQLite.swift are resolved (Readium's package lists them) but not linked into the app.

Re-check when a dependency is added or updated: search its sources for the APIs on Apple's list, and look for a `PrivacyInfo.xcprivacy` in its checkout.

## Local network permission

`NSLocalNetworkUsageDescription` is in the app's `Info.plist` (`project.yml`): iOS shows it the first time Colophon connects to a server on the Wi-Fi or Ethernet network. Following Apple's TN3179 it is only in the app, not the share extension: extensions share the app's Local Network privilege, and Apple says to put the key in the app's `Info.plist`, "not to the app extension's". The widget makes no network requests.

If the user says Don't Allow (or turns it off later in Settings → Privacy & Security → Local Network), connections to a server on that network fail. URLSession does not report this as a distinct error (Apple documents none; it looks like a timeout, "offline" or, for `.local` names, a failed lookup). So after such a failure Colophon makes Apple's documented check (TN3179, "Check for local network access"): an `NWConnection` to the same host and port, which waits with `unsatisfiedReason == .localNetworkDenied` when the privilege is off (`App/Features/Connectivity/LocalNetworkAccess.swift`). When it is denied, Test Address and the server-unavailable banner say "Local Network access is off" and where to turn it on; when the check cannot decide and the address looks local (private IPv4, link-local, `.local`, single-label names), the "no answer" text mentions the setting as a possibility. Tailscale addresses are not "local network" for iOS (a VPN interface), so the hint is not shown for them.

The simulator does not implement local network privacy (TN3179), so the denied path has only unit tests; check it once on a device: Settings → Privacy & Security → Local Network → Colophon off, then Test Address on a LAN address.

## Acknowledgements

Settings → About shows the version and build, the introduction again, and an Acknowledgements screen with every third-party package linked into the app and its licence text, plus the parts inside them with their own licences (the OpenDyslexic, AccessibleDfA and iA Writer Duospace fonts and the Hypothesis anchoring code and npm packages in Readium's navigator scripts; MiniZip in Zip). The data is `App/Support/Acknowledgements.json`, generated by `mise exec -- python3 scripts/update-acknowledgements.py` (after `make build`); never edit it by hand. `AcknowledgementsTests` fails when `Package.resolved` lists a package without an entry or at another version, when a part has no licence text, or when Readium's script dependencies no longer match its lockfile, so rerun the scripts after any dependency change. GCDWebServer and SQLite.swift are resolved (Readium's package lists them) but not linked; they are in the file with `shipped: false` and not shown.

Texts the package checkouts lack come from `scripts/third-party-licenses/`, fetched from upstream by `mise exec -- python3 -I scripts/fetch-third-party-licenses.py` (rerun when Readium or Zip changes; `sources.json` records each URL and SHA-256):

- **Readium's navigator scripts**: the 95 npm packages in the runtime closure of Readium's `Scripts/pnpm-lock.yaml` (`@juggle/resize-observer` 3.4.0, Apache-2.0; `approx-string-match` 1.1.0, `css-selector-generator` 3.9.2, `string.prototype.matchall` 4.0.12 and its dependencies, MIT), each from the published npm tarball after checking it against the lockfile's integrity hash (`npm.json`). `approx-string-match` 1.1.0 declares MIT but ships no licence file; its author's MIT `LICENSE`, added to the repository in December 2020 (after that release), is used and says so.
- **Hypothesis** (Readium vendors its anchoring code from client v1.1763.0): BSD 2-Clause `LICENSE` at that tag.
- **MiniZip**: the zlib licence (zlib 1.3.1's `LICENSE`), after MiniZip's own notice.

**OpenDyslexic is not shipped** (owner's decision, 2026-12-10). Readium bundles the font, and the Bitstream licence version 2.001 refers to could not be established (its page is offline and the font names no specific licence). The reader does not offer the typeface, and a build step in `project.yml` ("Strip OpenDyslexic fonts") removes the five font files from Readium's resource bundles before the app is signed; `theAppShipsNoOpenDyslexicFontFiles` checks the built app. If a Readium update renames or adds font files, that test fails and the step's file list needs updating.

## Checklist before an App Store submission

1. Screenshots and the App Store description show a library manager only.
2. The privacy manifests (three, see above; Xcode's Product → Archive → Generate Privacy Report summarises them) and the usage strings (camera: ISBN scan and cover photos; local network: servers at home) are current.
3. Review notes: a demo CWA server and account, since the app needs a Calibre-Web server to do anything.
4. Settings → About → Acknowledgements is current (`scripts/update-acknowledgements.py`; `AcknowledgementsTests` passes).
5. The store texts in `docs/store/` (privacy policy, privacy label answers, listing with age rating, export compliance and review notes, screenshot list, support page) are current, published where they need a URL, and their placeholders filled.
6. ATS is `NSAllowsArbitraryLoads` alone in both `Info.plist`s (`plutil -p App/Info.plist`), with no `NSAllowsLocalNetworking`, `NSAllowsArbitraryLoadsInWebContent` or `NSAllowsArbitraryLoadsForMedia` (any of them switches it off), and the review notes carry the justification above.
