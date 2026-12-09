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
        guard let account = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }

        let app = XCUIApplication()
        app.launchEnvironment["COLOPHON_UITEST_RESET"] = "1"
        app.launch()
        app.signIn(account)

        let count = app.staticTexts["library.resultCount"]
        XCTAssertTrue(count.waitForExistence(timeout: 120), "library screen after the first sync")
        let positive = NSPredicate(format: "label MATCHES %@", "^[1-9][0-9,]* books?$")
        let shown = expectation(for: positive, evaluatedWith: count)
        wait(for: [shown], timeout: 60)
    }
}
