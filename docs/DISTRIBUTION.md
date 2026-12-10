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

Colophon talks to servers the user runs, often at home. The exceptions are as narrow as that allows; both the app and the share extension carry the same ones (`App/Info.plist`, `ShareUpload/Info.plist`):

| Key | Why |
|---|---|
| `NSAllowsLocalNetworking` | Plain `http://` to IP addresses, unqualified names and `.local` names: a CWA server on the home network (for example `http://192.168.1.20:8083`), which rarely has a certificate. |
| `NSExceptionDomains` → `ts.net` (`NSIncludesSubdomains`, `NSExceptionAllowsInsecureHTTPLoads`) | Plain `http://` to Tailscale MagicDNS names (`*.ts.net`). Tailscale already encrypts the traffic end to end (WireGuard), so HTTP inside it is not exposed; servers there often skip HTTPS. |

There is **no** `NSAllowsArbitraryLoads`: plain HTTP to any other domain name is refused by iOS, and Test Address says so ("Plain HTTP not allowed") with what to use instead.

On top of ATS the app adds its own rules (Phase 7, B4):

- **Plain HTTP needs an explicit acceptance** per address ("Use Plain HTTP", with what travels unencrypted), except to this device itself (`127.0.0.1`, `localhost`). An address without it is never used; addresses stored by earlier builds count as accepted.
- **Self-signed certificates: trust on first use.** A certificate the system trusts is used as usual (it is not pinned, so normal renewals keep working). One it does not trust is refused until the user trusts it for that address after seeing its SHA-256 fingerprint (Test Address). A later, different certificate at that address is refused with a warning until the user explicitly trusts the new one. The pins live in the App Group's defaults, shared by the app, its background uploads, the share extension and the web sign-in sheet. They are not secret, only fingerprints.

For review: none of this weakens TLS for servers with a valid certificate. A reviewer's demo server should use HTTPS with a public certificate.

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

Third-party manifests (in `SourcePackages/checkouts`, as resolved): **GRDB** 7.12.1 ships one (empty: no APIs, no data) as `GRDB_GRDB.bundle`; **ZIPFoundation** 3.0.2 ships one (file timestamps, `3B52.1`) as `ReadiumZIPFoundation_ReadiumZIPFoundation.bundle`; **CryptoSwift** 1.10.0 ships one (empty). **Nuke** 13.2.3, **SwiftSoup** 2.14.8, **Readium** 3.11.1, **Zip** 2.1.2, **Fuzi** 4.0.1 and **DifferenceKit** 1.3.0 ship none; of these only Zip uses a listed API (covered in the app's manifest above) and Readium references `UserDefaults.standard` in a legacy-preferences helper Colophon does not call (covered by the app's `UserDefaults` entry anyway). Nuke's disk cache uses `contentAccessDateKey`, which is not on the list. GCDWebServer and SQLite.swift are resolved (Readium's package lists them) but not linked into the app.

Re-check when a dependency is added or updated: search its sources for the APIs on Apple's list, and look for a `PrivacyInfo.xcprivacy` in its checkout.

## Local network permission

`NSLocalNetworkUsageDescription` is in the app's `Info.plist` (`project.yml`): iOS shows it the first time Colophon connects to a server on the Wi-Fi or Ethernet network. Following Apple's TN3179 it is only in the app, not the share extension: extensions share the app's Local Network privilege, and Apple says to put the key in the app's `Info.plist`, "not to the app extension's". The widget makes no network requests.

If the user says Don't Allow (or turns it off later in Settings → Privacy & Security → Local Network), connections to a server on that network fail. URLSession does not report this as a distinct error (Apple documents none; it looks like a timeout, "offline" or, for `.local` names, a failed lookup). So after such a failure Colophon makes Apple's documented check (TN3179, "Check for local network access"): an `NWConnection` to the same host and port, which waits with `unsatisfiedReason == .localNetworkDenied` when the privilege is off (`App/Features/Connectivity/LocalNetworkAccess.swift`). When it is denied, Test Address and the server-unavailable banner say "Local Network access is off" and where to turn it on; when the check cannot decide and the address looks local (private IPv4, link-local, `.local`, single-label names), the "no answer" text mentions the setting as a possibility. Tailscale addresses are not "local network" for iOS (a VPN interface), so the hint is not shown for them.

The simulator does not implement local network privacy (TN3179), so the denied path has only unit tests; check it once on a device: Settings → Privacy & Security → Local Network → Colophon off, then Test Address on a LAN address.

## Acknowledgements

Settings → About shows the version and build and an Acknowledgements screen with every third-party package linked into the app and its licence text, plus the parts inside them with their own licences (the OpenDyslexic, AccessibleDfA and iA Writer Duospace fonts in Readium, MiniZip in Zip). The data is `App/Support/Acknowledgements.json`, generated from the resolved package checkouts by `mise exec -- python3 scripts/update-acknowledgements.py` (after `make build`); never edit it by hand. `AcknowledgementsTests` fails when `Package.resolved` lists a package without an entry or at another version, so rerun the script after any dependency change. GCDWebServer and SQLite.swift are resolved (Readium's package lists them) but not linked; they are in the file with `shipped: false` and not shown.

Known gaps (owner to decide): the OpenDyslexic licence is the text embedded in the font (CC BY 3.0 for the changes, a Bitstream licence by URL); the full texts are not in the checkout. The npm packages Readium builds its navigator scripts with (`@juggle/resize-observer`, `approx-string-match`, `css-selector-generator`, `string.prototype.matchall` and their dependencies) are named but their licence texts are not in the checkout either. MiniZip's notice says "same license as zlib" without the text.

## Checklist before an App Store submission

1. Screenshots and the App Store description show a library manager only.
2. The privacy manifests (three, see above; Xcode's Product → Archive → Generate Privacy Report summarises them) and the usage strings (camera: ISBN scan and cover photos; local network: servers at home) are current.
3. Review notes: a demo CWA server and account, since the app needs a Calibre-Web server to do anything.
4. Settings → About → Acknowledgements is current (`scripts/update-acknowledgements.py`; `AcknowledgementsTests` passes).
5. The ATS exceptions are only the two above (`plutil -p App/Info.plist`), and no `NSAllowsArbitraryLoads` crept in.
