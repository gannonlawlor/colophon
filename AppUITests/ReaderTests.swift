import XCTest

/// The in-app reader against the live local test server (Phases R1/R2). The test plays the
/// Kobo: it sets Emma's reading position through CWA's Kobo reading-state API with the editor's
/// Kobo token (exactly what a Kobo sends), then checks that Colophon opens at that sentence, that
/// reading in Colophon moves the server's position, and that a later Kobo position is picked up
/// when the book is opened again. Emma's previous position is put back afterwards; the KEPUB the
/// server converts is removed by `test-server/uitest_cleanup.py`.
final class ReaderTests: XCTestCase {
    private var app: XCUIApplication!

    /// Spans in Emma's KEPUB (kepubify output of the seed EPUB), in two different chapters.
    static let chapterA = "OEBPS/801687786609727734_158-h-8.htm.xhtml"
    static let spanA = "kobo.40.9"
    static let chapterC = "OEBPS/801687786609727734_158-h-15.htm.xhtml"
    static let spanC = "kobo.24.1"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testReadKoboEditionAndSyncPositionBothWays() async throws {
        guard let account = TestServerAccount.fromEnvironment,
              let token = ProcessInfo.processInfo.environment["COLOPHON_UITEST_KOBO_TOKEN"], !token.isEmpty else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server, account and Kobo token.")
        }
        let kobo = KoboStateClient(server: account.url, token: token)
        let emma = try await kobo.uuid(ofTitle: "Emma", account: account)
        let original = try await kobo.state(uuid: emma)
        do {
            try await run(kobo: kobo, emma: emma, account: account)
        } catch {
            await restore(original, kobo: kobo, emma: emma)
            throw error
        }
        await restore(original, kobo: kobo, emma: emma)
    }

    /// Puts Emma's previous position back.
    @MainActor
    private func restore(_ original: KoboStateClient.State?, kobo: KoboStateClient, emma: String) async {
        guard let original, original.source != nil || original.percent != nil else { return }
        try? await kobo.put(uuid: emma, source: original.source, span: original.span,
                            percent: original.percent, chapterPercent: original.chapterPercent, status: original.status)
    }

    @MainActor
    private func run(kobo: KoboStateClient, emma: String, account: TestServerAccount) async throws {
        // The Kobo is in chapter A.
        try await kobo.put(uuid: emma, source: Self.chapterA, span: Self.spanA, percent: 15, chapterPercent: 50, status: "Reading")

        app = XCUIApplication()
        app.launchEnvironment["COLOPHON_UITEST_READER_DEBUG"] = "1"
        // The Kobo edition is off by default (it adds a KEPUB format on the server); this test is about it.
        app.launchArguments += ["-reader.preferKEPUB", "YES"]
        app.launch()
        app.openLibraryList(account)
        openEmma()
        // A copy and position from an earlier run would make this a "continue": start clean.
        let remove = app.buttons["detail.removeDownload"]
        if remove.waitForExistence(timeout: 3) { remove.tap() }

        let debug = app.element("reader.debug")
        XCTContext.runActivity(named: "Read downloads the Kobo edition and opens at the Kobo's sentence") { _ in
            let read = app.buttons["detail.read"]
            XCTAssertTrue(read.waitForExistence(timeout: 20), "Read button")
            read.tap()
            XCTAssertTrue(app.element("reader.content").waitForExistence(timeout: 90), "reader open")
            XCTAssertTrue(debug.waitForExistence(timeout: 10), "reader debug state")
            acceptKoboOfferIfShown()
            waitUntil(debug, "label CONTAINS %@", "span=\(Self.spanA)|", timeout: 20)
            XCTAssertTrue(debug.label.contains("h-8.htm.xhtml"), debug.label)
            XCTAssertTrue(debug.label.contains("push=false"), "the Kobo's own position is not sent back: \(debug.label)")
        }

        XCTContext.runActivity(named: "The controls: close and title above, the position and one menu below") { _ in
            let close = app.buttons["reader.close"]
            let more = app.buttons["reader.more"]
            XCTAssertTrue(close.exists && more.waitForExistence(timeout: 5), "close and menu buttons")
            XCTAssertEqual(app.element("reader.title").label, "Emma")
            XCTAssertTrue(app.element("reader.slider").exists, "position bar")
            XCTAssertTrue(app.element("reader.percent").exists, "chapter and percent")
            let window = app.windows.firstMatch.frame
            XCTAssertLessThan(close.frame.midX, window.midX, "close is at the leading edge")
            XCTAssertLessThan(close.frame.midY, window.height * 0.2, "close is at the top")
            XCTAssertGreaterThan(more.frame.midX, window.midX, "the menu is at the trailing edge")
            XCTAssertGreaterThan(more.frame.midY, window.height * 0.8, "the menu is at the bottom")
            more.tap()
            let contents = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label BEGINSWITH %@", "reader.contents", "Contents")).firstMatch
            XCTAssertTrue(contents.waitForExistence(timeout: 5), "Contents in the menu")
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "reader.appearance", "Themes & Settings")).firstMatch.exists,
                          "Themes & Settings in the menu")
            contents.tap()
            XCTAssertTrue(app.elements("reader.toc.entry").firstMatch.waitForExistence(timeout: 10), "the table of contents")
            app.navigationBars["Contents"].buttons["Done"].tap()
            XCTAssertTrue(more.waitForExistence(timeout: 5), "back in the book")
        }

        XCTContext.runActivity(named: "Turning pages moves the position; closing sends it") { _ in
            let content = app.element("reader.content")
            for _ in 0..<3 {
                content.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
                usleep(600_000)
            }
            waitUntil(debug, "NOT (label CONTAINS %@)", "span=\(Self.spanA)|", timeout: 10)
            XCTAssertTrue(debug.label.contains("span=kobo."), "a Kobo span on the new page: \(debug.label)")
            app.buttons["reader.close"].tap()
            XCTAssertTrue(app.buttons["detail.read"].waitForExistence(timeout: 15), "back on the book")
        }
        let afterReading = try await kobo.waitForState(uuid: emma) { $0.span != Self.spanA && $0.span != nil }
        XCTAssertEqual(afterReading.source, Self.chapterA, "still in chapter A after three pages")
        XCTAssertGreaterThanOrEqual(afterReading.chapterPercent ?? 0, 0)
        XCTAssertEqual(afterReading.status, "Reading")
        let colophonSpan = try XCTUnwrap(afterReading.span)

        // The Kobo reads on to chapter C.
        try await kobo.put(uuid: emma, source: Self.chapterC, span: Self.spanC, percent: 30, chapterPercent: 10, status: "Reading")

        XCTContext.runActivity(named: "Opening again picks up the Kobo's newer position, with a way back") { _ in
            let read = app.buttons["detail.read"]
            waitUntil(read, "label CONTAINS %@", "Continue Reading", timeout: 10)
            read.tap()
            XCTAssertTrue(app.element("reader.content").waitForExistence(timeout: 30), "reader open")
            waitUntil(debug, "label CONTAINS %@", "span=\(Self.spanC)|", timeout: 20)
            let banner = app.element("reader.banner")
            XCTAssertTrue(banner.waitForExistence(timeout: 5), "banner about the move")
            let back = app.buttons["reader.banner.action"]
            XCTAssertTrue(back.exists, "Go Back offered")
            back.tap()
            waitUntil(debug, "label CONTAINS %@", "h-8.htm.xhtml", timeout: 15)
            app.buttons["reader.close"].tap()
        }
        // Going back is the reader's choice: it is sent to the server like any other move.
        let wentBack = try await kobo.waitForState(uuid: emma) { $0.source == Self.chapterA }
        XCTAssertNotNil(wentBack.span)
        _ = colophonSpan

        XCTContext.runActivity(named: "The downloaded copy can be removed") { _ in
            let remove = app.buttons["detail.removeDownload"]
            XCTAssertTrue(remove.waitForExistence(timeout: 10), "Remove")
            remove.tap()
            XCTAssertTrue(app.buttons["detail.read"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.element("detail.downloaded").exists)
        }

        XCTContext.runActivity(named: "Home's Continue Reading row opens Emma again") { _ in
            app.navigationBars.buttons.element(boundBy: 0).tap()
            app.searchLibrary("")
            app.openTabRoot("Home")
            let shelf = app.element("home.continueReading")
            XCTAssertTrue(shelf.waitForExistence(timeout: 10), "Continue Reading row")
            let emmaCard = app.buttons.matching(identifier: "home.continueReading.book")
                .matching(NSPredicate(format: "label CONTAINS %@", "Emma")).firstMatch
            XCTAssertTrue(emmaCard.waitForExistence(timeout: 5), "Emma on the shelf")
            emmaCard.tap()
            // Removed above, so this downloads the book again before opening it.
            XCTAssertTrue(app.element("reader.content").waitForExistence(timeout: 90), "reader open")
            waitUntil(debug, "label CONTAINS %@", "h-8.htm.xhtml", timeout: 20)
            app.buttons["reader.close"].tap()
            XCTAssertTrue(shelf.waitForExistence(timeout: 10), "back in the library")
        }
        // Leave no copy behind.
        openEmma()
        let removeAgain = app.buttons["detail.removeDownload"]
        if removeAgain.waitForExistence(timeout: 10) { removeAgain.tap() }
    }

    /// A PDF-only book opens in the PDF navigator and records a position. Kobo sync is switched
    /// off for this launch (argument domain), so nothing is sent to the server.
    @MainActor
    func testReadPDFOnlyBook() throws {
        guard let account = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }
        app = XCUIApplication()
        app.launchEnvironment["COLOPHON_UITEST_READER_DEBUG"] = "1"
        app.launchArguments += ["-reader.koboSync", "NO"]
        app.launch()
        app.openLibraryList(account)
        app.searchLibrary("Gettysburg")
        let row = app.elements("library.book").matching(NSPredicate(format: "label BEGINSWITH %@", "The Gettysburg Address")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the PDF-only book")
        row.tap()
        let read = app.buttons["detail.read"]
        XCTAssertTrue(read.waitForExistence(timeout: 20), "Read button")
        read.tap()
        XCTAssertTrue(app.element("reader.content").waitForExistence(timeout: 60), "reader open")
        let debug = app.element("reader.debug")
        XCTAssertTrue(debug.waitForExistence(timeout: 10), "reader debug state")
        // A position is recorded (no Kobo span in a PDF), and with sync off it stays unsent.
        waitUntil(debug, "label BEGINSWITH %@", "span=-|", timeout: 15)
        waitUntil(debug, "NOT (label CONTAINS %@)", "percent=-1", timeout: 15)
        app.buttons["reader.close"].tap()
        let downloaded = app.element("detail.downloaded")
        XCTAssertTrue(downloaded.waitForExistence(timeout: 10), "downloaded row")
        XCTAssertTrue(downloaded.label.contains("PDF") || app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "PDF")).count > 0,
                      "the PDF edition is on the device")
        app.buttons["detail.removeDownload"].tap()
        XCTAssertTrue(read.waitForExistence(timeout: 5))
    }

    @MainActor
    private func openEmma() {
        app.searchLibrary("Emma")
        let row = app.elements("library.book").matching(NSPredicate(format: "label BEGINSWITH %@", "Emma")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "Emma in the library")
        row.tap()
        XCTAssertTrue(app.element("detail.list").waitForExistence(timeout: 10), "Emma's detail")
    }

    /// With a position left from an earlier run that was never sent, the reader offers the Kobo's
    /// position instead of moving: take it.
    @MainActor
    private func acceptKoboOfferIfShown() {
        let action = app.buttons["reader.banner.action"]
        if action.waitForExistence(timeout: 4), action.label == "Go There" { action.tap() }
    }
}

