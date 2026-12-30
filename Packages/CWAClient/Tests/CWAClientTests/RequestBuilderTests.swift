import Foundation
import Testing
@testable import CWAClient

@Suite("server configuration")
struct ServerConfigurationTests {
    @Test func normalisation() throws {
        #expect(try ServerConfiguration.normalise("cwa.example.ts.net").absoluteString == "https://cwa.example.ts.net")
        #expect(try ServerConfiguration.normalise(" http://127.0.0.1:18083/ ").absoluteString == "http://127.0.0.1:18083")
        #expect(try ServerConfiguration.normalise("HTTPS://host/calibre//?x=1#y").absoluteString == "https://host/calibre")
        #expect(throws: URLError.self) { try ServerConfiguration.normalise("") }
        #expect(throws: URLError.self) { try ServerConfiguration.normalise("ftp://host") }
        #expect(throws: URLError.self) { try ServerConfiguration.normalise("https://") }
    }

    @Test func urlsBelowAPathPrefix() throws {
        let config = try ServerConfiguration(serverURL: "https://host/calibre/")
        #expect(config.pathPrefix == "/calibre")
        #expect(config.url(for: "/ajax/listbooks").absoluteString == "https://host/calibre/ajax/listbooks")
        #expect(config.routePath(ofServerPath: "/calibre/login?next=%2F") == "/login")
        let root = try ServerConfiguration(serverURL: "http://127.0.0.1:18083")
        #expect(root.url(for: "health").absoluteString == "http://127.0.0.1:18083/health")
    }

    @Test func queryEncoding() throws {
        let config = try ServerConfiguration(serverURL: "https://host")
        let url = config.url(for: "/ajax/listbooks", query: [
            URLQueryItem(name: "search", value: "C++ & Pascal = fun é"),
            URLQueryItem(name: "limit", value: "500"),
        ])
        #expect(url.absoluteString == "https://host/ajax/listbooks?search=C%2B%2B%20%26%20Pascal%20%3D%20fun%20%C3%A9&limit=500")
    }

    @Test func blankCustomHeadersAreDropped() throws {
        let config = try ServerConfiguration(serverURL: "https://host", customHeaders: [
            CustomHeader(name: " ", value: "x"), CustomHeader(name: "X-Gateway", value: "token"),
        ])
        #expect(config.customHeaders == [CustomHeader(name: "X-Gateway", value: "token")])
    }
}

@Suite("request builder")
struct RequestBuilderTests {
    let config: ServerConfiguration
    let builder: RequestBuilder

    init() throws {
        config = try ServerConfiguration(
            serverURL: "https://host/prefix",
            customHeaders: [CustomHeader(name: "X-Auth-Gateway", value: "secret")],
            userAgent: "Colophon-Test/1"
        )
        builder = RequestBuilder(configuration: config)
    }

    @Test func getCarriesUserAgentAndCustomHeaders() {
        let request = builder.urlRequest(for: HTTPRequest(path: "/ajax/listbooks", query: [URLQueryItem(name: "offset", value: "0")]))
        #expect(request.url?.absoluteString == "https://host/prefix/ajax/listbooks?offset=0")
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Colophon-Test/1")
        #expect(request.value(forHTTPHeaderField: "X-Auth-Gateway") == "secret")
        #expect(request.value(forHTTPHeaderField: "X-CSRFToken") == nil)
        #expect(request.httpShouldHandleCookies)
    }

    /// NextGen redirects browser navigations from /login to its web app; pages are asked for as a
    /// program does, with `Accept` unchanged (gateways decide by it).
    @Test func pageRequestsSayTheyAreNotNavigations() {
        let page = builder.urlRequest(for: HTTPRequest(path: "/login", auth: .none, expects: .html))
        #expect(page.value(forHTTPHeaderField: "Sec-Fetch-Dest") == "empty")
        #expect(page.value(forHTTPHeaderField: "Accept")?.hasPrefix("text/html") == true)
        let json = builder.urlRequest(for: HTTPRequest(path: "/ajax/listbooks", expects: .json))
        #expect(json.value(forHTTPHeaderField: "Sec-Fetch-Dest") == nil)
    }

