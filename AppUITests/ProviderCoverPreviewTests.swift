import XCTest

/// Settings → Privacy → "Load Cover Previews from Providers" (off by default) on the synthetic
/// library, with stubbed provider results whose cover lives on a loopback HTTP server standing in
/// for the provider's image host. Nothing may reach that host until the user taps Load Preview.
/// Needs no CWA server.
final class ProviderCoverPreviewTests: XCTestCase {
    private let isbn = "9780000000002"
    private let title = "Colophon Preview Test Book"
    private var server: LoopbackHTTPServer!

    override func setUpWithError() throws {
        continueAfterFailure = false
        server = try LoopbackHTTPServer()
        XCTAssertNotEqual(server.port, 0, "loopback server")
    }

    private var stubResults: String {
        let records: [[String: Any]] = [[
            "id": "preview-test", "title": title, "authors": ["Test Author"], "publisher": "Colophon Test Press",
            "publishedDate": "2021-03-04", "identifiers": ["isbn": isbn], "tags": [], "languages": [],
            "cover": server.url("/covers/preview-test.png"),
            "source": ["id": "ibdb", "description": "IBDB"],
        ]]
        return String(decoding: try! JSONSerialization.data(withJSONObject: records), as: UTF8.self)
    }

    @MainActor func testPreviewsAreOffAndLoadOnlyWhenAskedLight() { run(scheme: "light") }
    @MainActor func testPreviewsAreOffAndLoadOnlyWhenAskedDark() { run(scheme: "dark") }

    @MainActor
    private func run(scheme: String) {
        let app = XCUIApplication()
        app.launchArguments += ["-ColophonSyntheticBooks", "30", "-ColophonColorScheme", scheme]
        app.launchEnvironment["COLOPHON_UITEST_METADATA"] = stubResults
        app.launch()
        XCTAssertTrue(app.element("library.resultCount").waitForExistence(timeout: 30), "synthetic library")
        app.tabBars.buttons["Settings"].tap()

        XCTContext.runActivity(named: "An ISBN result shows a placeholder and asks nothing of the host") { _ in
            let wishlist = app.element("settings.wishlist")
            XCTAssertTrue(wishlist.waitForExistence(timeout: 10), "Wishlist under Settings")
            wishlist.tap()
            XCTAssertTrue(app.element("wishlist.scan").waitForExistence(timeout: 10), "wishlist")
            app.element("wishlist.scan").tap()
            let field = app.textFields["scan.manualField"]
            XCTAssertTrue(field.waitForExistence(timeout: 10), "scan sheet")
            field.tap()
            field.typeText(isbn)
            app.buttons["scan.lookUp"].tap()
            XCTAssertTrue(app.element("scan.resultTitle").waitForExistence(timeout: 30), "provider result")
            XCTAssertTrue(app.buttons["provider.loadPreview"].waitForExistence(timeout: 5), "Load Preview offered")
            sleep(2)
            XCTAssertEqual(server.requests, [], "nothing was requested from the provider's host")
            saveScreenshot(app, "isbn-result-placeholder-\(scheme)")
        }

        XCTContext.runActivity(named: "The wishlist shows the generated cover") { _ in
            let add = app.buttons["scan.addToWishlist"]
            if !add.isHittable { app.swipeUp() }
            add.tap()
            XCTAssertTrue(app.element("scan.added").waitForExistence(timeout: 5), "added")
            app.buttons["scan.done"].tap()
            let row = app.elements("wishlist.row").matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), "wishlist row")
            sleep(2)
            XCTAssertEqual(server.requests, [], "the wishlist row asked nothing of the provider's host")
            saveScreenshot(app, "wishlist-placeholder-\(scheme)")
            row.tap()
        }

        XCTContext.runActivity(named: "Load Preview loads that one cover") { _ in
            let load = app.buttons["provider.loadPreview"]
            XCTAssertTrue(load.waitForExistence(timeout: 10), "Load Preview on the wishlist item")
            sleep(1)
            XCTAssertEqual(server.requests, [])
            saveScreenshot(app, "wishlist-item-placeholder-\(scheme)")
            load.tap()
            let deadline = Date().addingTimeInterval(10)
            while server.requests.isEmpty, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
            XCTAssertEqual(server.paths, ["/covers/preview-test.png"], "exactly the one cover, once")
            XCTAssertTrue(load.waitForNonExistence(timeout: 5), "the image replaced the placeholder")
            saveScreenshot(app, "wishlist-item-loaded-\(scheme)")
        }
        XCTContext.runActivity(named: "The switch is in Settings → Privacy and off") { _ in
            // Tapping the selected tab returns to its first screen.
            app.tabBars.buttons["Settings"].tap()
            app.tabBars.buttons["Settings"].tap()
            XCTAssertTrue(app.element("settings.wishlist").waitForExistence(timeout: 10), "back in Settings")
            let toggle = app.switches["settings.privacy.providerCovers"]
            for _ in 0..<10 where !(toggle.exists && toggle.isHittable) { app.swipeUp() }
            XCTAssertTrue(toggle.isHittable, "the privacy switch")
            XCTAssertEqual(toggle.value as? String, "0", "off by default")
            saveScreenshot(app, "privacy-setting-\(scheme)")
        }

        // Nothing to clean up: the synthetic library starts from a fresh temporary database.
    }
}

extension XCTestCase {
    /// Attaches a screenshot and, when `COLOPHON_SCREENSHOT_DIR` is set (pass it to xcodebuild as
    /// `TEST_RUNNER_COLOPHON_SCREENSHOT_DIR`), also writes it there with a timestamp.
    @MainActor
    func saveScreenshot(_ app: XCUIApplication, _ name: String) {
        let shot = app.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let directory = ProcessInfo.processInfo.environment["COLOPHON_SCREENSHOT_DIR"], !directory.isEmpty else { return }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let url = URL(fileURLWithPath: directory).appendingPathComponent("\(name)-\(formatter.string(from: Date())).png")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: url)
    }
}