/// What a Kobo does: reads and writes one book's reading state with its token.
@MainActor
struct KoboStateClient {
    let server: String
    let token: String

    struct State: Sendable {
        var bookmark: [String: String]
        var source: String?
        var span: String?
        var percent: Double?
        var chapterPercent: Double?
        var status: String
    }

    func uuid(ofTitle title: String, account: TestServerAccount) async throws -> String {
        var request = URLRequest(url: URL(string: "\(server)/opds/search/\(title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title)")!)
        let basic = Data("\(account.username):\(account.password)".utf8).base64EncodedString()
        request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        request.httpShouldHandleCookies = false
        let (data, _) = try await URLSession.shared.data(for: request)
        let xml = String(decoding: data, as: UTF8.self)
        let entries = xml.components(separatedBy: "<entry>").dropFirst()
        for entry in entries where entry.contains("<title>\(title)</title>") {
            if let range = entry.range(of: #"urn:uuid:[0-9a-f-]{36}"#, options: .regularExpression) {
                return String(entry[range].dropFirst("urn:uuid:".count))
            }
        }
        throw NSError(domain: "KoboStateClient", code: 1, userInfo: [NSLocalizedDescriptionKey: "no \(title) in OPDS search"])
    }

    func state(uuid: String) async throws -> State? {
        var request = URLRequest(url: URL(string: "\(server)/kobo/\(token)/v1/library/\(uuid)/state")!)
        request.httpShouldHandleCookies = false
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]], let object = list.first else { return nil }
        let bookmark = object["CurrentBookmark"] as? [String: Any] ?? [:]
        let location = bookmark["Location"] as? [String: Any]
        return State(
            bookmark: bookmark.mapValues { "\($0)" },
            source: location?["Source"] as? String,
            span: location?["Value"] as? String,
            percent: (bookmark["ProgressPercent"] as? NSNumber)?.doubleValue,
            chapterPercent: (bookmark["ContentSourceProgressPercent"] as? NSNumber)?.doubleValue,
            status: (object["StatusInfo"] as? [String: Any])?["Status"] as? String ?? "ReadyToRead"
        )
    }

    func put(uuid: String, source: String?, span: String?, percent: Double?, chapterPercent: Double?, status: String) async throws {
        var bookmark: [String: Any] = ["ProgressPercent": percent ?? 0, "ContentSourceProgressPercent": chapterPercent ?? 0]
        if let source, let span { bookmark["Location"] = ["Value": span, "Type": "KoboSpan", "Source": source] }
        let body: [String: Any] = ["ReadingStates": [[
            "EntitlementId": uuid, "CurrentBookmark": bookmark, "Statistics": [String: Any](),
            "StatusInfo": ["Status": status == "ReadyToRead" ? "Reading" : status],
        ]]]
        var request = URLRequest(url: URL(string: "\(server)/kobo/\(token)/v1/library/\(uuid)/state")!)
        request.httpMethod = "PUT"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw NSError(domain: "KoboStateClient", code: 2, userInfo: [NSLocalizedDescriptionKey: "PUT state failed"])
        }
    }

    /// Polls the server until `condition` holds (the app sends positions in the background).
    func waitForState(uuid: String, timeout: TimeInterval = 20, _ condition: (State) -> Bool) async throws -> State {
        let deadline = Date().addingTimeInterval(timeout)
        var last: State?
        while Date() < deadline {
            if let state = try await state(uuid: uuid) {
                last = state
                if condition(state) { return state }
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw NSError(domain: "KoboStateClient", code: 3, userInfo: [
            NSLocalizedDescriptionKey: "server state did not change as expected; last: \(String(describing: last))",
        ])
    }
}
