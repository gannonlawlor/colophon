import XCTest

/// Shelfmark (Shelfmark builds only), which the app shows as the Find Book tab. Three parts:
///
/// - Connection setup and metadata search against the local Shelfmark test server
///   (`COLOPHON_UITEST_SHELFMARK_URL` / `_API_KEY` from `.env.test`). The connection is removed
///   again at the end, so the Keychain is left as it was found.
/// - Releases → confirm → queue → completion → "Open Book" against the app's DEBUG stub server
///   (`COLOPHON_UITEST_SHELFMARK=1`): Shelfmark v1.8.0 has no legal release source to download
///   from, so the queue is canned. The hand-off is real: a quick sync against the CWA test server
///   and a match of Frankenstein, which is in the test library.
/// - The Find Book tab itself (stub server): a scan result's "Find in Shelfmark" lands on its
///   search, and with the tab switched off in Settings, Find Book is reached from Settings.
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

    /// Settings at its root: a second tap pops what an earlier step left pushed there.
    @MainActor
    private func openSettingsRoot(_ app: XCUIApplication) {
        tapTab("Settings", in: app)
        if !app.navigationBars["Settings"].waitForExistence(timeout: 3) { tapTab("Settings", in: app) }
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), "Settings")
    }

    /// Switches "Show Find Book Tab" in Settings (which must be showing) when it is not `on`.
    @MainActor
    private func setFindBookTab(_ on: Bool, in app: XCUIApplication) {
        let toggle = app.switches["settings.shelfmark.findBookTab"]
        scrollTo(toggle, in: app)
        let wanted = on ? "1" : "0"
        // A tap that lands while the list is still scrolling only stops the scroll: try again.
        for _ in 0..<3 where toggle.value as? String != wanted {
            // The control itself, at the trailing edge of the row (a tap on the title does nothing).
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            _ = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", wanted), object: toggle)], timeout: 3)
        }
        XCTAssertEqual(toggle.value as? String, wanted, "Find Book tab switch")
    }

    /// Opens the Find Book tab. An interrupted earlier run may have left the tab switched off
    /// (the setting outlives a run); then it is switched on again first.
    @MainActor
    private func openFindBook(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        if !app.tabBars.buttons["Find Book"].waitForExistence(timeout: 10) {
            openSettings(app)
            setFindBookTab(true, in: app)
        }
        tapTab("Find Book", in: app, file: file, line: line)
        XCTAssertTrue(app.navigationBars["Find Book"].waitForExistence(timeout: 10), "Find Book", file: file, line: line)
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
            XCTAssertFalse(app.tabBars.buttons["Find Book"].exists, "no Find Book tab")
            XCTAssertFalse(app.switches["settings.shelfmark.findBookTab"].exists, "and no switch for it")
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
            openFindBook(app)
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
            XCTAssertTrue(app.tabBars.buttons["Find Book"].waitForNonExistence(timeout: 10), "Find Book tab gone")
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
            openFindBook(app)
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

    /// The Find Book tab (stub server; simulated scan with a stubbed metadata provider). Nothing
    /// is added to the wishlist and nothing is written to a server.
    @MainActor
    func testFindBookTabTakesSearchesAndCanBeSwitchedOff() throws {
        guard let account = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }
        // Not the ISBN ScanWishlistTests adds: a leftover wishlist item would change the result screen.
        let isbn = "9780000000019"
        let wanted = "Colophon UI Test Find Book"
        let records: [[String: Any]] = [[
            "id": "uitest-find", "title": wanted, "authors": ["Test Author"], "publisher": "Colophon Test Press",
            "publishedDate": "2021-03-04", "identifiers": ["isbn": isbn], "tags": [], "languages": [],
            "source": ["id": "ibdb", "description": "IBDB"],
        ]]
        let app = XCUIApplication()
        app.launchEnvironment["COLOPHON_UITEST_SHELFMARK"] = "1"
        app.launchEnvironment["COLOPHON_UITEST_SCAN"] = isbn
        app.launchEnvironment["COLOPHON_UITEST_METADATA"] = String(decoding: try JSONSerialization.data(withJSONObject: records), as: UTF8.self)
        app.launch()
        app.openLibraryList(account)

        /// Settings → Wishlist → simulated scan → "Find in Shelfmark".
        func scanAndFind() {
            openSettingsRoot(app)
            let wishlist = app.element("settings.wishlist")
            XCTAssertTrue(wishlist.waitForExistence(timeout: 10), "Wishlist under Settings")
            wishlist.tap()
            let scan = app.element("wishlist.scan")
            XCTAssertTrue(scan.waitForExistence(timeout: 10), "wishlist")
            scan.tap()
            let simulate = app.buttons["scan.simulate"]
            XCTAssertTrue(simulate.waitForExistence(timeout: 10), "scan sheet")
            simulate.tap()
            XCTAssertTrue(app.element("scan.resultTitle").waitForExistence(timeout: 30), "provider result")
            let find = app.buttons["wishlist.finder.shelfmark"]
            for _ in 0..<5 where !(find.exists && find.isHittable) { app.swipeUp() }
            XCTAssertTrue(find.isHittable, "Find in Shelfmark on the scan result")
            find.tap()
        }

        /// The search ran with what was scanned (the stub knows no such book, so the ISBN gives
        /// way to the title and author).
        func expectWantedSearch(_ message: String) {
            XCTAssertTrue(app.navigationBars["Find Book"].waitForExistence(timeout: 10), message)
            let field = app.searchFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10), "search field")
            waitUntil(field, "value CONTAINS %@", wanted, timeout: 20, message)
        }

        XCTContext.runActivity(named: "The tab is there, with a book page open on it") { _ in
            openFindBook(app)
            let field = app.searchFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            field.tap()
            field.typeText("frankenstein\n")
            let result = app.elements("shelfmark.result").firstMatch
            XCTAssertTrue(result.waitForExistence(timeout: 20))
            result.tap()
            XCTAssertTrue(app.element("shelfmark.book.title").waitForExistence(timeout: 10), "book page")
        }

        XCTContext.runActivity(named: "A scanned book is looked for on the Find Book tab") { _ in
            scanAndFind()
            expectWantedSearch("the search replaces the book page on the Find Book tab")
            XCTAssertTrue(app.tabBars.buttons["Find Book"].isSelected, "Find Book tab selected")
            XCTAssertFalse(app.element("shelfmark.book.title").exists, "the earlier book page is gone")
        }

        XCTContext.runActivity(named: "Switched off, the tab goes and Find Book is under Settings") { _ in
            openSettingsRoot(app)
            setFindBookTab(false, in: app)
            XCTAssertTrue(app.tabBars.buttons["Find Book"].waitForNonExistence(timeout: 10), "tab gone")
            app.element("settings.shelfmark.open").tap()
            XCTAssertTrue(app.navigationBars["Find Book"].waitForExistence(timeout: 10), "Find Book from Settings")
            XCTAssertTrue(app.tabBars.buttons["Settings"].isSelected)
            app.navigationBars["Find Book"].buttons.firstMatch.tap()
        }

        XCTContext.runActivity(named: "Without the tab, a scanned book is looked for under Settings") { _ in
            scanAndFind()
            expectWantedSearch("Find Book pushed under Settings")
            XCTAssertTrue(app.tabBars.buttons["Settings"].isSelected)
        }

        XCTContext.runActivity(named: "Switched on again, the tab is back") { _ in
            openSettingsRoot(app)
            setFindBookTab(true, in: app)
            XCTAssertTrue(app.tabBars.buttons["Find Book"].waitForExistence(timeout: 10), "tab back")
        }
    }
}
