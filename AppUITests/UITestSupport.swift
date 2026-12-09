import XCTest

/// The test server and editor account, passed in by `scripts/test-ui.sh` from the untracked
/// `.env.test`. `nil` when the tests run some other way (they skip).
struct TestServerAccount {
    let url: String
    let username: String
    let password: String

    static var fromEnvironment: TestServerAccount? {
        let environment = ProcessInfo.processInfo.environment
        guard let url = environment["COLOPHON_UITEST_URL"], !url.isEmpty,
              let username = environment["COLOPHON_UITEST_USER"],
              let password = environment["COLOPHON_UITEST_PASSWORD"]
        else { return nil }
        return TestServerAccount(url: url, username: username, password: password)
    }
}

extension XCUIApplication {
    /// The first element with this accessibility identifier, of any type.
    func element(_ identifier: String) -> XCUIElement {
        descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func elements(_ identifier: String) -> XCUIElementQuery {
        descendants(matching: .any).matching(identifier: identifier)
    }

    /// Fills the connection form and continues to the library. Costs one login on the server.
    @MainActor
    func signIn(_ account: TestServerAccount, file: StaticString = #filePath, line: UInt = #line) {
        let server = textFields["connection.serverURL"]
        XCTAssertTrue(server.waitForExistence(timeout: 20), "connection screen", file: file, line: line)
        server.tap()
        server.typeText(account.url)

        let user = textFields["connection.username"]
        user.tap()
        user.typeText(account.username)

        let secret = secureTextFields["connection.password"]
        secret.tap()
        secret.typeText(account.password)

        buttons["connection.connect"].tap()

        let continueButton = buttons["connection.continue"]
        if !continueButton.waitForExistence(timeout: 60) {
            let error = staticTexts["connection.error"]
            XCTFail("Validation did not succeed: \(error.exists ? error.label : "no error shown")", file: file, line: line)
        }
        XCTAssertTrue(staticTexts["connection.version"].exists, file: file, line: line)
        continueButton.tap()
        dismissSavePasswordPromptIfShown()
    }

    /// iOS may offer to save the password once the login form disappears.
    @MainActor
    func dismissSavePasswordPromptIfShown() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let notNow = springboard.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 3) {
            notNow.tap()
        }
    }
}

extension XCTestCase {
    /// Waits (without sleeping) until `predicate` holds for `element`.
    @MainActor
    func waitUntil(_ element: Any, _ format: String, _ arguments: CVarArg..., timeout: TimeInterval = 20,
                   _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        let predicate = NSPredicate(format: format, argumentArray: arguments)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        let result = XCTWaiter().wait(for: [expectation], timeout: timeout)
        if result != .completed {
            XCTFail("Timed out waiting for \(format) \(arguments) \(message)", file: file, line: line)
        }
    }

    /// The labels of the matched elements, in on-screen order.
    @MainActor
    func labels(of query: XCUIElementQuery) -> [String] {
        query.allElementsBoundByIndex.map(\.label)
    }
}
