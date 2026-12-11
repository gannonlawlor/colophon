import CWAClient
import Foundation

/// The result of testing one address: one line per check (reachability, security, version,
/// sign-in), each with a plain explanation of what to do when it failed.
struct AddressTestReport: Equatable, Sendable {
    struct Line: Equatable, Sendable, Identifiable {
        enum Kind: Equatable, Sendable { case ok, warning, failure }
        var kind: Kind
        var title: String
        var detail: String?
        var id: String { title }

        var systemImage: String {
            switch kind {
            case .ok: "checkmark.circle.fill"
            case .warning: "exclamationmark.triangle.fill"
            case .failure: "xmark.octagon.fill"
            }
        }
    }

    var lines: [Line]
    /// The sign-in method this address seems to need, when it is not obviously the password form.
    var suggestion: Suggestion?
    /// A certificate decision the user can make from the report (trust on first use, B4).
    var certificate: CertificateQuestion?

    enum CertificateQuestion: Equatable, Sendable {
        /// Not trusted by the system and never trusted for this address.
        case firstUse(CertificateInfo)
        /// Differs from the certificate trusted for this address.
        case changed(pinned: CertificateInfo, presented: CertificateInfo)

        var presented: CertificateInfo {
            switch self {
            case .firstUse(let info): info
            case .changed(_, let presented): presented
            }
        }
    }

    struct Suggestion: Equatable, Sendable {
        var method: SignInMethod
        var reason: String
    }

    /// Every check passed (warnings allowed).
    var isUsable: Bool { !lines.contains { $0.kind == .failure } }
}

/// What the sign-in step of a test found.
enum SignInOutcome: Equatable, Sendable {
    case signedIn(username: String, books: Int)
    case wrongCredentials
    case rateLimited(until: Date?)
    /// The server's own page offers no password form (standard login off; OAuth or magic link only).
    case passwordLoginOff(LoginPageInfo)
    /// No credentials to try (a browser or header sign-in profile, or none typed yet).
    case skipped(String)
    case failed(String)
}