    @Test func formPostCarriesCSRFHeader() {
        let request = builder.urlRequest(
            for: HTTPRequest(method: .post, path: "/ajax/editbooks/title", body: .form([FormField("pk", "2"), FormField("value", "A & B")])),
            csrfToken: "tok"
        )
        #expect(request.value(forHTTPHeaderField: "X-CSRFToken") == "tok")
        #expect(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/x-www-form-urlencoded") == true)
        #expect(request.httpBody.map { String(decoding: $0, as: UTF8.self) } == "pk=2&value=A%20%26%20B")
    }

    @Test func jsonPostCarriesCSRFHeader() throws {
        struct Selection: Encodable { let selections: [String] }
        let request = builder.urlRequest(
            for: HTTPRequest(method: .post, path: "/ajax/readselectedbooks", body: try .json(Selection(selections: ["2"]))),
            csrfToken: "tok"
        )
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "X-CSRFToken") == "tok")
        #expect(request.httpBody.map { String(decoding: $0, as: UTF8.self) } == #"{"selections":["2"]}"#)
    }

    @Test func multipartBody() {
        var form = MultipartForm(boundary: "B")
        form.add("title", "Emma")
        form.addFile("btn-upload-cover", filename: "c.jpg", contentType: "image/jpeg", data: Data([0xFF, 0xD8]))
        let request = builder.urlRequest(for: HTTPRequest(method: .post, path: "/admin/book/3", body: .multipart(form), expects: .html), csrfToken: "tok")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=B")
        let body = request.httpBody ?? Data()
        let expected = Data("--B\r\nContent-Disposition: form-data; name=\"title\"\r\n\r\nEmma\r\n--B\r\nContent-Disposition: form-data; name=\"btn-upload-cover\"; filename=\"c.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
            + Data([0xFF, 0xD8]) + Data("\r\n--B--\r\n".utf8)
        #expect(body == expected)
    }

    @Test func basicRequestsSkipCookies() {
        let request = builder.urlRequest(
            for: HTTPRequest(path: "/opds/shelfindex", auth: .basic, expects: .xml),
            basic: Credentials(username: "u", password: "p")
        )
        #expect(!request.httpShouldHandleCookies)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic dTpw")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Colophon-Test/1")
    }

    @Test func loginPostDoesNotAttachHeaderToken() {
        let request = builder.urlRequest(
            for: HTTPRequest(method: .post, path: "/login", body: .form([]), auth: .none, expects: .html, attachesCSRF: false),
            csrfToken: "tok"
        )
        #expect(request.value(forHTTPHeaderField: "X-CSRFToken") == nil)
    }

    @Test func clientURLBuilders() throws {
        let client = CWAClient(configuration: config, credentialProvider: nil)
        #expect(client.coverURL(bookID: 10, resolution: .medium).absoluteString == "https://host/prefix/cover/10/md")
        #expect(CoverResolution.allCases.map(\.rawValue) == ["sm", "md", "lg", "og"])
        #expect(client.downloadURL(bookID: 2, format: "EPUB").absoluteString == "https://host/prefix/download/2/epub")
        let cover = client.authorizedRequest(for: client.coverURL(bookID: 1, resolution: .small))
        #expect(cover.value(forHTTPHeaderField: "User-Agent") == "Colophon-Test/1")
        #expect(cover.value(forHTTPHeaderField: "X-Auth-Gateway") == "secret")
    }
}

@Suite("response classifier")
struct ResponseClassifierTests {
    let config: ServerConfiguration
    let url = URL(string: "https://host/cwa/ajax/listbooks")!

    init() throws {
        config = try ServerConfiguration(serverURL: "https://host/cwa")
    }

    func classify(_ response: HTTPResponse, _ request: HTTPRequest) -> ResponseClassifier.Outcome {
        ResponseClassifier.classify(response, for: request, configuration: config)
    }

