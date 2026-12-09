import Foundation

/// Turns an `HTTPRequest` into a `URLRequest`: URL below the base path, the fixed User-Agent,
/// custom headers, body encoding, CSRF header and Basic credentials. Pure, so it is unit-tested
/// directly.
public struct RequestBuilder: Sendable {
    public let configuration: ServerConfiguration

    public init(configuration: ServerConfiguration) {
        self.configuration = configuration
    }

    /// Builds the `URLRequest`.
    /// - Parameters:
    ///   - csrfToken: attached as `X-CSRFToken` when the request wants CSRF.
    ///   - basic: credentials for `.basic` requests.
    public func urlRequest(for request: HTTPRequest, csrfToken: String? = nil, basic: Credentials? = nil) -> URLRequest {
        var urlRequest = URLRequest(url: configuration.url(for: request.path, query: request.query))
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.timeoutInterval = request.timeout ?? configuration.timeout
        urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
        applyCommonHeaders(to: &urlRequest)

        switch request.expects {
        case .json: urlRequest.setValue("application/json, text/javascript, */*; q=0.01", forHTTPHeaderField: "Accept")
        case .html: urlRequest.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        case .xml: urlRequest.setValue("application/atom+xml,application/xml", forHTTPHeaderField: "Accept")
        case .any: break
        }

        switch request.body {
        case .none:
            break
        case .form(let fields):
            urlRequest.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = FormEncoding.encode(fields)
        case .json(let data):
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = data
        case .multipart(let form):
            urlRequest.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = form.encoded()
        }

        switch request.auth {
        case .session:
            urlRequest.httpShouldHandleCookies = true
        case .basic:
            // Basic routes must not send or receive cookies: a Set-Cookie from them would
            // replace the logged-in session cookie with an anonymous one.
            urlRequest.httpShouldHandleCookies = false
            if let basic {
                urlRequest.setValue(basic.basicAuthorization, forHTTPHeaderField: "Authorization")
            }
        case .none:
            urlRequest.httpShouldHandleCookies = true
        case .anonymous:
            urlRequest.httpShouldHandleCookies = false
        }

        if request.attachesCSRF, let csrfToken {
            urlRequest.setValue(csrfToken, forHTTPHeaderField: "X-CSRFToken")
        }
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        return urlRequest
    }

    /// Adds the fixed User-Agent and the custom headers. Use this for any request the app makes
    /// to the server outside the client (cover images), so it carries the same identity.
    public func applyCommonHeaders(to urlRequest: inout URLRequest) {
        urlRequest.setValue(configuration.userAgent, forHTTPHeaderField: "User-Agent")
        for header in configuration.customHeaders {
            urlRequest.setValue(header.value, forHTTPHeaderField: header.name)
        }
    }
}
