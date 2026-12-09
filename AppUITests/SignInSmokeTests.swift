import XCTest

/// Smoke test against the live local test server: sign in, wait for the first sync, check the
/// book count. The server URL and the editor account come from the test runner's environment
/// (`scripts/test-ui.sh` reads them from the untracked `.env.test`); without them the test is skipped.
/// Each run logs in once (the app's own login guard allows two per minute).
final class SignInSmokeTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testSignInSyncsAndShowsBookCount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let url = environment["COLOPHON_UITEST_URL"], !url.isEmpty,
              let username = environment["COLOPHON_UITEST_USER"],
              let password = environment["COLOPHON_UITEST_PASSWORD"]
        else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }

        let app = XCUIApplication()
        app.launchEnvironment["COLOPHON_UITEST_RESET"] = "1"
        app.launch()

        let server = app.textFields["connection.serverURL"]
        XCTAssertTrue(server.waitForExistence(timeout: 20), "connection screen")
        server.tap()
        server.typeText(url)

        let user = app.textFields["connection.username"]
        user.tap()
        user.typeText(username)

        let secret = app.secureTextFields["connection.password"]
        secret.tap()
        secret.typeText(password)

        app.buttons["connection.connect"].tap()

        let continueButton = app.buttons["connection.continue"]
        if !continueButton.waitForExistence(timeout: 60) {
            let error = app.staticTexts["connection.error"]
            XCTFail("Validation did not succeed: \(error.exists ? error.label : "no error shown")")
        }
        XCTAssertTrue(app.staticTexts["connection.version"].exists)
        continueButton.tap()

        dismissSavePasswordPromptIfShown()

        let count = app.staticTexts["library.bookCount"]
        XCTAssertTrue(count.waitForExistence(timeout: 120), "library screen after the first sync")
        let positive = NSPredicate(format: "label MATCHES %@", "^[1-9][0-9]* books?$")
        let shown = expectation(for: positive, evaluatedWith: count)
        wait(for: [shown], timeout: 60)
    }

    /// iOS may offer to save the password once the login form disappears.
    @MainActor
    private func dismissSavePasswordPromptIfShown() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let notNow = springboard.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 3) {
            notNow.tap()
        }
    }
}
