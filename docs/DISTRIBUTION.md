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
- The app's touch points (`AppNavigator.Destination.shelfmark`, `DeepLink.shelfmarkSearch`, `AppModel.shelfmark`, Settings, the sidebar, the Wishlist toolbar, the scan result, the series button, `AppDependencies`) are each inside `#if SHELFMARK`.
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

## Checklist before a Store submission

1. `make build-store` prints `OK: no Shelfmark symbols or strings`.
2. Screenshots and the App Store description mention no download feature.
3. The privacy manifest and the camera string (ISBN scan, cover photos) are unchanged by Shelfmark (it adds no permission).
4. Review notes: a demo CWA server and account, since the app needs a Calibre-Web server to do anything.
