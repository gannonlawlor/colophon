import Foundation

/// Decides what a raw response means for a request: success, a lost session, a rejected CSRF
/// token, or a typed error. Pure, so the rules in API_NOTES §1.1 are unit-tested directly.
public enum ResponseClassifier {
    public enum Outcome: Equatable, Sendable {
        case success
        /// The session is gone: a redirect to `/login`, or the login page where content was expected.
        case loggedOut
        /// 400 HTML on a POST that carried a CSRF token: the token is stale or missing.
        case csrfRejected
        case failure(CWAError)
    }

    public static func classify(
        _ response: HTTPResponse, for request: HTTPRequest, configuration: ServerConfiguration
    ) -> Outcome {
        if response.isRedirect {
            if isLoginRedirect(response, configuration: configuration) {
                switch request.auth {
                case .basic: return .failure(.unauthorized(.invalidCredentials))
                case .anonymous: return .failure(.unauthorized(.noCredentials))
                case .session, .none: return .loggedOut
                }
            }
            // A redirect to another host, or to a gateway's path on this one, is a sign-in gateway
            // in front of CWA whose own session ended (a browser sign-in's gateway cookie
            // expired): the session is gone as well.
            if isRedirectToAnotherHost(response, configuration: configuration)
                || GatewayDetection.signIn(response, configuration: configuration) != nil {
                return gatewaySignIn(for: request)
            }
            // Other redirects are a valid answer for some HTML routes (e.g. after a form post).
            if request.expects == .html || request.expects == .any { return .success }
            return .failure(.unsupportedServer("unexpected redirect to \(response.header("location") ?? "?")"))
        }

        // A gateway's sign-in that is not a redirect: Authelia answers requests that do not ask
        // for HTML with 401 and the portal's `Location`; oauth2-proxy shows its sign-in page with 403.
        if !(200...299).contains(response.statusCode),
           GatewayDetection.signIn(response, configuration: configuration) != nil {
            return gatewaySignIn(for: request)
        }

        switch response.statusCode {
        case 200...299:
            break
        case 503 where request.path == "/health" && looksLikeJSON(response.body):
            // CWA's own status JSON with "degraded": an answer, not a failure. CWA 3.1.4 reports
            // degraded on every server (it looks for metadata.db at a path without a slash), and the
            // version it carries is what the sign-in decision needs (docs/COMPATIBILITY.md).
            break
        case 400 where request.attachesCSRF:
            // Flask-WTF answers a stale or missing token with its HTML error page. Routes that
            // refuse a request themselves (the shelf routes) answer 400 with a plain-text reason;
            // those are final answers, not a reason to refresh the token and send the write again.
            if looksLikeHTML(response.body) { return .csrfRejected }
            return .failure(.rejected(errorMessage(response) ?? "The server refused the request."))
        case 401 where request.auth == .session && request.path.hasPrefix("/api/v1/"):
            // The JSON API has no redirect to the sign-in page: this is how it says "signed out".
            return .loggedOut
        case 401:
            return .failure(.unauthorized(request.auth == .basic ? .invalidCredentials : .sessionExpired))
        case 403:
            return .failure(.forbidden)
        case 429:
            return .failure(.rateLimited(retryAfter: retryAfter(response)))
        default:
            return .failure(.server(status: response.statusCode, message: errorMessage(response)))
        }

        switch request.expects {
        case .json:
            if looksLikeJSON(response.body) || response.body.isEmpty { return .success }
            if looksLikeLoginPage(response) { return request.auth == .basic ? .failure(.unauthorized(.invalidCredentials)) : .loggedOut }
            return .failure(.unsupportedServer("HTML where JSON was expected"))
        case .html:
            if request.auth == .session, !request.path.hasPrefix("/login"), looksLikeLoginPage(response) {
                return .loggedOut
            }
            return .success
        case .xml:
            if looksLikeLoginPage(response) { return .failure(.unauthorized(.invalidCredentials)) }
            return .success
        case .any:
            return .success
        }
    }

    /// A gateway wants a sign-in: for a session request the session is gone (a web-page profile
    /// is asked to sign in again); a request without cookies cannot pass it.
    static func gatewaySignIn(for request: HTTPRequest) -> Outcome {
        switch request.auth {
        case .basic: .failure(.unauthorized(.invalidCredentials))
        case .anonymous: .failure(.unauthorized(.noCredentials))
        case .session, .none: .loggedOut
        }
    }

    /// A 3xx whose `Location` names another host than the server's.
    static func isRedirectToAnotherHost(_ response: HTTPResponse, configuration: ServerConfiguration) -> Bool {
        guard let location = response.header("location"), let url = URL(string: location), let host = url.host() else { return false }
        return host.lowercased() != configuration.baseURL.host()?.lowercased()
    }

    /// A 3xx whose `Location` path (below the prefix) is `/login`.
    static func isLoginRedirect(_ response: HTTPResponse, configuration: ServerConfiguration) -> Bool {
        guard let location = response.header("location") else { return false }
        let path: String
        if let url = URL(string: location), url.host != nil {
            path = url.path
        } else {
            path = location
        }
        let route = configuration.routePath(ofServerPath: path)
        return route == "/login" || route.hasPrefix("/login?") || route.hasSuffix("/login")
    }

    static func looksLikeHTML(_ body: Data) -> Bool {
        guard let first = body.first(where: { ![0x20, 0x0A, 0x0D, 0x09].contains($0) }) else { return false }
        return first == UInt8(ascii: "<")
    }

    static func looksLikeJSON(_ body: Data) -> Bool {
        guard let first = body.first(where: { ![0x20, 0x0A, 0x0D, 0x09].contains($0) }) else { return false }
        return first == UInt8(ascii: "{") || first == UInt8(ascii: "[")
    }

    static func looksLikeLoginPage(_ response: HTTPResponse) -> Bool {
        let text = response.bodyText
        guard text.contains("name=\"password\"") || text.contains("name='password'") else { return false }
        guard let page = try? HTMLPageParser().parse(text) else { return false }
        return page.isLoginPage
    }

    static func retryAfter(_ response: HTTPResponse, now: Date = Date()) -> Date? {
        guard let value = response.header("retry-after"), let seconds = TimeInterval(value) else { return nil }
        return now.addingTimeInterval(seconds)
    }

    /// A short message for an error page: a JSON `msg`/`message`, a danger flash, or the HTML title.
    static func errorMessage(_ response: HTTPResponse) -> String? {
        if looksLikeJSON(response.body),
           let object = try? JSONObject.decode(response.body, context: "error") {
            return object.string("msg") ?? object.string("message") ?? object.object("error")?.string("message")
        }
        let text = response.bodyText
        guard text.contains("<") else {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : String(trimmed.prefix(200))
        }
        guard let page = try? HTMLPageParser().parse(text) else { return nil }
        if let danger = page.flashMessages.first(where: { $0.category == .danger }) { return danger.text }
        let title = page.title
        return title.isEmpty ? nil : title
    }
}
