import XCTest

/// Shelfmark (Shelfmark builds only). Two parts:
///
/// - Connection setup and metadata search against the local Shelfmark test server
///   (`COLOPHON_UITEST_SHELFMARK_URL` / `_API_KEY` from `.env.test`). The connection is removed
///   again at the end, so the Keychain is left as it was found.
/// - Releases → confirm → queue → completion → "Open Book" against the app's DEBUG stub server
///   (`COLOPHON_UITEST_SHELFMARK=1`): Shelfmark v1.8.0 has no legal release source to download
///   from, so the queue is canned. The hand-off is real: a quick sync against the CWA test server
///   and a match of Frankenstein, which is in the test library.
final class ShelfmarkTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private var shelfmarkServer: (url: String, key: String)? {
        let environment = ProcessInfo.processInfo.environment
        guard let url = environment["COLOPHON_UITEST_SHELFMARK_URL"], !url.isEmpty,
              let key = environment["COLOPHON_UITEST_SHELFMARK_API_KEY"], !key.isEmpty else { return nil }
        return (url, key)
    }

    /// Scrolls Settings until `element` is on screen.
    @MainActor
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<10 where !(element.exists && element.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable, "\(element) on screen", file: file, line: line)
    }

    /// Taps a tab once it can be hit (not while a push or pop is animating).
    @MainActor
    private func tapTab(_ name: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let tab = app.tabBars.buttons[name]
        waitUntil(tab, "hittable == true", timeout: 10, "tab \(name)", file: file, line: line)
        tab.tap()
    }

    @MainActor
    private func openSettings(_ app: XCUIApplication) {
        tapTab("Settings", in: app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), "Settings")
    }

    /// Removes a Shelfmark connection a failed earlier run left in the Keychain.
    @MainActor
    private func removeConnection(_ app: XCUIApplication) {
        let remove = app.buttons["settings.shelfmark.remove"]
        let connect = app.element("settings.shelfmark.connect")
        for _ in 0..<12 where !(remove.exists && remove.isHittable) && !(connect.exists && connect.isHittable) {
            app.swipeUp()
        }
        guard remove.exists else {
            XCTAssertTrue(connect.exists, "Shelfmark section in Settings")
            return
        }
        remove.tap()
        let confirm = app.buttons["settings.shelfmark.confirmRemove"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "confirmation")
        confirm.tap()
        XCTAssertTrue(app.element("settings.shelfmark.connect").waitForExistence(timeout: 10), "connection removed")
    }

    /// The Save button after a check: the result is at the bottom of a long form, which creates
    /// rows lazily, so scroll until it exists (or the check fails).
    @MainActor
    private func waitForSave(_ app: XCUIApplication, timeout: TimeInterval = 60) -> XCUIElement {
        let save = app.buttons["shelfmark.connection.save"]
        let error = app.element("shelfmark.connection.error")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if save.exists && save.isHittable { return save }
            if error.exists { break }
            if app.element("shelfmark.user").exists || save.exists { app.swipeUp() } else { sleep(1) }
        }
        return save
    }

    @MainActor
    func testConnectionSetupAndSearchMarksLibraryBooks() throws {
        guard let account = TestServerAccount.fromEnvironment, let server = shelfmarkServer else {
            throw XCTSkip("Run through scripts/test-ui.sh with the Shelfmark test server in .env.test.")
        }
        let app = XCUIApplication()
        app.launch()
        app.openLibraryList(account)
        openSettings(app)
        removeConnection(app)

        XCTContext.runActivity(named: "Without a connection there is no Shelfmark UI") { _ in
            tapTab("Wishlist", in: app)
            XCTAssertTrue(app.element("wishlist.scan").waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["wishlist.shelfmark"].exists, "no Shelfmark button on the wishlist")
            openSettings(app)
        }

        XCTContext.runActivity(named: "Connect with the API key") { _ in
            let connect = app.element("settings.shelfmark.connect")
            scrollTo(connect, in: app)
            connect.tap()
            let url = app.textFields["shelfmark.connection.url"]
            // A tap that lands while the list is still scrolling only stops the scroll.
            if !url.waitForExistence(timeout: 3), connect.exists { connect.tap() }
            XCTAssertTrue(url.waitForExistence(timeout: 10), "connection screen")
            url.tap()
            url.typeText(server.url + "\n")
            // The server signs in with CWA accounts, so the screen preselects the library sign-in
            // once it has asked the server; this test is about the key, so choose it.
            XCTAssertTrue(app.element("shelfmark.connection.advice").waitForExistence(timeout: 15), "advice")
            app.buttons["shelfmark.connection.method"].tap()
            let apiKeyOption = app.buttons["API Key"].firstMatch
            XCTAssertTrue(apiKeyOption.waitForExistence(timeout: 5), "method menu")
            apiKeyOption.tap()
            XCTAssertTrue(app.element("shelfmark.connection.keyWarning").waitForExistence(timeout: 5))
            XCTAssertTrue(app.element("shelfmark.connection.keyWarning").label.contains("full admin access"))
            let key = app.secureTextFields["shelfmark.connection.apiKey"]
            key.tap()
            key.typeText(server.key + "\n")
            app.buttons["shelfmark.connection.check"].tap()
            let save = waitForSave(app)
            if !save.exists {
                let error = app.element("shelfmark.connection.error")
                XCTFail("Validation failed: \(error.exists ? error.label : "no error shown")")
            }
            XCTAssertTrue(app.element("shelfmark.version").label.contains("v1.8.0"), app.element("shelfmark.version").label)
            XCTAssertTrue(app.element("shelfmark.user").exists)
            XCTAssertTrue(app.element("shelfmark.abilities").exists)
            save.tap()
            XCTAssertTrue(app.element("settings.shelfmark.server").waitForExistence(timeout: 10), "saved")
            XCTAssertTrue(url.waitForNonExistence(timeout: 10), "back in Settings")
            // iOS offers to save the API key (a secure field) as a password.
            let notNow = app.buttons["Not Now"]
            if notNow.waitForExistence(timeout: 3) { notNow.tap() }
            app.dismissSavePasswordPromptIfShown()
        }

        XCTContext.runActivity(named: "Search; library books are marked In Library") { _ in
            tapTab("Wishlist", in: app)
            let open = app.buttons["wishlist.shelfmark"]
            XCTAssertTrue(open.waitForExistence(timeout: 10), "Shelfmark button on the wishlist")
            open.tap()
            let field = app.searchFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10), "Shelfmark search")
            field.tap()
            field.typeText("Pride and Prejudice Jane Austen\n")
            let first = app.elements("shelfmark.result").firstMatch
            XCTAssertTrue(first.waitForExistence(timeout: 60), "results from the metadata provider")
            let marked = app.elements("shelfmark.result").matching(NSPredicate(format: "label CONTAINS %@", "In your library")).firstMatch
            XCTAssertTrue(marked.waitForExistence(timeout: 10), "Pride and Prejudice is marked In Library")
            XCTAssertTrue(marked.label.hasPrefix("Pride and Prejudice"), marked.label)

            marked.tap()
            XCTAssertTrue(app.element("shelfmark.book.title").waitForExistence(timeout: 10), "book page")
            XCTAssertTrue(app.element("shelfmark.book.openLibraryBook").exists, "link to the library book")
            // No release source is enabled on the test server: nothing to download from.
            XCTAssertTrue(app.element("shelfmark.book.unavailable").waitForExistence(timeout: 5))
        }

        XCTContext.runActivity(named: "Removing the connection removes the Shelfmark UI") { _ in
            openSettings(app)
            // The Settings tab may still show the pushed Shelfmark screens from Settings; pop to root.
            tapTab("Settings", in: app)
            removeConnection(app)
            tapTab("Wishlist", in: app)
            XCTAssertTrue(app.buttons["wishlist.shelfmark"].waitForNonExistence(timeout: 10), "Shelfmark button gone")
        }
    }

    /// Phase 7: the test server signs in with CWA accounts (AUTH_METHOD=cwa), as the owner's does.
    /// The connection screen learns that from `/api/auth/check` and offers the library sign-in,
    /// so nothing is typed but the address. The connection is removed again at the end.
    @MainActor
    func testLibrarySignInConnectsWithoutRetypingCredentials() throws {
        guard let account = TestServerAccount.fromEnvironment, let server = shelfmarkServer else {
            throw XCTSkip("Run through scripts/test-ui.sh with the Shelfmark test server in .env.test.")
        }
        let app = XCUIApplication()
        app.launch()
        app.openLibraryList(account)
        openSettings(app)
        removeConnection(app)

        XCTContext.runActivity(named: "Type the address; the library sign-in is offered and chosen") { _ in
            let connect = app.element("settings.shelfmark.connect")
            scrollTo(connect, in: app)
            connect.tap()
            let url = app.textFields["shelfmark.connection.url"]
            if !url.waitForExistence(timeout: 3), connect.exists { connect.tap() }
            XCTAssertTrue(url.waitForExistence(timeout: 10), "connection screen")
            url.tap()
            url.typeText(server.url + "\n")
            let advice = app.element("shelfmark.connection.advice")
            XCTAssertTrue(advice.waitForExistence(timeout: 15), "advice after /api/auth/check")
            XCTAssertTrue(advice.label.contains("Calibre-Web account"), advice.label)
            let libraryAccount = app.element("shelfmark.connection.libraryAccount")
            XCTAssertTrue(libraryAccount.waitForExistence(timeout: 5), "My Library Sign-In is preselected")
            XCTAssertTrue(libraryAccount.label.contains(account.username), libraryAccount.label)
            XCTAssertFalse(app.secureTextFields["shelfmark.connection.password"].exists, "no password to type")
        }

        XCTContext.runActivity(named: "Check and save; signed in as the library account") { _ in
            app.buttons["shelfmark.connection.check"].tap()
            let save = waitForSave(app)
            if !save.exists {
                let shot = XCTAttachment(screenshot: app.screenshot())
                shot.name = "library-sign-in-validation"
                shot.lifetime = .keepAlways
                add(shot)
                let error = app.element("shelfmark.connection.error")
                XCTFail("Validation failed: \(error.exists ? error.label : "no error shown")")
            }
            XCTAssertTrue(app.element("shelfmark.user").label.contains(account.username), app.element("shelfmark.user").label)
            XCTAssertTrue(app.element("shelfmark.librarySignIn").exists)
            save.tap()
            XCTAssertTrue(app.element("settings.shelfmark.server").waitForExistence(timeout: 10), "saved")
            let note = app.element("shelfmark.librarySignIn")
            for _ in 0..<8 where !note.exists { app.swipeUp() }
            XCTAssertTrue(note.waitForExistence(timeout: 10), "Settings says how it signs in")
        }

        XCTContext.runActivity(named: "Clean up") { _ in
            removeConnection(app)
        }
    }

    @MainActor
    func testReleaseQueueCompletionOpensTheBook() throws {
        guard let account = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }
        let app = XCUIApplication()
        app.launchEnvironment["COLOPHON_UITEST_SHELFMARK"] = "1"
        app.launch()
        app.openLibraryList(account)

        XCTContext.runActivity(named: "Search the stub server; Frankenstein is In Library") { _ in
            tapTab("Wishlist", in: app)
            let open = app.buttons["wishlist.shelfmark"]
            XCTAssertTrue(open.waitForExistence(timeout: 10))
            open.tap()
            let field = app.searchFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            field.tap()
            field.typeText("frankenstein\n")
            let result = app.elements("shelfmark.result").firstMatch
            XCTAssertTrue(result.waitForExistence(timeout: 20))
            XCTAssertTrue(result.label.contains("In your library"), result.label)
            result.tap()
        }

        XCTContext.runActivity(named: "Releases are grouped by format, EPUB first") { _ in
            let find = app.buttons["shelfmark.book.findReleases"]
            XCTAssertTrue(find.waitForExistence(timeout: 10))
            find.tap()
            let epub = app.element("shelfmark.releases.group.epub")
            XCTAssertTrue(epub.waitForExistence(timeout: 20), "EPUB group")
            XCTAssertTrue(epub.label.hasPrefix("EPUB"), epub.label)
            let mobi = app.element("shelfmark.releases.group.mobi")
            XCTAssertTrue(mobi.exists)
            XCTAssertLessThan(epub.frame.minY, mobi.frame.minY, "EPUB before MOBI")
        }

        XCTContext.runActivity(named: "Confirm and queue") { _ in
            app.buttons["shelfmark.release"].firstMatch.tap()
            let go = app.buttons["shelfmark.confirm.go"]
            XCTAssertTrue(go.waitForExistence(timeout: 10), "confirmation sheet")
            XCTAssertEqual(go.label, "Download")
            go.tap()
            XCTAssertTrue(app.element("shelfmark.releases.outcome").waitForExistence(timeout: 10), "queued")
        }

        XCTContext.runActivity(named: "Completion is handed off to the library") { _ in
            let openBook = app.buttons["shelfmark.notice.openBook"]
            XCTAssertTrue(openBook.waitForExistence(timeout: 90), "the book is found in the library after a sync")
            XCTAssertTrue(app.element("shelfmark.notice.text").label.contains("is in your library"))
            openBook.tap()
            let title = app.element("detail.title")
            XCTAssertTrue(title.waitForExistence(timeout: 10), "book detail")
            XCTAssertTrue(title.label.hasPrefix("Frankenstein"), title.label)
        }
    }
}
