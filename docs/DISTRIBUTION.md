# Distribution

Colophon builds in two variants from one project:

| Variant | Configurations | Shelfmark | For |
|---|---|---|---|
| Personal | `Debug`, `Release` | included (`SHELFMARK` compilation condition) | the owner's own devices (Xcode, TestFlight internal, ad hoc) |
| Store | `Store` | **not compiled** | App Store submission |

## Why the Store build has no Shelfmark

Shelfmark is a self-hosted server that searches many sources for books and downloads them. Some of the sources it can be configured to use (torrent indexers, Usenet, IRC, Soulseek and "shadow library" direct downloads) are commonly used for copyrighted material. An App Store app with a search-and-download front end for such a tool is likely to be rejected in review under the guidelines on intellectual property and on apps that facilitate unauthorised downloading (5.2.x), whatever the user's own server is configured to do. Colophon itself does not choose sources: it shows whatever releases the user's Shelfmark returns.

The Store build therefore leaves the whole integration out at compile time, not behind a runtime switch: no Settings section, no Shelfmark place, no wishlist or scan action, no series button, no App Intent or deep link, no client code and no strings. App Review sees a Calibre-Web library manager only.

The personal build shows an entitlement note in Settings → Shelfmark ("Only download books you are entitled to …"), and the download confirmation repeats it.

## How the split works

- `project.yml` sets `SWIFT_ACTIVE_COMPILATION_CONDITIONS` per configuration: `Debug` → `DEBUG SHELFMARK`, `Release` → `SHELFMARK`, `Store` → empty.
- The `ShelfmarkClient` package's sources are compiled **into the app target** (not linked as a library product), and every file in the package and in `App/Features/Shelfmark/` is wrapped in `#if SHELFMARK`. The package defines `SHELFMARK` for its own `swift build` / `swift test`. A linked package could not see the app's per-configuration flag, and a library product would still be linked into the Store app.
- The app's touch points (`AppNavigator.Destination.shelfmark`, `DeepLink.shelfmarkSearch`, `AppModel.shelfmark`, Settings, the sidebar, the Find Book tab (`AppNavigator.Tab.findBook`), the scan result, the series button, `AppDependencies`) are each inside `#if SHELFMARK`.
- The wishlist talks to Shelfmark only through the generic `WishlistFinder` extension point, which exists in both variants and is empty in the Store build.
- The Store configuration builds the same targets (app, share extension, widget) with Release settings.

## Building each variant

Personal (simulator, Debug):

```sh
make build            # scripts/build.sh
make test             # unit tests, then the Store flag-off check below
```

Personal, on a device or for TestFlight: open the generated `Colophon.xcodeproj` (`make generate`), choose the `Colophon` scheme, Release configuration (Product → Archive uses Release), and sign with team `6EFWX7FRKP`. See "Run on your iPhone" in `docs/STATUS.md`.

Store:

```sh
make build-store      # scripts/build-store.sh
```

This builds `-configuration Store` for `generic/platform=iOS` without signing into `.build/DerivedData-Store`, then checks the product: it searches every file in `Colophon.app` (binaries, extensions, plists, asset catalogues) for the text "shelfmark", case-insensitively, and runs `nm` on the app binary. Any hit fails the build. `make test` runs the same check as its last step.

To archive the Store variant for App Store Connect, archive with the Store configuration:

```sh
xcodebuild -project Colophon.xcodeproj -scheme Colophon -configuration Store \
  -destination 'generic/platform=iOS' -archivePath .build/Colophon-Store.xcarchive archive
```

Then run `make build-store` (or the same `grep`/`nm` check on the archive's `Products/Applications/Colophon.app`) before uploading.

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

## Checklist before a Store submission

1. `make build-store` prints `OK: no Shelfmark symbols or strings`.
2. Screenshots and the App Store description mention no download feature.
3. The privacy manifest and the camera string (ISBN scan, cover photos) are unchanged by Shelfmark (it adds no permission).
4. Review notes: a demo CWA server and account, since the app needs a Calibre-Web server to do anything.
5. The ATS exceptions are only the two above (`plutil -p App/Info.plist`), and no `NSAllowsArbitraryLoads` crept in.