/// Turns probe and sign-in results into the report's lines. Pure, so every diagnosis is unit-tested.
enum AddressDiagnosis {
    /// Tailscale MagicDNS names and its CGNAT range (100.64.0.0/10).
    static func looksLikeTailscale(_ host: String) -> Bool {
        let host = host.lowercased()
        if host.hasSuffix(".ts.net") { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }

    /// - Parameter localNetwork: what the local network check found after a failure without an
    ///   answer (`LocalNetworkAccess.check`); `.unknown` when it was not made or did not settle.
    static func report(address: String, probe: AddressProbeResult, rootProbe: AddressProbeResult?,
                       signIn: SignInOutcome?, loginPage: LoginPageInfo? = nil,
                       localNetwork: LocalNetworkAccess = .unknown, now: Date = .now) -> AddressTestReport {
        var report = lines(address: address, probe: probe, rootProbe: rootProbe, signIn: signIn, localNetwork: localNetwork, now: now)
        report.suggestion = suggestion(probe: probe, signIn: signIn, loginPage: loginPage)
        switch probe.problem {
        case .untrustedCertificate(let info)?: report.certificate = .firstUse(info)
        case .certificateChanged(let pinned, let presented)?: report.certificate = .changed(pinned: pinned, presented: presented)
        default: break
        }
        return report
    }

    /// Detection (B3): an SSO gateway's redirect, a gateway's refusal, a login page without a
    /// password form, or OAuth buttons next to it.
    static func suggestion(probe: AddressProbeResult, signIn: SignInOutcome?, loginPage: LoginPageInfo?) -> AddressTestReport.Suggestion? {
        switch probe.problem {
        case .redirectedElsewhere(let target, let product)?:
            return .init(method: .browser, reason: "A sign-in gateway\(product.map { " (\($0))" } ?? "") sends visitors to \(target) to sign in first. Sign in there with the web page; Colophon keeps the session, not your password. If CWA’s own sign-in page follows, sign in there too.")
        case .gatewayRefused?:
            return .init(method: .headers, reason: "A gateway in front of the server refuses requests without credentials. If it signs you in to CWA with a header (CWA’s reverse-proxy login), use Headers Only with the headers it expects. If it only checks a token (a service token) and CWA still asks for its password, keep Password and add the token’s headers to this address.")
        case .proxyPassword?:
            return .init(method: .password, reason: "The proxy in front of the server asks for its own password (HTTP Basic). Keep Password for CWA’s sign-in, and add the proxy’s user name and password to this address with Add Proxy Password under Custom Headers.")
        default:
            break
        }
        if case .passwordLoginOff(let info)? = signIn {
            return .init(method: .browser, reason: "This server has no password form\(info.oauthProviders.isEmpty ? "" : " (it uses \(providerNames(info)))"). Sign in with the web page.")
        }
        if let loginPage, !loginPage.oauthProviders.isEmpty {
            return .init(method: .browser, reason: "This server also offers sign-in with \(providerNames(loginPage)). To use it, sign in with the web page.")
        }
        return nil
    }

    static func providerNames(_ info: LoginPageInfo) -> String {
        ListFormatter.localizedString(byJoining: info.oauthProviders.map { provider in
            switch provider {
            case .generic: info.genericLoginLabel ?? "single sign-on"
            case .github: "GitHub"
            case .google: "Google"
            }
        })
    }

    /// What plain HTTP means for this address. Tailscale encrypts traffic between a tailnet's
    /// devices (WireGuard), so only there is it said to be fine; a name on the internet gets the
    /// strongest warning.
    static func plainHTTPWarning(host: String) -> String {
        PlainHTTPExposure(host: host).reportWarning
    }

    /// The only line of a test of a plain-HTTP address the user has not accepted: nothing was
    /// sent to it (the acceptance is the gate; iOS does not stop plain HTTP to named hosts).
    static func plainHTTPNotAccepted(host: String) -> AddressTestReport.Line {
        .init(kind: .failure, title: "Plain HTTP not accepted yet",
              detail: "Colophon contacts \(host) over plain HTTP only after you turn on Use Plain HTTP for it, so nothing was sent. Use https:// if the server has it.")
    }

    /// The failure line when iOS refuses Colophon's connections to the local network.
    static func localNetworkDenied(host: String) -> AddressTestReport.Line {
        .init(kind: .failure, title: "Local Network access is off",
              detail: "iOS is not letting Colophon reach \(host) on this network. Turn on Local Network for Colophon in \(LocalNetworkAccess.settingsPath), then test again.")
    }

    /// Added to "nothing answered" for an address that may be on the local network when the
    /// check could not tell whether the privilege is off.
    static func localNetworkHint(host: String, access: LocalNetworkAccess) -> String {
        guard access == .unknown, LocalNetworkAccess.mayBeLocal(host: host) else { return "" }
        return " If \(host) is on this Wi-Fi network, also check that Local Network is on for Colophon in \(LocalNetworkAccess.settingsPath)."
    }

    private static func lines(address: String, probe: AddressProbeResult, rootProbe: AddressProbeResult?,
                              signIn: SignInOutcome?, localNetwork: LocalNetworkAccess, now: Date) -> AddressTestReport {
        var lines: [AddressTestReport.Line] = []
        let configuration = try? ServerConfiguration(serverURL: address)
        let host = configuration?.baseURL.host() ?? address
        let isHTTPS = configuration?.baseURL.scheme == "https"
        let latency = "\(Int((probe.latency * 1000).rounded())) ms"

        // 1. Reachability and security.
        // A denied Local Network privilege looks like any failure without an answer (a timeout,
        // "offline", or for .local names a failed lookup); the check tells it apart.
        switch probe.problem {
        case .nameNotFound?, .offline?, .noAnswer?:
            if localNetwork == .denied {
                lines.append(localNetworkDenied(host: host))
                return AddressTestReport(lines: lines)
            }
        default:
            break
        }
        switch probe.problem {
        case .nameNotFound?:
            lines.append(.init(kind: .failure, title: "Name not found",
                               detail: looksLikeTailscale(host)
                                   ? "\(host) is a Tailscale address. Turn Tailscale on for this device, or use another address."
                                   : "The name \(host) does not resolve on this network. Check the spelling, or use an address that works here."))
            return AddressTestReport(lines: lines)
        case .offline?:
            let hint = localNetworkHint(host: host, access: localNetwork).trimmingCharacters(in: .whitespaces)
            lines.append(.init(kind: .failure, title: "This device is offline", detail: hint.isEmpty ? nil : hint))
            return AddressTestReport(lines: lines)
        case .noAnswer(let message)?:
            lines.append(.init(kind: .failure, title: "No answer",
                               detail: (looksLikeTailscale(host) ? "Is Tailscale on? " : "") + "Nothing answered at \(host) (\(message)). Check the port, and that the server is running."
                                   + localNetworkHint(host: host, access: localNetwork)))
            return AddressTestReport(lines: lines)
        case .tls(let message)?:
            lines.append(.init(kind: .failure, title: "Secure connection failed",
                               detail: "The server’s certificate was not accepted (\(message)). If it uses a self-signed certificate, trust it when Colophon asks, or use its trusted address."))
            return AddressTestReport(lines: lines)
        case .untrustedCertificate(let info)?:
            lines.append(.init(kind: .failure, title: "Certificate not trusted yet",
                               detail: "\(host) presents a certificate this device does not trust (self-signed, or from a private authority)\(info.subject.isEmpty ? "" : ": “\(info.subject)”"). Compare its SHA-256 fingerprint with the server’s own before trusting it:\n\(info.sha256)"))
            return AddressTestReport(lines: lines)
        case .certificateChanged(let pinned, let presented)?:
            lines.append(.init(kind: .failure, title: "Certificate changed",
                               detail: "\(host) now presents a different certificate from the one you trusted. Colophon does not connect until you decide: if the server’s certificate was not renewed on purpose, someone may be intercepting the connection.\nTrusted: \(pinned.sha256)\nNow: \(presented.sha256)"))
            return AddressTestReport(lines: lines)
        case .plainHTTPNotAllowed?:
            lines.append(plainHTTPNotAccepted(host: host))
            return AddressTestReport(lines: lines)
        default:
            lines.append(.init(kind: .ok, title: "Reachable", detail: latency))
            lines.append(isHTTPS
                ? .init(kind: .ok, title: "Secure connection (HTTPS)", detail: nil)
                : .init(kind: .warning, title: "Plain HTTP", detail: plainHTTPWarning(host: host)))
        }

        // 2. Is it CWA at this path?
        switch probe.problem {
        case .redirectedElsewhere(let target, let product)?:
            lines.append(.init(kind: .failure, title: "Sent to a sign-in page",
                               detail: "A sign-in gateway\(product.map { " (\($0))" } ?? "") in front of the server sends visitors to \(target) to sign in (single sign-on). Sign in with the web page, or use headers that let the app through."))
            return AddressTestReport(lines: lines)
        case .gatewayRefused(let status)?:
            lines.append(.init(kind: .failure, title: "A gateway refused the app (HTTP \(status))",
                               detail: "A proxy in front of the server wants credentials first. Add the headers it expects to this address, or sign in with the web page."))
            return AddressTestReport(lines: lines)
        case .proxyPassword(let realm)?:
            lines.append(.init(kind: .failure, title: "The proxy asks for a password",
                               detail: "A reverse proxy in front of the server asks for its own user name and password (HTTP Basic\(realm.map { ", “\($0)”" } ?? "")) before CWA. Add them to this address with Add Proxy Password under Custom Headers; CWA’s own sign-in stays as it is."))
            return AddressTestReport(lines: lines)
        case .notCWA?:
            if let rootProbe, rootProbe.isUsable, let prefix = configuration?.pathPrefix, !prefix.isEmpty {
                lines.append(.init(kind: .failure, title: "Wrong path",
                                   detail: "Calibre-Web-Automated answers at the root of \(host), not at \(prefix). Remove “\(prefix)” from the address."))
            } else {
                lines.append(.init(kind: .failure, title: "Not Calibre-Web-Automated here",
                                   detail: ServerSupport.notCWAAtAddress))
            }
            return AddressTestReport(lines: lines)
        default:
            break
        }
        if let version = probe.version {
            lines.append(ServerSupport.versionLine(version))
        }

        // 3. Sign-in.
        switch signIn {
        case .signedIn(let username, let books)?:
            lines.append(.init(kind: .ok, title: "Signed in as \(username)", detail: "\(books) books"))
        case .wrongCredentials?:
            lines.append(.init(kind: .failure, title: "Sign-in refused", detail: "Wrong username or password."))
        case .rateLimited(let until)?:
            let when = until.map { $0 > now ? " after \($0.formatted(date: .omitted, time: .shortened))" : "" } ?? " in a minute"
            lines.append(.init(kind: .failure, title: "Too many sign-ins",
                               detail: "The server allows 3 sign-ins a minute and 40 a day. Try again\(when)."))
        case .passwordLoginOff(let info)?:
            let methods = info.oauthProviders.map { provider in
                switch provider {
                case .generic: info.genericLoginLabel ?? "single sign-on"
                case .github: "GitHub"
                case .google: "Google"
                }
            } + (info.offersMagicLink ? ["a magic link"] : [])
            lines.append(.init(kind: .failure, title: "Password sign-in is off on this server",
                               detail: "It offers " + (methods.isEmpty ? "no other method Colophon can see" : ListFormatter.localizedString(byJoining: methods))
                                   + ". Sign in with the web page instead."))
        case .skipped(let reason)?:
            lines.append(.init(kind: .warning, title: "Sign-in not tested", detail: reason))
        case .failed(let message)?:
            lines.append(.init(kind: .failure, title: "Sign-in failed", detail: message))
        case nil:
            break
        }
        return AddressTestReport(lines: lines)
    }
}

/// Runs a test against one address with the shared transport (and its cookies and TLS trust).
@MainActor
enum AddressTester {
    /// - Parameter credentials: what to sign in with; `nil` skips the sign-in step. An existing
    ///   session at that address is used without a new login.
    static func run(_ address: ServerAddress, credentials: Credentials?, method: SignInMethod = .password,
                    app: AppModel) async -> AddressTestReport {
        let transport = app.dependencies.transport
        guard let configuration = try? address.configuration() else {
            return AddressTestReport(lines: [.init(kind: .failure, title: "Not a valid address",
                                                   detail: ConnectionViewModel.invalidAddressMessage)])
        }
        // Plain HTTP to another machine is never sent before the user accepts it for this address,
        // not even the probe (iOS allows it to any host, so this is the gate).
        guard address.isAllowed else {
            return AddressTestReport(lines: [AddressDiagnosis.plainHTTPNotAccepted(host: configuration.baseURL.host() ?? address.url)])
        }
        let probe = await AddressProbe.run(configuration, transport: transport, timeout: 8)
        var localNetwork = LocalNetworkAccess.unknown
        switch probe.problem {
        case .noAnswer?, .offline?, .nameNotFound?:
            localNetwork = await LocalNetworkAccess.check(configuration.baseURL)
        default:
            break
        }
        var rootProbe: AddressProbeResult?
        if case .notCWA? = probe.problem, !configuration.pathPrefix.isEmpty,
           var root = URLComponents(url: configuration.baseURL, resolvingAgainstBaseURL: false) {
            root.path = ""
            if let url = root.url, let rootConfiguration = try? ServerConfiguration(serverURL: url.absoluteString, customHeaders: address.headers) {
                rootProbe = await AddressProbe.run(rootConfiguration, transport: transport, timeout: 8)
            }
        }
        var signIn: SignInOutcome?
        var loginPage: LoginPageInfo?
        if probe.isUsable {
            (signIn, loginPage) = await signInOutcome(configuration: configuration, credentials: credentials, method: method, app: app)
        }
        return AddressDiagnosis.report(address: address.url, probe: probe, rootProbe: rootProbe, signIn: signIn, loginPage: loginPage,
                                       localNetwork: localNetwork)
    }

