#if SHELFMARK
import Foundation
import Testing
@testable import ShelfmarkClient

@Suite struct ConfigurationTests {
    @Test func normalisesAddresses() {
        #expect(ShelfmarkConfiguration.normalizedURL("shelfmark.example.com")?.absoluteString == "https://shelfmark.example.com")
        #expect(ShelfmarkConfiguration.normalizedURL(" https://h.example/sub/ ")?.absoluteString == "https://h.example/sub")
        #expect(ShelfmarkConfiguration.normalizedURL("https://h.example/api")?.absoluteString == "https://h.example")
        #expect(ShelfmarkConfiguration.normalizedURL("http://127.0.0.1:18084")?.absoluteString == "http://127.0.0.1:18084")
        #expect(ShelfmarkConfiguration.normalizedURL("") == nil)
        #expect(ShelfmarkConfiguration.normalizedURL("ftp://h.example") == nil)
        #expect(ShelfmarkConfiguration.normalizedURL("https://h.example/?q=1") == nil)
    }

    @Test func apiKeyNeedsHTTPSExceptLoopback() throws {
        #expect(throws: ShelfmarkError.httpsRequired) {
            try ShelfmarkConfiguration(serverURL: "http://192.168.1.20:8084", auth: .apiKey("k"))
        }
        #expect(throws: ShelfmarkError.httpsRequired) {
            try ShelfmarkConfiguration(serverURL: "http://shelfmark.local", auth: .apiKey("k"))
        }
        #expect(throws: ShelfmarkError.httpsRequired) {
            try ShelfmarkConfiguration(serverURL: "http://127.0.0.1.example.com", auth: .apiKey("k"))
        }
        _ = try ShelfmarkConfiguration(serverURL: "https://shelfmark.example.com", auth: .apiKey("k"))
        _ = try ShelfmarkConfiguration(serverURL: "http://127.0.0.1:18084", auth: .apiKey("k"))
        _ = try ShelfmarkConfiguration(serverURL: "http://localhost:8084", auth: .apiKey("k"))
        _ = try ShelfmarkConfiguration(serverURL: "http://[::1]:8084", auth: .apiKey("k"))
        // Passwords follow the app's existing rule (local http allowed by ATS).
        _ = try ShelfmarkConfiguration(serverURL: "http://192.168.1.20:8084", auth: .password(username: "u", password: "p"))
        #expect(throws: ShelfmarkError.invalidServerURL) {
            try ShelfmarkConfiguration(serverURL: "not a url", auth: .none)
        }
    }
}

