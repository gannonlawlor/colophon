import CWAClient
import os
import SwiftUI
import WebKit

/// What a browser sign-in produced: the account it signed in to and the cookies that carry the
/// session (CWA's and any gateway's in front of it). No password is involved or kept.
struct BrowserSignInResult: Sendable {
    let username: String
    let cookies: [HTTPCookie]
    /// Sign-in hosts other than the server's whose certificate was trusted in the sheet: they
    /// become part of the address (`ServerAddress.signInHosts`) so their pins are kept.
    var trustedSignInHosts: [URL] = []
}

/// Signs in with a web page (Phase 7, B3): CWA's own form, its OAuth/OIDC buttons, or an SSO
/// gateway in front of the server, whatever the address shows.
///
/// - The web view uses a **non-persistent** data store (nothing is left in Safari or WebKit's
///   storage) and the app's exact User-Agent: CWA's strong session protection ties a session to
///   the User-Agent, so the session only carries over to the app's requests with the same one.
/// - After each page load on the server's host, the page is checked for CWA's account link
///   (`#top_user`). When it is there, the cookies that apply to the host are copied into the app's
///   cookie storage and checked with a request of the app's own (`/me`), so a session the server
///   would not accept from the app is never kept.
@MainActor
@Observable
final class BrowserSignInModel: NSObject, WKNavigationDelegate {
    enum State: Equatable {
        case loading
        /// The page is shown and waits for the user.
        case waiting
        case checking
        case signedIn(String)
        case failed(String)
        /// A page of the sign-in (the server's, or a gateway's sign-in host) presents a certificate
        /// the device does not trust and that was never trusted for its address: the user can
        /// compare the fingerprint and trust it here, as in Test Address (B4).
        case untrustedCertificate(CertificateInfo)
    }

    let configuration: ServerConfiguration
    private(set) var state: State = .loading
    private(set) var pageHost: String?
    private(set) var result: BrowserSignInResult?
    private var trustedSignInHosts: [URL] = []
    @ObservationIgnored private(set) lazy var webView: WKWebView = makeWebView()
    @ObservationIgnored private let verify: @MainActor (ServerConfiguration, [HTTPCookie]) async throws -> String
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    /// Cookies put into the web view before the first load (renewal: the parts of the session
    /// that still work, so only what ended needs signing in again).
    @ObservationIgnored private let seed: @MainActor () async -> [HTTPCookie]
    /// The app's certificate pins: a self-signed server trusted in Test Address is trusted here too.
    @ObservationIgnored nonisolated private let trust: CertificateTrustStore?
    @ObservationIgnored private let logger = Logger(subsystem: "com.jackabee.colophon", category: "BrowserSignIn")

    /// - Parameter verify: stores the cookies in the app's storage and returns the account name the
    ///   server reports for the app's own request (throws when it is not signed in).
    init(configuration: ServerConfiguration,
         seed: @escaping @MainActor () async -> [HTTPCookie] = { [] },
         trust: CertificateTrustStore? = nil,
         verify: @escaping @MainActor (ServerConfiguration, [HTTPCookie]) async throws -> String) {
        self.configuration = configuration
        self.seed = seed
        self.trust = trust
        self.verify = verify
    }

    /// - Parameter reuseSession: start with the app's cookies for the host (signing in again).
    convenience init(configuration: ServerConfiguration, app: AppModel, reuseSession: Bool = false) {
        let transport = app.dependencies.transport
        let host = configuration.baseURL.host() ?? ""
        self.init(configuration: configuration, seed: {
            reuseSession ? await transport.cookies(forHost: host) : []
        }, trust: app.dependencies.trust) { configuration, cookies in
            let client = CWAClient(session: CWASession(
                configuration: configuration, transport: app.dependencies.transport, credentialProvider: nil,
                rateLimiter: app.dependencies.rateLimiter, basicPolicy: .unavailable
            ))
            await client.session.adoptCookies(cookies)
            return try await client.accountName()
        }
    }

