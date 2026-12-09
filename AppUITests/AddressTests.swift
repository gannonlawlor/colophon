import XCTest

/// Phase 7 B1/B2 against the local test server: an account stored by an earlier version
/// launches through the migration; a second address is added, tested, and used when the first
/// stops answering (127.0.0.1 and localhost are two addresses of the same server).
final class AddressTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func legacyJSON(_ account: TestServerAccount) throws -> String {
        let object: [String: Any] = ["serverURL": account.url, "username": account.username, "password": account.password,
                                     "customHeaders": [] as [Any]]
        return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    @MainActor
    private func openAddresses(_ app: XCUIApplication) {
        app.tabBars.buttons["Settings"].tap()
        let row = app.element("settings.addresses")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "address row in Settings")
        row.tap()
        XCTAssertTrue(app.navigationBars["Server Addresses"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func waitForLabel(_ element: XCUIElement, containing text: String, timeout: TimeInterval = 30) -> Bool {
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: element)],
                         timeout: timeout) == .completed
    }

    @MainActor
    func testAnAccountFromAnEarlierVersionLaunchesAndASecondAddressTakesOver() throws {
        guard let account = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }
        guard let primary = URLComponents(string: account.url), primary.host == "127.0.0.1", let port = primary.port else {
            throw XCTSkip("Needs the test server on 127.0.0.1.")
        }
        let app = XCUIApplication()
        app.launchEnvironment["COLOPHON_UITEST_RESET"] = "1"
        app.launchEnvironment["COLOPHON_UITEST_LEGACY_ACCOUNT"] = try legacyJSON(account)
        app.launch()

        // 1. Migration: no connection screen; the stored account opens the library.
        XCTAssertTrue(app.element("library.resultCount").waitForExistence(timeout: 120), "library without signing in")
        XCTAssertFalse(app.textFields["connection.serverURL"].exists)
        app.dismissEarlierJobReport()

        // 2. A second address: localhost, tested on the spot.
        openAddresses(app)
        XCTAssertTrue(app.element("address.row.0").exists)
        app.buttons["addresses.add"].tap()
        let url = app.textFields["address.url"]
        XCTAssertTrue(url.waitForExistence(timeout: 5))
        url.tap()
        url.typeText("http://localhost:\(port)")
        let label = app.textFields["address.label"]
        label.tap()
        label.typeText("Localhost")
        app.buttons["address.test"].tap()
        let signedIn = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Signed in as")).firstMatch
        XCTAssertTrue(signedIn.waitForExistence(timeout: 30), "the test signs in at the new address")
        XCTAssertTrue(app.staticTexts["Plain HTTP"].exists, "plain HTTP is pointed out")
        app.buttons["address.done"].tap()
        let second = app.element("address.row.1")
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        XCTAssertTrue(second.label.contains("Localhost"))

        // 3. The first address stops answering (a port nothing listens on): the second takes over.
        app.element("address.row.0").tap()
        let firstURL = app.textFields["address.url"]
        XCTAssertTrue(firstURL.waitForExistence(timeout: 5))
        app.replaceText(in: firstURL, with: "http://127.0.0.1:9")
        app.buttons["address.done"].tap()
        XCTAssertTrue(waitForLabel(app.element("address.row.1"), containing: "In use"), "localhost is in use")
        XCTAssertTrue(waitForLabel(app.element("address.row.0"), containing: "answer"), "the first address is marked")

        // Settings says the first address did not answer; the library still syncs.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(waitForLabel(app.element("settings.addresses"), containing: "the first address didn’t answer"))
        let syncNow = app.buttons["Sync Now"]
        for _ in 0..<6 where !(syncNow.exists && syncNow.isHittable) { app.swipeUp() }
        syncNow.tap()
        let status = app.element("settings.syncStatus")
        XCTAssertTrue(waitForLabel(status, containing: "Up to date", timeout: 90), "sync through localhost: \(status.label)")

        // 4. Restore: the first address answers again and is used again; localhost is removed.
        for _ in 0..<6 where !app.element("settings.addresses").isHittable { app.swipeDown() }
        app.element("settings.addresses").tap()
        XCTAssertTrue(app.navigationBars["Server Addresses"].waitForExistence(timeout: 5))
        app.element("address.row.0").tap()
        XCTAssertTrue(firstURL.waitForExistence(timeout: 5))
        app.replaceText(in: firstURL, with: account.url)
        app.buttons["address.done"].tap()
        XCTAssertTrue(waitForLabel(app.element("address.row.0"), containing: "In use"), "back on the first address")
        app.element("address.row.1").swipeLeft()
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.element("address.row.1").waitForNonExistence(timeout: 5))
    }
}
