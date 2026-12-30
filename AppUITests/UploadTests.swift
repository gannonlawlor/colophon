import XCTest

/// Upload against the live local test server: Add Books uploads a generated EPUB as the editor
/// (through the same background upload path the share extension uses), the app finds the
/// ingested book with its quick sync, and the test deletes it again as the admin (the editor has
/// no delete role), so the library ends as it started. scripts/test-ui.sh also removes any
/// "Colophon UI Test Upload" book an interrupted run leaves behind.
final class UploadTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testUploadIngestAndDeleteAsAdmin() async throws {
        guard let account = TestServerAccount.fromEnvironment, let admin = TestServerAdmin.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server, the account and the admin.")
        }
        app = XCUIApplication()
        app.launchEnvironment["COLOPHON_UITEST_UPLOAD"] = "1"
        app.launch()
        app.openLibraryList(account)

        XCTContext.runActivity(named: "Upload a generated book") { _ in
            app.chooseInLibraryMenu("library.addBooks", title: "Add Books…")
            let testBook = app.buttons["upload.testBook"]
            XCTAssertTrue(testBook.waitForExistence(timeout: 10), "Add Books")
            testBook.tap()
        }

        var title = ""
        XCTContext.runActivity(named: "The server ingests it and the app finds it") { _ in
            let row = app.elements("upload.row").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), "upload row")
            waitUntil(row, "label CONTAINS %@", "In your library as", timeout: 120)
            let label = row.label
            guard let start = label.range(of: "In your library as “"), let end = label.range(of: "”", range: start.upperBound..<label.endIndex) else {
                XCTFail("no title in \(label)")
                return
            }
            title = String(label[start.upperBound..<end.lowerBound])
            XCTAssertTrue(title.hasPrefix("Colophon UI Test Upload"), title)
            app.buttons["upload.done"].tap()
            app.searchLibrary(title)
            waitUntil(app.element("library.resultCount"), "label == %@", "1 book", timeout: 20)
            app.searchLibrary("")
        }
        guard !title.isEmpty else { return }

        let deleted = try await admin.deleteBooks(titled: title)
        XCTAssertEqual(deleted, 1, "deleted as admin")
        let left = try await admin.bookIDs(titled: title)
        XCTAssertTrue(left.isEmpty, "the upload is gone from the server")
    }
}

/// The admin account, for removing what a test uploaded. Talks only to the local test server.
struct TestServerAdmin {
    let url: URL
    let username: String
    let password: String
    let session = URLSession(configuration: .ephemeral)

    static var fromEnvironment: TestServerAdmin? {
        let environment = ProcessInfo.processInfo.environment
        guard let string = environment["COLOPHON_UITEST_URL"], let url = URL(string: string),
              ["127.0.0.1", "localhost"].contains(url.host() ?? ""),
              let username = environment["COLOPHON_UITEST_ADMIN_USER"], !username.isEmpty,
              let password = environment["COLOPHON_UITEST_ADMIN_PASSWORD"]
        else { return nil }
        return TestServerAdmin(url: url, username: username, password: password)
    }

    private func page(_ path: String) async throws -> String {
        let (data, _) = try await session.data(from: url.appending(path: path))
        return String(decoding: data, as: UTF8.self)
    }

    private static func csrf(in html: String) -> String? {
        guard let range = html.range(of: #"name="csrf_token" value=""#) else { return nil }
        return String(html[range.upperBound...].prefix { $0 != "\"" })
    }

    /// One login per test run (the server allows 3 a minute per account).
    private func login() async throws {
        if try await usesAPI() { return try await apiLogin() }
        if try await page("/me").contains("name=\"kindle_mail\"") { return }
        guard let token = Self.csrf(in: try await page("/login")) else { throw URLError(.badServerResponse) }
        var request = URLRequest(url: url.appending(path: "/login"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        func encode(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value }
        let fields = [("next", "/"), ("csrf_token", token), ("username", username), ("password", password)]
        request.httpBody = Data(fields.map { "\($0.0)=\(encode($0.1))" }.joined(separator: "&").utf8)
        _ = try await session.data(for: request)
        guard try await page("/me").contains("name=\"kindle_mail\"") else { throw URLError(.userAuthenticationRequired) }
    }

    /// CWA 5 has only its JSON API (docs/API_NOTES.md §18).
    private func usesAPI() async throws -> Bool { try await page("/health").contains("CWA/v5.") }

    private func api(_ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil) async throws -> (Int, [String: Any]) {
        var request = URLRequest(url: url.appending(path: "/api/v1" + path).appending(queryItems: query))
        request.httpMethod = method
        if method != "GET" {
            request.setValue(try await api("GET", "/auth/csrf").1["csrf_token"] as? String, forHTTPHeaderField: "X-CSRFToken")
        }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:])
    }

    private func apiLogin() async throws {
        if try await api("GET", "/auth/me").0 == 200 { return }
        guard try await api("POST", "/auth/login", body: ["username": username, "password": password]).0 == 200 else {
            throw URLError(.userAuthenticationRequired)
        }
    }

    func bookIDs(titled title: String) async throws -> [Int] {
        try await login()
        if try await usesAPI() {
            let items = try await api("GET", "/table", query: [.init(name: "q", value: title)]).1["items"] as? [[String: Any]] ?? []
            return items.filter { $0["title"] as? String == title }.compactMap { $0["id"] as? Int }
        }
        var components = URLComponents(url: url.appending(path: "/ajax/listbooks"), resolvingAgainstBaseURL: false)!
        components.queryItems = [.init(name: "offset", value: "0"), .init(name: "limit", value: "50"), .init(name: "search", value: title)]
        let (data, _) = try await session.data(from: components.url!)
        let rows = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["rows"] as? [[String: Any]] ?? []
        return rows.filter { $0["title"] as? String == title }.compactMap { $0["id"] as? Int }
    }

    /// Deletes every book with exactly this title (`POST /ajax/delete/<id>`); returns how many.
    func deleteBooks(titled title: String) async throws -> Int {
        guard title.hasPrefix("Colophon UI Test Upload") else { return 0 }
        let ids = try await bookIDs(titled: title)
        if try await usesAPI() {
            var deleted = 0
            for id in ids where (200...299).contains(try await api("DELETE", "/books/\(id)").0) { deleted += 1 }
            return deleted
        }
        guard let token = Self.csrf(in: try await page("/me")) else { throw URLError(.badServerResponse) }
        var deleted = 0
        for id in ids {
            var request = URLRequest(url: url.appending(path: "/ajax/delete/\(id)"))
            request.httpMethod = "POST"
            request.setValue(token, forHTTPHeaderField: "X-CSRFToken")
            request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
            let (data, _) = try await session.data(for: request)
            if String(decoding: data, as: UTF8.self).contains("Successfully") { deleted += 1 }
        }
        return deleted
    }
}