    private func makeWebView() -> WKWebView {
        let webConfiguration = WKWebViewConfiguration()
        webConfiguration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: webConfiguration)
        view.customUserAgent = configuration.userAgent
        view.navigationDelegate = self
        view.accessibilityIdentifier = "browser.web"
        return view
    }

    /// Opens the server's start page (a gateway in front of it sends the view to its sign-in page).
    func start() {
        var request = URLRequest(url: configuration.url(for: "/"))
        for header in configuration.customHeaders { request.setValue(header.value, forHTTPHeaderField: header.name) }
        state = .loading
        Task {
            if !seeded {
                seeded = true
                let store = webView.configuration.websiteDataStore.httpCookieStore
                for cookie in await seed() { await store.setCookie(cookie) }
            }
            webView.load(request)
        }
    }

    @ObservationIgnored private var seeded = false

    func cancel() {
        checkTask?.cancel()
        webView.stopLoading()
    }

    var isOnServerHost: Bool {
        pageHost?.lowercased() == configuration.baseURL.host()?.lowercased()
    }

    /// Whether the web view may load `url` as a page. Plain HTTP goes only to the server's own
    /// address (which the user accepted before the sheet could open) and to this device: iOS no
    /// longer refuses plain HTTP to other names, so a gateway's redirect to an unencrypted sign-in
    /// page elsewhere is refused here instead.
    nonisolated static func allowsPage(_ url: URL, serverHost: String?) -> Bool {
        guard url.scheme?.lowercased() == "http" else { return true }
        let host = (url.host() ?? "").lowercased()
        if let serverHost, host == serverHost.lowercased() { return true }
        return !ServerAddress.isPlainHTTPToAnotherMachine(url.absoluteString)
    }

    static func refusedPlainHTTPMessage(host: String) -> String {
        "The sign-in continued to \(host) over plain HTTP, without encryption. Colophon uses plain HTTP only for the server address you accepted it for. Ask the server’s administrator for an https:// sign-in page."
    }

    // MARK: WKNavigationDelegate

    nonisolated func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                             decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        MainActor.assumeIsolated {
            decisionHandler(decidePolicy(for: navigationAction.request.url))
        }
    }

    private func decidePolicy(for url: URL?) -> WKNavigationActionPolicy {
        guard let url, !Self.allowsPage(url, serverHost: configuration.baseURL.host()) else { return .allow }
        logger.notice("Refused a plain-HTTP page on another host during web sign-in")
        state = .failed(Self.refusedPlainHTTPMessage(host: url.host() ?? url.absoluteString))
        return .cancel
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated { pageFinished() }
    }

    nonisolated func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        trust?.handle(challenge) ?? (.performDefaultHandling, nil)
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        MainActor.assumeIsolated { loadFailed(error) }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        MainActor.assumeIsolated { loadFailed(error) }
    }

    private func loadFailed(_ error: any Error) {
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled { return }
        if case .signedIn = state { return }
        // A gateway's sign-in host has its own certificate: with a private CA or a self-signed
        // setup it is as untrusted as the server's was (seen with Caddy's internal CA in front of
        // Authelia), and only the server's address was trusted in Test Address.
        if let url = (nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
            ?? (nsError.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap(URL.init(string:)),
           let host = url.host(), let trust {
            let port = url.port ?? (url.scheme?.lowercased() == "http" ? 80 : 443)
            switch trust.lastRefusal(host: host, port: port) {
            case .unknown(let info)? where !info.sha256.isEmpty:
                refusedPage = url
                state = .untrustedCertificate(info)
                return
            case .changed(_, let presented)?:
                state = .failed("The certificate of \(presented.host) has changed since you trusted it. Colophon does not continue: this can mean someone is intercepting the connection. Check the server, then decide in Settings → Server Addresses.")
                return
            default:
                break
            }
        }
        state = .failed("The page could not be loaded: \(error.localizedDescription)")
    }

    /// Trusts the certificate the sign-in stopped at (its fingerprint was shown) and loads again.
    /// A sign-in host other than the server's loads the page it stopped at: an identity provider
    /// reached from CWA's own "OpenID Connect" button is not where the server's start page leads,
    /// so starting over would land on CWA's sign-in page again.
    func trustCertificateAndContinue(_ info: CertificateInfo) {
        trust?.trust(info)
        if let url = URL(string: "https://\(info.host):\(info.port)") { trustedSignInHosts.append(url) }
        let page = refusedPage
        refusedPage = nil
        if let page, Self.continuesAt(page, trustedHost: info.host, serverHost: configuration.baseURL.host()) {
            state = .loading
            webView.load(URLRequest(url: page))
        } else {
            start()
        }
    }

    @ObservationIgnored private var refusedPage: URL?

    /// Whether the sign-in continues at the page whose certificate was refused rather than at the
    /// server's start page: only for another host's https page (the server's own requests carry
    /// its custom headers, which `start()` adds).
    nonisolated static func continuesAt(_ page: URL, trustedHost: String, serverHost: String?) -> Bool {
        guard page.scheme?.lowercased() == "https", let host = page.host()?.lowercased() else { return false }
        return host == trustedHost.lowercased() && host != serverHost?.lowercased()
    }

    private func pageFinished() {
        pageHost = webView.url?.host()
        if case .signedIn = state { return }
        guard isOnServerHost else {
            state = .waiting // a gateway's or an identity provider's page
            return
        }
        checkTask?.cancel()
        checkTask = Task { await checkSignedIn() }
    }

    /// The signed-in name a classic page shows, or "" on one without (a sign-in form).
    private static let pageMarker = "(function(){var e=document.getElementById('top_user');return e?e.innerText.trim():'';})()"

    /// CWA 5 is one page that signs in without loading another, so the page is asked who is signed
    /// in: a name; "" when nobody is; nothing where there is no such API or the page has the
    /// classic sign-in form.
    private static let apiMarker = """
        if (document.querySelector('input[name="csrf_token"]')) { return null; }
        const answer = await fetch(path, { credentials: 'same-origin', headers: { Accept: 'application/json' } });
        if (!(answer.headers.get('content-type') || '').includes('json')) { return null; }
        const account = await answer.json();
        return answer.ok && account.anonymous === false ? account.name : '';
        """

    private func accountOnPage() async -> String? {
        if let name = try? await webView.evaluateJavaScript(Self.pageMarker) as? String, !name.isEmpty { return name }
        let path = configuration.url(for: "/api/v1/auth/me").path()
        return try? await webView.callAsyncJavaScript(Self.apiMarker, arguments: ["path": path], contentWorld: .defaultClient) as? String
    }

    private func checkSignedIn() async {
        while true {
            let name = await accountOnPage()
            guard !Task.isCancelled else { return }
            if let name, !name.isEmpty { break }
            state = .waiting
            guard name != nil else { return } // the next page load checks again
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
        }
        state = .checking
        let host = configuration.baseURL.host() ?? ""
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
            .filter { URLSessionTransport.cookie($0, appliesTo: host) }
        do {
            let name = try await verify(configuration, cookies)
            result = BrowserSignInResult(username: name, cookies: cookies, trustedSignInHosts: trustedSignInHosts)
            state = .signedIn(name)
        } catch {
            logger.error("Browser session not accepted for the app's requests: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
            state = .failed(Self.notAcceptedMessage)
        }
    }

    static let notAcceptedMessage = "The page signed in, but the server did not accept that sign-in for Colophon’s own requests. If a gateway in front of the server checks more than cookies (a client certificate, a device check), use Headers Only or ask its administrator."
}

/// The sheet with the sign-in page: shows the server's page, then closes on its own once the
/// session has carried over.
struct BrowserSignInSheet: View {
    let title: String
    let explanation: String?
    let onSignedIn: (BrowserSignInResult) -> Void
    @State private var model: BrowserSignInModel
    @Environment(\.dismiss) private var dismiss

    init(model: BrowserSignInModel, title: String = "Sign In", explanation: String? = nil,
         onSignedIn: @escaping (BrowserSignInResult) -> Void) {
        _model = State(initialValue: model)
        self.title = title
        self.explanation = explanation
        self.onSignedIn = onSignedIn
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                statusBar
                WebViewContainer(webView: model.webView)
                    .ignoresSafeArea(edges: .bottom)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        model.cancel()
                        dismiss()
                    }
                    .accessibilityIdentifier("browser.cancel")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Reload", systemImage: "arrow.clockwise") { model.start() }
                        .accessibilityIdentifier("browser.reload")
                }
            }
        }
        .onAppear { if model.result == nil { model.start() } }
        .onChange(of: model.state) { _, state in
            guard case .signedIn = state, let result = model.result else { return }
            onSignedIn(result)
            dismiss()
        }
    }

    @ViewBuilder
    private var statusBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let explanation {
                Text(explanation).font(.footnote)
            }
            Group {
                switch model.state {
                case .loading:
                    Label("Opening \(model.configuration.baseURL.host() ?? "the server")…", systemImage: "globe")
                case .waiting:
                    if model.isOnServerHost {
                        Label("Sign in on the page below. Colophon keeps the session, not your password.", systemImage: "person.badge.key")
                    } else {
                        Label("Signing in at \(model.pageHost ?? "another site") first (a gateway or identity provider).",
                              systemImage: "lock.shield")
                    }
                case .checking:
                    Label("Checking the session works for Colophon…", systemImage: "checkmark.shield")
                case .signedIn(let name):
                    Label("Signed in as \(name)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed(let message):
                    Label(message, systemImage: "xmark.octagon").foregroundStyle(.red)
                case .untrustedCertificate(let info):
                    Label("\(info.host) presents a certificate this device does not trust (self-signed, or from a private authority)\(info.subject.isEmpty ? "" : ": “\(info.subject)”"). Compare its SHA-256 fingerprint with the server’s own before trusting it:\n\(info.sha256)",
                          systemImage: "lock.trianglebadge.exclamationmark")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("browser.status")
            if case .untrustedCertificate(let info) = model.state {
                Button("Trust This Certificate") { model.trustCertificateAndContinue(info) }
                    .font(.footnote.bold())
                    .accessibilityIdentifier("browser.trustCertificate")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

private struct WebViewContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
