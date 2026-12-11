import Foundation

/// Recognises a sign-in gateway's answer (forward auth or an authenticating proxy in front of
/// CWA) in a response, so the app can tell "a gateway wants a sign-in first" apart from CWA's own
/// answers. Pure, unit-tested; checked live against Authelia, authentik and oauth2-proxy
/// (docs/COMPATIBILITY.md "Gateways").
///
/// What real gateways send, as observed:
/// - **Authelia** (forward auth): `302` to its portal on another host for a request whose
///   `Accept` names `text/html`, otherwise **`401` with the same `Location`**; `303` for
///   non-GET requests. The portal URL carries `rd=` (and `rm=`).
/// - **authentik** (proxy provider, forward auth): `302` to `/outpost.goauthentik.io/start` on
///   the **same host**, which continues to authentik's own host.
/// - **oauth2-proxy**: its own sign-in page with **`403`** and no `Location` (a form to
///   `/oauth2/start`), or `302` to the identity provider with `--skip-provider-button`; with
///   nginx `auth_request`, `302` to `/oauth2/sign_in` or `/oauth2/start` on the same host.
/// - **Cloudflare Access** (documentation, not run): `302` to `<team>.cloudflareaccess.com`.
public enum GatewayDetection {
    /// Where a gateway sends the user to sign in.
    public struct SignIn: Sendable, Equatable {
        /// The host of the sign-in page (another host, or the server's own for gateways that
        /// answer on a path of the protected host).
        public var host: String
        /// The gateway's product name when the answer gives it away.
        public var product: String?

        public init(host: String, product: String? = nil) {
            self.host = host
            self.product = product
        }

        /// "auth.example.com", or "authentik on books.example.com" for a same-host sign-in path.
        public var displayName: String {
            if let product { return "\(product) (\(host))" }
            return host
        }
    }

    /// Paths gateways answer on below the protected host itself (never CWA routes).
    static let sameHostSignInPaths: [(prefix: String, product: String)] = [
        ("/outpost.goauthentik.io/", "authentik"),
        ("/akprox/", "authentik"),
        ("/oauth2/", "oauth2-proxy"),
        ("/cdn-cgi/access/", "Cloudflare Access"),
        ("/.pomerium/", "Pomerium"),
        ("/_oauth", "a forward-auth gateway"),
    ]

    /// The gateway sign-in a response asks for, or `nil` when it is not one.
    ///
    /// - A `3xx`, `401`, `403` or `407` whose `Location` leads to another host.
    /// - The same, leading to one of the gateway paths on the server's own host.
    /// - A `401`/`403` page that is oauth2-proxy's sign-in form.
    ///
    /// CWA's own redirects (to `/login`, after a form, its trailing-slash `308`s) stay on the
    /// server's host and outside the gateway paths, so they are never taken for a gateway.
    public static func signIn(_ response: HTTPResponse, configuration: ServerConfiguration) -> SignIn? {
        let status = response.statusCode
        guard response.isRedirect || [401, 403, 407].contains(status) else { return nil }
        let serverHost = configuration.baseURL.host()?.lowercased() ?? ""
        if let location = response.header("location"), !location.isEmpty,
           let target = URL(string: location, relativeTo: configuration.baseURL)?.absoluteURL {
            let host = target.host()?.lowercased() ?? serverHost
            let product = product(for: target)
            if host != serverHost {
                return SignIn(host: host, product: product)
            }
            if let product = sameHostProduct(path: target.path) {
                return SignIn(host: host, product: product)
            }
        }
        if status == 401 || status == 403, ResponseClassifier.looksLikeHTML(response.body) {
            let text = String(decoding: response.body.prefix(64 * 1024), as: UTF8.self)
            if text.contains("/oauth2/start") || text.contains("/oauth2/sign_in") {
                return SignIn(host: serverHost, product: "oauth2-proxy")
            }
        }
        return nil
    }

    static func sameHostProduct(path: String) -> String? {
        sameHostSignInPaths.first { path.hasPrefix($0.prefix) || path == String($0.prefix.dropLast()) }?.product
    }

    /// A product name for a sign-in URL, when it is recognisable.
    static func product(for url: URL) -> String? {
        if let product = sameHostProduct(path: url.path) { return product }
        let host = url.host()?.lowercased() ?? ""
        if host.hasSuffix(".cloudflareaccess.com") { return "Cloudflare Access" }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = items.map(\.name)
        if query.contains("rd"), query.contains("rm") { return "Authelia" }
        // An identity provider's sign-in that returns to oauth2-proxy's callback.
        if let back = items.first(where: { $0.name == "redirect_uri" })?.value, back.contains("/oauth2/callback") {
            return "oauth2-proxy"
        }
        if url.path.hasPrefix("/application/o/") || url.path.hasPrefix("/if/flow/") { return "authentik" }
        return nil
    }
}