    /// `/health` with CWA's status JSON and 503 ("degraded") is an answer; any other 503 is a failure.
    @Test func aDegradedHealthAnswerIsNotAFailure() {
        let degraded = HTTPResponse.json(Data(#"{"status":"degraded","version":"CWA/V3.1.4"}"#.utf8), status: 503)
        #expect(classify(degraded, HTTPRequest(path: "/health", auth: .none, expects: .json)) == .success)
        #expect(classify(degraded, HTTPRequest(path: "/ajax/listbooks")) == .failure(.server(status: 503, message: nil)))
        let proxy = HTTPResponse.html("<title>503</title>", status: 503)
        guard case .failure(.server(status: 503, _)) = classify(proxy, HTTPRequest(path: "/health", auth: .none, expects: .json)) else {
            Issue.record("a proxy's 503 page is a failure"); return
        }
    }

    @Test func loginRedirectMeansLoggedOut() {
        let json = HTTPRequest(path: "/ajax/listbooks")
        #expect(classify(.redirect(to: "/cwa/login?next=%2Fajax%2Flistbooks"), json) == .loggedOut)
        #expect(classify(.redirect(to: "https://host/cwa/login?next=%2F"), json) == .loggedOut)
        #expect(classify(.redirect(to: "/cwa/login?next=%2Fbook%2F3"), HTTPRequest(path: "/book/3", expects: .html)) == .loggedOut)
    }

    @Test func loginPageWhereContentWasExpected() throws {
        let login = try Fixtures.text("auth/login_get.html")
        #expect(classify(.html(login), HTTPRequest(path: "/ajax/listbooks")) == .loggedOut)
        #expect(classify(.html(login), HTTPRequest(path: "/me", expects: .html)) == .loggedOut)
        #expect(classify(.html(login), HTTPRequest(path: "/login", auth: .none, expects: .html)) == .success)
    }

    @Test func htmlWhereJSONExpected() {
        #expect(classify(.html("<html><body>Proxy error</body></html>"), HTTPRequest(path: "/ajax/listbooks"))
            == .failure(.unsupportedServer("HTML where JSON was expected")))
    }

    @Test func jsonServedAsHTMLIsAccepted() {
        // The autocomplete routes serve JSON with a text/html content type.
        #expect(classify(.html(#"[{"name": "Austen"}]"#), HTTPRequest(path: "/get_authors_json")) == .success)
    }

    @Test func csrfRejection() throws {
        let page = try Fixtures.text("auth/login_post_no_csrf.html")
        #expect(classify(.html(page, status: 400), HTTPRequest(method: .post, path: "/ajax/editbooks/title")) == .csrfRejected)
        #expect(classify(.html(page, status: 400), HTTPRequest(path: "/ajax/listbooks")) == .failure(.server(status: 400, message: "Calibre-Web Automated | HTTP Error (Error 400)")))
    }

    @Test func statusMapping() {
        let json = HTTPRequest(path: "/ajax/listbooks")
        #expect(classify(.html("<title>Forbidden</title>", status: 403), json) == .failure(.forbidden))
        #expect(classify(.html("", status: 401), HTTPRequest(path: "/opds", auth: .basic, expects: .xml)) == .failure(.unauthorized(.invalidCredentials)))
        #expect(classify(.html("<title>Oops</title>", status: 500), json) == .failure(.server(status: 500, message: "Oops")))
        #expect(classify(.json(Data(#"{"msg": "bad"}"#.utf8), status: 500), json) == .failure(.server(status: 500, message: "bad")))
        if case .failure(.rateLimited(let date)) = classify(HTTPResponse(statusCode: 429, headers: ["Retry-After": "60"], url: url), json) {
            #expect(date != nil)
        } else {
            Issue.record("429 should map to rateLimited")
        }
    }

    @Test func basicLoginRedirectIsBadCredentials() {
        #expect(classify(.redirect(to: "/cwa/login"), HTTPRequest(path: "/ajax/book/x", auth: .basic)) == .failure(.unauthorized(.invalidCredentials)))
    }
}