@Suite struct RequestBuilderTests {
    @Test func bearerKeyAndCustomHeaders() async throws {
        let transport = StubTransport { _ in StubTransport.json(200, #"{"queued":{}}"#) }
        let client = try makeClient(auth: .apiKey("secret"), headers: ["CF-Access-Client-Id": "abc", "Authorization": "evil"], transport: transport)
        _ = try await client.status()
        let request = try #require(transport.requests.first)
        #expect(request.url?.absoluteString == "http://127.0.0.1:18084/api/status")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        #expect(request.value(forHTTPHeaderField: "CF-Access-Client-Id") == "abc")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Colophon")
    }

    @Test func xApiKeyHeader() async throws {
        let transport = StubTransport { _ in StubTransport.json(200, "{}") }
        let client = try makeClient(auth: .apiKey("secret", header: .xApiKey), transport: transport)
        _ = try await client.status()
        let request = try #require(transport.requests.first)
        #expect(request.value(forHTTPHeaderField: "X-Api-Key") == "secret")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func unauthenticatedRoutesCarryNoKey() async throws {
        let transport = StubTransport { _ in StubTransport.json(200, #"{"status":"ok"}"#) }
        let client = try makeClient(auth: .apiKey("secret"), transport: transport)
        _ = try await client.health()
        #expect(transport.requests.first?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func subPathBaseURL() async throws {
        let transport = StubTransport { _ in StubTransport.json(200, "{}") }
        let client = try makeClient(url: "https://example.com/shelfmark/", transport: transport)
        _ = try await client.serverConfig()
        #expect(transport.requests.first?.url?.absoluteString == "https://example.com/shelfmark/api/config")
    }

    @Test func metadataSearchQuery() async throws {
        let transport = StubTransport { _ in StubTransport.json(200, try Fixtures.live("metadata/search_query")) }
        let client = try makeClient(transport: transport)
        let page = try await client.search(ShelfmarkSearchQuery(text: " pride & prejudice ", fields: ["author": "Austen", "title": ""], page: 2, limit: 500, sort: "newest"))
        #expect(page.books.count == 10)
        let components = try #require(transport.requests.first?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(components.path == "/api/metadata/search")
        #expect(items == ["query": "pride & prejudice", "author": "Austen", "page": "2", "limit": "100", "content_type": "ebook", "sort": "newest"])
    }

    @Test func emptySearchDoesNotHitTheServer() async throws {
        let transport = StubTransport { _ in StubTransport.json(500, "{}") }
        let client = try makeClient(transport: transport)
        let page = try await client.search(ShelfmarkSearchQuery(text: "   "))
        #expect(page.books.isEmpty && transport.requests.isEmpty)
    }

    @Test func releaseQueryAndTimeout() async throws {
        let transport = StubTransport { _ in StubTransport.json(200, try Fixtures.derived("releases_results")) }
        let client = try makeClient(transport: transport)
        let book = ShelfmarkBook(provider: "openlibrary", providerID: "OL450063W", title: "Frankenstein", authors: ["Mary Shelley"])
        let result = try await client.releases(ShelfmarkReleaseQuery(book: book, languages: ["en", "de"]))
        #expect(result.releases.count == 8)
        let request = try #require(transport.requests.first)
        #expect(request.timeoutInterval == 315)
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items == ["provider": "openlibrary", "book_id": "OL450063W", "content_type": "ebook", "title": "Frankenstein",
                          "author": "Mary Shelley", "languages": "en,de"])
    }

    @Test func queueBodySendsTheReleaseVerbatimPlusBookContext() async throws {
        let transport = StubTransport { _ in StubTransport.json(200, #"{"status":"queued","priority":0}"#) }
        let client = try makeClient(transport: transport)
        let result = try ShelfmarkJSONReading.object(ShelfmarkReleaseResults.self, from: Fixtures.derived("releases_results"))
        let release = try #require(result.releases.first { $0.sourceID == "synthetic-n1" })
        var book = ShelfmarkBook(provider: "openlibrary", providerID: "OL1", title: "Frankenstein", authors: ["Mary Shelley"], publishYear: 1818, seriesName: "S", seriesPosition: 2)
        book.coverURL = "/api/covers/x"
        let queued = try await client.queue(release, for: book)
        #expect(queued.taskID == "synthetic-n1" && queued.priority == 0)
        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "POST" && request.url?.path == "/api/releases/download")
        let sent = body(request)
        #expect(sent["source"]?.string == "newznab" && sent["source_id"]?.string == "synthetic-n1")
        #expect(sent["extra"]?["future_field"]?["nested"]?.bool == true) // unknown fields survive
        #expect(sent["author"]?.string == "Mary Shelley" && sent["year"]?.string == "1818")
        #expect(sent["preview"]?.string == "/api/covers/x" && sent["series_name"]?.string == "S" && sent["series_position"]?.double == 2)
        #expect(sent["content_type"]?.string == "ebook" && sent["search_mode"]?.string == "universal")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test func bookAndReleaseRequestBodies() throws {
        let book = ShelfmarkBook(provider: "openlibrary", providerID: "OL52267W", title: "The Time Machine", authors: ["H. G. Wells"], publishYear: 1895)
        let bookLevel = ShelfmarkClient.requestBody(book: book, release: nil, note: "  please ", contentType: .ebook).object!
        #expect(bookLevel["release_data"] == .null)
        #expect(bookLevel["note"]?.string == "please")
        #expect(bookLevel["context"]?["source"]?.string == "*" && bookLevel["context"]?["request_level"]?.string == "book")
        #expect(bookLevel["book_data"]?["title"]?.string == "The Time Machine" && bookLevel["book_data"]?["year"]?.string == "1895")
        #expect(bookLevel["book_data"]?["provider_id"]?.string == "OL52267W")
        let release = ShelfmarkRelease(source: "direct_download", sourceID: "synthetic-d1", title: "x", format: "epub")
        let releaseLevel = ShelfmarkClient.requestBody(book: book, release: release, note: "  ", contentType: .ebook).object!
        #expect(releaseLevel["note"] == nil)
        #expect(releaseLevel["release_data"]?["source_id"]?.string == "synthetic-d1")
        #expect(releaseLevel["context"]?["source"]?.string == "direct_download" && releaseLevel["context"]?["request_level"]?.string == "release")
    }

    @Test func requestOutcomes() async throws {
        let responses = Counter()
        let transport = StubTransport { _ in
            responses.next() == 1
                ? StubTransport.json(201, try Fixtures.live("requests/create_book_request"))
                : StubTransport.json(200, try Fixtures.derived("request_create_download_mode"))
        }
        let client = try makeClient(transport: transport)
        let book = ShelfmarkBook(provider: "openlibrary", providerID: "OL1", title: "T")
        guard case .requested(let record) = try await client.createRequest(book: book, release: nil, note: nil) else {
            Issue.record("expected a request"); return
        }
        #expect(record.id == 1)
        let release = ShelfmarkRelease(source: "direct_download", sourceID: "synthetic-d1", title: "T")
        #expect(try await client.createRequest(book: book, release: release, note: nil) == .queued(ShelfmarkQueueResult(taskID: "synthetic-d1", priority: 0)))
    }

    @Test func adminRequestRoutes() async throws {
        let transport = StubTransport { _ in StubTransport.json(200, try Fixtures.live("requests/admin_reject")) }
        let client = try makeClient(transport: transport)
        let release = ShelfmarkRelease(source: "direct_download", sourceID: "synthetic-d1", title: "T")
        try await client.fulfilRequest(id: 7, with: .asRequested)
        try await client.fulfilRequest(id: 7, with: .release(release), adminNote: "ok")
        try await client.fulfilRequest(id: 7, with: .manual)
        try await client.rejectRequest(id: 7, adminNote: "no")
        try await client.reopenRequest(id: 7)
        try await client.cancelRequest(id: 7)
        let requests = transport.requests
        #expect(requests.map { "\($0.httpMethod!) \($0.url!.path)" } == [
            "POST /api/admin/requests/7/fulfil", "POST /api/admin/requests/7/fulfil", "POST /api/admin/requests/7/fulfil",
            "POST /api/admin/requests/7/reject", "POST /api/admin/requests/7/reopen", "DELETE /api/requests/7",
        ])
        #expect(body(requests[0]).isEmpty)
        #expect(body(requests[1])["release_data"]?["source_id"]?.string == "synthetic-d1" && body(requests[1])["admin_note"]?.string == "ok")
        #expect(body(requests[2])["manual_approval"]?.bool == true)
        #expect(body(requests[3])["admin_note"]?.string == "no")
    }

    @Test func cancelRetryDismissPaths() async throws {
        let transport = StubTransport { _ in StubTransport.json(200, #"{"status":"ok"}"#) }
        let client = try makeClient(transport: transport)
        try await client.cancelDownload(id: "12:https://tracker/x?id=1")
        try await client.retryDownload(id: "dl_abc")
        try await client.dismiss([.download("a")])
        try await client.dismiss([.download("a"), .request(3)])
        try await client.dismiss([])
        let requests = transport.requests
        #expect(requests.count == 4)
        #expect(requests[0].httpMethod == "DELETE")
        #expect(requests[0].url?.absoluteString == "http://127.0.0.1:18084/api/download/12:https:%2F%2Ftracker%2Fx%3Fid=1/cancel")
        #expect(requests[1].url?.path == "/api/download/dl_abc/retry")
        #expect(body(requests[2]) == ["item_type": .string("download"), "item_key": .string("download:a")])
        #expect(requests[3].url?.path == "/api/activity/dismiss-many")
        #expect(body(requests[3])["items"]?.array?.count == 2)
    }

    @Test func coverRequests() throws {
        let transport = StubTransport { _ in StubTransport.json(200, "{}") }
        let client = try makeClient(auth: .apiKey("secret"), transport: transport)
        let local = try #require(client.coverRequest("/api/covers/openlibrary_OL1?url=abc"))
        #expect(local.url?.absoluteString == "http://127.0.0.1:18084/api/covers/openlibrary_OL1?url=abc")
        #expect(local.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        let remote = try #require(client.coverRequest("https://covers.openlibrary.org/b/id/1-L.jpg"))
        #expect(remote.value(forHTTPHeaderField: "Authorization") == nil) // never leak the key
        #expect(client.coverRequest("javascript:alert(1)") == nil)
    }
}

@Suite struct AuthFlowTests {
    @Test func passwordSignsInOnceThenReuses() async throws {
        let transport = StubTransport { request in
            request.url?.path == "/api/auth/login" ? StubTransport.json(200, #"{"success":true}"#) : StubTransport.json(200, #"{}"#)
        }
        let client = try makeClient(auth: .password(username: "reader", password: "pw"), transport: transport)
        _ = try await client.status()
        _ = try await client.status()
        #expect(transport.paths == ["/api/auth/login", "/api/status", "/api/status"])
        let login = body(transport.requests[0])
        #expect(login == ["username": .string("reader"), "password": .string("pw"), "remember_me": .bool(true)])
        #expect(transport.requests[1].value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func expiredSessionSignsInAgainOnce() async throws {
        let statusCalls = Counter()
        let transport = StubTransport { request in
            if request.url?.path == "/api/auth/login" { return StubTransport.json(200, #"{"success":true}"#) }
            return statusCalls.next() == 2 ? StubTransport.json(401, #"{"error":"Unauthorized"}"#) : StubTransport.json(200, "{}")
        }
        let client = try makeClient(auth: .password(username: "reader", password: "pw"), transport: transport)
        _ = try await client.status()
        _ = try await client.status()
        #expect(transport.paths == ["/api/auth/login", "/api/status", "/api/status", "/api/auth/login", "/api/status"])
    }

    @Test func persistentUnauthorizedDoesNotLoop() async throws {
        let transport = StubTransport { request in
            request.url?.path == "/api/auth/login" ? StubTransport.json(200, #"{"success":true}"#) : StubTransport.json(401, #"{"error":"Unauthorized"}"#)
        }
        let client = try makeClient(auth: .password(username: "reader", password: "pw"), transport: transport)
        await #expect(throws: ShelfmarkError.unauthorized) { try await client.status() }
        #expect(transport.paths.filter { $0 == "/api/auth/login" }.count == 2)
    }

    @Test func wrongPasswordAndLockout() async throws {
        let transport = StubTransport { _ in StubTransport.json(401, try Fixtures.live("auth/login_wrong_password")) }
        let client = try makeClient(auth: .password(username: "reader", password: "bad"), transport: transport)
        await #expect(throws: ShelfmarkError.invalidCredentials("Invalid username or password.")) { try await client.status() }
        #expect(transport.paths == ["/api/auth/login"]) // never retries a rejected password

        let locked = StubTransport { _ in
            StubTransport.json(429, #"{"error":"Account locked due to 10 failed login attempts. Try again in 30 minutes."}"#)
        }
        let lockedClient = try makeClient(auth: .password(username: "reader", password: "bad"), transport: locked)
        await #expect(throws: ShelfmarkError.lockedOut("Account locked due to 10 failed login attempts. Try again in 30 minutes.")) {
            try await lockedClient.signIn()
        }
    }

    @Test func proxyAndOIDCModesRefusePasswords() async throws {
        let proxy = StubTransport { _ in StubTransport.json(401, #"{"error":"Proxy authentication is enabled"}"#) }
        let client = try makeClient(auth: .password(username: "u", password: "p"), transport: proxy)
        await #expect(throws: ShelfmarkError.passwordLoginUnavailable(.proxy)) { try await client.signIn() }
        let oidc = StubTransport { _ in StubTransport.json(403, #"{"error":"Local authentication is disabled"}"#) }
        let oidcClient = try makeClient(auth: .password(username: "u", password: "p"), transport: oidc)
        await #expect(throws: ShelfmarkError.passwordLoginUnavailable(.oidc)) { try await oidcClient.signIn() }
    }

    @Test func apiKeyNeverLogsInAndMapsUnauthorized() async throws {
        let transport = StubTransport { _ in StubTransport.json(401, try Fixtures.live("apikey/status_wrong_key")) }
        let client = try makeClient(auth: .apiKey("wrong"), transport: transport)
        await #expect(throws: ShelfmarkError.unauthorized) { try await client.status() }
        #expect(transport.paths == ["/api/status"])
    }

    @Test func signOutPostsLogoutAndClearsCookies() async throws {
        let transport = StubTransport { request in
            request.url?.path == "/api/auth/logout" ? StubTransport.json(200, try Fixtures.live("auth/logout")) : StubTransport.json(200, #"{"success":true}"#)
        }
        let client = try makeClient(auth: .password(username: "u", password: "p"), transport: transport)
        try await client.signIn()
        await client.signOut()
        #expect(transport.paths == ["/api/auth/login", "/api/auth/logout"])
        #expect(transport.cookieClears == 2) // before the fresh login, and on sign-out
    }
}

@Suite struct ErrorMappingTests {
    private func error(_ status: Int, _ fixture: Data) async throws -> ShelfmarkError? {
        let transport = StubTransport { _ in StubTransport.json(status, fixture) }
        let client = try makeClient(transport: transport)
        do {
            _ = try await client.status()
            return nil
        } catch let error as ShelfmarkError {
            return error
        }
    }

    @Test func mapsEveryRecordedShape() async throws {
        #expect(try await error(403, Data(#"{"error":"Admin access required"}"#.utf8)) == .adminRequired)
        let policy = try await error(403, Fixtures.live("releases/download_requester_policy"))
        #expect(policy?.serverError?.requiredMode == .requestBook)
        if case .policy = policy {} else { Issue.record("expected .policy, got \(String(describing: policy))") }
        let releaseLevel = try await error(403, Fixtures.live("requests/create_release_level_for_request_book"))
        #expect(releaseLevel?.serverError?.message == "Policy requires book-level requests")
        let duplicate = try await error(409, Fixtures.live("requests/create_duplicate"))
        #expect(duplicate == .server(ShelfmarkServerError(status: 409, message: "Duplicate pending request exists for this title/author/content_type", code: "duplicate_pending_request")))
        let unconfigured = try await error(500, Fixtures.live("releases/download_unconfigured_source"))
        #expect(unconfigured?.serverError?.message == "Prowlarr is unavailable. Enable and configure the source in Settings.")
        let notOwned = try await error(403, Fixtures.derived("cancel_not_owned_403"))
        #expect(notOwned?.serverError?.code == "download_not_owned")
        let disabled = try await error(503, Fixtures.live("metadata/search_disabled_provider"))
        #expect(disabled?.isConnectivity == true)
        #expect(disabled?.errorDescription == "hardcover is not enabled. Enable it in Settings first.") // `message` wins
    }

    @Test func transportFailures() async throws {
        let offline = StubTransport { _ in throw URLError(.notConnectedToInternet) }
        let client = try makeClient(transport: offline)
        await #expect { try await client.status() } throws: { error in
            if case .network = error as? ShelfmarkError { return true }
            return false
        }
        let slow = StubTransport { _ in throw URLError(.timedOut) }
        let slowClient = try makeClient(transport: slow)
        await #expect(throws: ShelfmarkError.timedOut) { try await slowClient.status() }
    }
}
#endif
