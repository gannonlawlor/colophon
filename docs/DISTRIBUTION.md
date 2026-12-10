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

## Local network permission

`NSLocalNetworkUsageDescription` is in the app's `Info.plist` (`project.yml`): iOS shows it the first time Colophon connects to a server on the Wi-Fi or Ethernet network. Following Apple's TN3179 it is only in the app, not the share extension: extensions share the app's Local Network privilege, and Apple says to put the key in the app's `Info.plist`, "not to the app extension's". The widget makes no network requests.

If the user says Don't Allow (or turns it off later in Settings → Privacy & Security → Local Network), connections to a server on that network fail. URLSession does not report this as a distinct error (Apple documents none; it looks like a timeout, "offline" or, for `.local` names, a failed lookup). So after such a failure Colophon makes Apple's documented check (TN3179, "Check for local network access"): an `NWConnection` to the same host and port, which waits with `unsatisfiedReason == .localNetworkDenied` when the privilege is off (`App/Features/Connectivity/LocalNetworkAccess.swift`). When it is denied, Test Address and the server-unavailable banner say "Local Network access is off" and where to turn it on; when the check cannot decide and the address looks local (private IPv4, link-local, `.local`, single-label names), the "no answer" text mentions the setting as a possibility. Tailscale addresses are not "local network" for iOS (a VPN interface), so the hint is not shown for them.

The simulator does not implement local network privacy (TN3179), so the denied path has only unit tests; check it once on a device: Settings → Privacy & Security → Local Network → Colophon off, then Test Address on a LAN address.

## Checklist before an App Store submission

1. Screenshots and the App Store description show a library manager only.
2. The privacy manifest and the usage strings (camera: ISBN scan and cover photos; local network: servers at home) are current.
3. Review notes: a demo CWA server and account, since the app needs a Calibre-Web server to do anything.
4. The ATS exceptions are only the two above (`plutil -p App/Info.plist`), and no `NSAllowsArbitraryLoads` crept in.