    private static func signInOutcome(configuration: ServerConfiguration, credentials: Credentials?, method: SignInMethod,
                                      app: AppModel) async -> (SignInOutcome, LoginPageInfo?) {
        // No credential provider: an ended session surfaces instead of a silent login, so the one
        // login below is explicit (and counted as such in Settings → Sign-In).
        let client = CWAClient(session: CWASession(configuration: configuration, transport: app.dependencies.transport,
                                                   credentialProvider: nil, rateLimiter: app.dependencies.rateLimiter,
                                                   basicPolicy: method.basicPolicy))
        switch method {
        case .headers:
            do {
                let name = try await client.accountName()
                let page = try await client.listBooks(offset: 0, limit: 1)
                return (.signedIn(username: name, books: page.totalNotFiltered), nil)
            } catch CWAError.unauthorized {
                return (.failed(ConnectionViewModel.headersRefusedMessage), try? await client.loginPageInfo())
            } catch {
                return (.failed(AppModel.message(for: error)), nil)
            }
        case .browser:
            let loginPage = try? await client.loginPageInfo()
            if let name = try? await client.accountName() {
                return (.signedIn(username: name, books: (try? await client.listBooks(offset: 0, limit: 1).totalNotFiltered) ?? 0), loginPage)
            }
            return (.skipped("Sign in with the web page to check the session."), loginPage)
        case .password:
            break
        }
        let loginPage = try? await client.loginPageInfo()
        if let loginPage, !loginPage.hasPasswordForm {
            return (.passwordLoginOff(loginPage), loginPage)
        }
        do {
            let page = try await client.listBooks(offset: 0, limit: 1)
            return (.signedIn(username: credentials?.username ?? "the saved session", books: page.totalNotFiltered), loginPage)
        } catch CWAError.unauthorized {
            guard let credentials else { return (.skipped("No password to try. The address works; sign in to use it."), loginPage) }
            do {
                try await client.login(credentials)
                let page = try await client.listBooks(offset: 0, limit: 1)
                return (.signedIn(username: credentials.username, books: page.totalNotFiltered), loginPage)
            } catch CWAError.unauthorized(.invalidCredentials) {
                return (.wrongCredentials, loginPage)
            } catch CWAError.rateLimited(let until) {
                return (.rateLimited(until: until), loginPage)
            } catch {
                return (.failed(AppModel.message(for: error)), loginPage)
            }
        } catch CWAError.rateLimited(let until) {
            return (.rateLimited(until: until), loginPage)
        } catch {
            return (.failed(AppModel.message(for: error)), loginPage)
        }
    }
}
