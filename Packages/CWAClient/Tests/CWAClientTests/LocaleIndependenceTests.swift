import Foundation
import Testing
@testable import CWAClient

/// The client recognises CWA's answers without reading English words: the same pages recorded
/// in a German account (`Fixtures/cwa-4.0.8/locale/`, test-server/record_locale_fixtures.py)
/// must give the same results as the English ones.
@Suite("locale-independent parsing (German account fixtures)")
struct LocaleIndependenceTests {
    // MARK: - A client on scripted routes

    /// A signed-in client whose requests are answered by `route` (method, path, request).
    static func client(_ route: @escaping @Sendable (String, String, URLRequest) -> HTTPResponse?) throws -> (CWAClient, StubTransport) {
        let transport = StubTransport { request in
            let url = request.url ?? URL(string: "http://cwa.test/")!
            let method = request.httpMethod ?? "GET"
            if let answer = route(method, url.path, request) { return answer }
            if method == "GET", url.path == "/me" {
                return .html(#"<html><body><a id="top_user" href="/me">editor</a><form><input type="hidden" name="csrf_token" value="t"></form></body></html>"#, url: url)
            }
            return .html("<title>404</title>", status: 404, url: url)
        }
        let session = CWASession(
            configuration: try ServerConfiguration(serverURL: "http://cwa.test"), transport: transport,
            credentialProvider: StaticCredentialProvider(Credentials(username: "editor", password: "secret")),
            rateLimiter: LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10))
        )
        return (CWAClient(session: session), transport)
    }

    static func summary() throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Fixtures.data("locale/summary_de.json")) as? [String: Any])
    }

    // MARK: - Login rate limit

    @Test func rateLimitIsReadFromTheLimiterHeadersNotTheWords() throws {
        let attempts = try #require(Self.summary()["login_rate_limit"] as? [[String: Any]])
        let limited = try Fixtures.text("locale/login_ratelimited_de.html")
        let lastWrong = try Fixtures.text("locale/login_wrong_password_last_de.html")
        func answer(_ html: String, _ attempt: Int) throws -> (HTTPResponse, [FlashMessage]) {
            let headers = try #require(attempts[attempt - 1]["ratelimit_headers"] as? [String: String])
            let response = HTTPResponse.html(html, headers: headers)
            return (response, try HTMLPageParser().parse(html).flashMessages)
        }
        let (fourth, fourthFlashes) = try answer(limited, 4)
        #expect(fourthFlashes.contains { $0.text.contains("warten") }, "the refusal is in German")
        #expect(CWASession.isRateLimitAnswer(fourth, flashes: fourthFlashes))
        // The last allowed attempt leaves nothing: the next one is refused, so it also reads as limited.
        let (third, thirdFlashes) = try answer(lastWrong, 3)
        #expect(CWASession.isRateLimitAnswer(third, flashes: thirdFlashes))
        // A wrong password with attempts left is not a rate limit.
        let first = HTTPResponse.html(lastWrong, headers: ["X-RateLimit-Remaining": "2", "Retry-After": "60"])
        #expect(!CWASession.isRateLimitAnswer(first, flashes: thirdFlashes))
        // Without the limiter's headers (stripped by a proxy) only the English word is left.
        #expect(CWASession.isRateLimitAnswer(.html(""), flashes: [FlashMessage(category: .danger, text: "Please wait one minute before next login")]))
        #expect(!CWASession.isRateLimitAnswer(.html(""), flashes: fourthFlashes))
    }

    @Test func germanRateLimitAnswerStopsTheLogin() async throws {
        let limited = try Fixtures.text("locale/login_ratelimited_de.html")
        let login = try Fixtures.text("locale/login_page_de.html").replacingOccurrences(of: "<REDACTED_CSRF>", with: "t")
        let (client, transport) = try Self.client { method, path, _ in
            switch (method, path) {
            case ("GET", "/login"): .html(login)
            case ("POST", "/login"): .html(limited, headers: ["X-RateLimit-Limit": "3", "X-RateLimit-Remaining": "0", "Retry-After": "60"])
            default: nil
            }
        }
        await #expect(throws: CWAError.rateLimited(retryAfter: nil)) {
            do {
                try await client.login(Credentials(username: "editor", password: "secret"))
            } catch CWAError.rateLimited {
                throw CWAError.rateLimited(retryAfter: nil)
            }
        }
        #expect(transport.paths(method: "POST") == ["/login"], "one attempt, no retry")
    }

    // MARK: - Login page

    @Test func germanLoginPageIsReadByStructure() throws {
        let html = try Fixtures.text("locale/login_page_de.html")
        let info = try #require(LoginPageInfo.parse(html))
        #expect(info.hasPasswordForm)
        #expect(!info.standardLoginDisabled)
        #expect(info.mailServer == .probablyNotConfigured)
    }

    @Test func disabledStandardLoginIsSeenInAnyLanguage() throws {
        // CWA leaves the fields out and shows an info box in the visitor's language.
        var html = try Fixtures.text("locale/login_page_de.html")
        let form = try #require(html.range(of: #"<div class="cwa-field">[\s\S]*?<button type="submit" name="submit"[^>]*>[^<]*</button>"#, options: .regularExpression))
        html.replaceSubrange(form, with: """
            <div class="cwa-login-alert cwa-login-alert-info" role="status">
              Die Standardanmeldung ist deaktiviert. Bitte verwenden Sie eine der alternativen Anmeldemethoden.
            </div>
            """)
        let info = try #require(LoginPageInfo.parse(html))
        #expect(!info.hasPasswordForm)
        #expect(info.standardLoginDisabled)
        #expect(info.mailServer == .unknown)
    }

    // MARK: - Shelves

    @Test func sidebarGivesExactNamesAndThePublicFlagInGerman() throws {
        let shelves = try ShelfPageParser.sidebarShelves(try Fixtures.text("locale/me_editor_de.html"))
        let regular = shelves.filter { $0.kind == .regular }
        #expect(regular.map(\.name) == ["Detective Fiction", "Editor Picks", "Kobo Reading"])
        #expect(regular.map(\.isPublic) == [true, false, false], "„(Öffentlich)“ marks the public shelf")
        let reading = try #require(shelves.first { $0.kind == .magic && $0.name == "Currently Reading" })
        #expect(reading.icon == "📖")
        #expect(!shelves.contains { $0.name.contains("(") }, "no translated suffix in any name")
    }

    @Test func sidebarPublicFlagHandlesParenthesesAndShortenedNames() {
        #expect(!ShelfPageParser.hasSuffixGroup(shown: "Foo (bar)", name: "Foo (bar)"), "a private name ending in parentheses")
        #expect(ShelfPageParser.hasSuffixGroup(shown: "Foo (bar) (Öffentlich)", name: "Foo (bar)"))
        #expect(ShelfPageParser.hasSuffixGroup(shown: "A very long... (Public)", name: "A very long shelf name"))
        #expect(!ShelfPageParser.hasSuffixGroup(shown: "A very long...", name: "A very long shelf name"))
    }

    @Test func sidebarWithoutShelvesSectionIsAnError() {
        #expect(throws: CWAError.self) {
            _ = try ShelfPageParser.sidebarShelves("<html><body><p>Wartung</p></body></html>")
        }
    }

    @Test func feedShelvesTakeTheirNamesFromTheSidebar() async throws {
        let index = try Fixtures.data("locale/opds_shelfindex_editor_de.xml")
        let magic = try Fixtures.data("locale/opds_magicshelfindex_editor_de.xml")
        let me = try Fixtures.text("locale/me_editor_de.html")
        let (client, _) = try Self.client { method, path, _ in
            switch (method, path) {
            case ("GET", "/opds/shelfindex"): HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/atom+xml"], body: index, url: URL(string: "http://cwa.test/opds/shelfindex")!)
            case ("GET", "/opds/magicshelfindex"): HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/atom+xml"], body: magic, url: URL(string: "http://cwa.test/opds/magicshelfindex")!)
            case ("GET", "/me"): .html(me)
            default: nil
            }
        }
        let shelves = try await client.shelves()
        let detective = try #require(shelves.first { $0.kind == .regular && $0.id == 1 })
        #expect(detective.name == "Detective Fiction")
        #expect(detective.isPublic)
        #expect(shelves.filter { $0.kind == .magic }.allSatisfy { !$0.name.contains("Magisch") })
    }

    @Test func shelfDeleteRefusalIsReadByFlashCategory() async throws {
        let page = try Fixtures.text("locale/shelf_delete_missing_de.html")
        let (client, _) = try Self.client { method, path, _ in
            switch (method, path) {
            case ("POST", "/shelf/delete/999999"): .redirect(to: "/")
            case ("GET", "/"): .html(page)
            default: nil
            }
        }
        await #expect(throws: CWAError.forbidden) { try await client.deleteShelf(999_999) }
    }

    /// Anonymous browsing (docs/COMPATIBILITY.md "Library shapes"): a shelf page this session may
    /// not open redirects to the index, which must not read as an empty shelf.
    @Test func aShelfPageThatRedirectsIsNotAnEmptyShelf() async throws {
        let (client, _) = try Self.client { method, path, _ in
            switch (method, path) {
            case ("GET", "/shelf/5"): .redirect(to: "/")
            case ("GET", "/"): .html("<html><body>Guest's library</body></html>")
            default: nil
            }
        }
        await #expect(throws: CWAError.self) {
            _ = try await client.htmlShelfBooks(RemoteShelf(id: 5, kind: .regular, name: "Private", isPublic: false))
        }
    }

    @Test func shelfFormRefusalIsReadByRedirectTarget() async throws {
        let (client, _) = try Self.client { method, path, _ in
            switch (method, path) {
            case ("POST", "/shelf/create"): .redirect(to: "/")
            case ("GET", "/"): .html(#"<div id="flash_danger">Leider ist es dir nicht erlaubt, ein öffentliches Regal zu erstellen</div>"#)
            default: nil
            }
        }
        await #expect(throws: CWAError.forbidden) {
            _ = try await client.createShelf(ShelfSettings(name: "Neu", isPublic: true, koboSync: nil))
        }
    }

    // MARK: - Send to e-reader and tasks

    @Test func mailNotConfiguredIsToldByComparingTwoRefusals() async throws {
        let refused = try EReaderSendParser().parseSendResponse(try Fixtures.data("locale/send_refused_de.json"))
        guard case .refused(let message) = refused else { Issue.record("expected a refusal"); return }
        #expect(message.contains("SMTP-Einstellungen"))
        let probe = try Fixtures.data("locale/send_selected_empty_de.json")
        let (client, transport) = try Self.client { method, path, _ in
            method == "POST" && path == "/send_selected/2" ? .json(probe) : nil
        }
        #expect(await client.classifySendRefusal(bookID: 2, message: message) == .mailNotConfigured)
        let body = String(decoding: transport.requests.last { $0.url?.path == "/send_selected/2" }?.httpBody ?? Data(), as: UTF8.self)
        #expect(!body.contains("selected_emails"), "the probe names no address, so nothing can be sent")

        // With mail set up, the probe's answer differs ("Keine E-Mail-Adressen ausgewählt").
        let (other, _) = try Self.client { method, path, _ in
            method == "POST" && path == "/send_selected/2"
                ? .json(Data(#"[{"type": "danger", "message": "Keine E-Mail-Adressen ausgewählt"}]"#.utf8)) : nil
        }
        #expect(await other.classifySendRefusal(bookID: 2, message: "Bitte aktualisiere dein Profil mit einer gültigen eReader-E-Mail.") == .other)
        // A failed probe says nothing.
        let (broken, _) = try Self.client { _, _, _ in nil }
        #expect(await broken.classifySendRefusal(bookID: 2, message: message) == nil)
    }

    @Test func emailTasksAreToldByShapeNotName() throws {
        let tasks = try EReaderSendParser().parseTasks(try Fixtures.data("locale/emailstat_editor_de.json"))
        #expect(tasks.count == 1)
        #expect(tasks.allSatisfy { !$0.isEmail }, "a German upload task (no book link) is not an e-mail")
        let list = Data("""
        [{"task_id": "m", "user": "editor", "stat": 3, "progress": "100 %",
          "taskMessage": "E-Mail: <a href=\\"/book/2\\">Stolz und Vorurteil</a> an E-Reader senden"},
         {"task_id": "c", "user": "editor", "stat": 2, "progress": "50 %",
          "taskMessage": "Konvertieren: EPUB -> MOBI: <a href=\\"/book/2\\">Stolz und Vorurteil</a>"},
         {"task_id": "e", "user": "editor", "stat": 3, "progress": "100 %",
          "taskMessage": "E-mail: <a href=\\"/book/3\\">Emma</a> send to eReader"}]
        """.utf8)
        let parsed = try EReaderSendParser().parseTasks(list)
        #expect(parsed.map(\.isEmail) == [true, false, true])
    }

    // MARK: - Layout language

    @Test func accountLocaleComesFromTheHTMLLangAttribute() throws {
        let page = try HTMLPageParser().parse(try Fixtures.text("locale/me_editor_de.html"))
        #expect(page.pageLanguage == "de")
        #expect(try HTMLPageParser().parse("<html><body></body></html>").pageLanguage == nil)
    }
}
