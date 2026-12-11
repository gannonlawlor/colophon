import XCTest

/// The server administration panel is offered to the admin account and not to the editor.
/// Signs in twice (admin, then editor), so the app ends signed in as the editor the other tests
/// use. Read-only: the test opens the panel and its server tasks but starts nothing.
final class AdminPanelTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// iOS can offer to save a newly typed password several seconds after the form closes;
    /// the prompt swallows the next tap.
    @MainActor
    private func dismissLateSavePasswordPrompt() {
        let notNow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Not Now"]
        if notNow.waitForExistence(timeout: 8) { notNow.tap() }
    }

    /// A tap during the prompt's fade-out is lost; tap the tab again until Settings shows.
    @MainActor
    private func openSettings(_ app: XCUIApplication) {
        for _ in 0..<3 {
            app.tabBars.buttons["Settings"].tap()
            if app.navigationBars["Settings"].waitForExistence(timeout: 5) { return }
        }
        XCTFail("Settings did not open")
    }

    @MainActor
    func testAdminPanelPresentForAdminAbsentForEditor() throws {
        guard let editor = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and accounts.")
        }
        let environment = ProcessInfo.processInfo.environment
        guard let adminUser = environment["COLOPHON_UITEST_ADMIN_USER"], !adminUser.isEmpty,
              let adminPassword = environment["COLOPHON_UITEST_ADMIN_PASSWORD"]
        else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the admin account.")
        }
        let admin = TestServerAccount(url: editor.url, username: adminUser, password: adminPassword)

        let app = XCUIApplication()
        XCTContext.runActivity(named: "The admin sees Server Administration") { _ in
            app.launchEnvironment["COLOPHON_UITEST_RESET"] = "1"
            app.launch()
            app.signIn(admin)
            XCTAssertTrue(app.element("library.resultCount").waitForExistence(timeout: 120), "library")
            app.dismissEarlierJobReport()
            dismissLateSavePasswordPrompt()
            openSettings(app)
            let entry = app.element("settings.admin")
            // Settings gained the Editing section above it: the row may be below the fold, and the
            // list is lazy (rows exist only once scrolled to).
            XCTAssertTrue(app.staticTexts["Permissions"].waitForExistence(timeout: 20), "server info loaded")
            for _ in 0..<4 where !(entry.exists && entry.isHittable) { app.swipeUp() }
            XCTAssertTrue(entry.waitForExistence(timeout: 30), "admin entry in Settings")
            entry.tap()
            XCTAssertTrue(app.element("admin.view").waitForExistence(timeout: 10), "admin panel")
            let version = app.element("admin.version")
            XCTAssertTrue(version.waitForExistence(timeout: 20), "server version")
            let books = app.element("admin.serverBooks")
            XCTAssertTrue(books.waitForExistence(timeout: 20), "server book count")
            waitUntil(books, "label MATCHES %@", ".*[0-9].*", timeout: 20, "a counted library")

            app.element("admin.tasks").tap()
            XCTAssertTrue(app.navigationBars["Server Tasks"].waitForExistence(timeout: 10), "server tasks")
        }

        XCTContext.runActivity(named: "The editor does not") { _ in
            app.terminate()
            app.launchEnvironment["COLOPHON_UITEST_RESET"] = "1"
            app.launch()
            app.signIn(editor)
            XCTAssertTrue(app.element("library.resultCount").waitForExistence(timeout: 120), "library")
            app.dismissEarlierJobReport()
            dismissLateSavePasswordPrompt()
            openSettings(app)
            // The roles row appears once server info has loaded; the admin row would sit just
            // below the Library section (scrolled to: the list is lazy and Editing sits above it).
            XCTAssertTrue(app.staticTexts["Permissions"].waitForExistence(timeout: 20), "server info loaded")
            let uploads = app.element("settings.uploads")
            for _ in 0..<4 where !(uploads.exists && uploads.isHittable) { app.swipeUp() }
            XCTAssertTrue(uploads.waitForExistence(timeout: 5))
            XCTAssertFalse(app.element("settings.admin").waitForExistence(timeout: 5), "no admin entry for the editor")
        }
    }
}
