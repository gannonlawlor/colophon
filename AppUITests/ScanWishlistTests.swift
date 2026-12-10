import XCTest

/// ISBN scan → wishlist (Settings → Wishlist) with a simulated scan (`COLOPHON_UITEST_SCAN`; the simulator has no
/// camera) and stubbed metadata providers (`COLOPHON_UITEST_METADATA`). Rejects a mistyped ISBN,
/// adds the scanned book, finds it with the wishlist search, then removes it. The wishlist is
/// local; nothing is written to the server.
final class ScanWishlistTests: XCTestCase {
    private let isbn = "9780000000002"
    private let title = "Colophon UI Test Wanted Book"

    override func setUp() {
        continueAfterFailure = false
    }

    private var stubResults: String {
        let records: [[String: Any]] = [
            [
                "id": "uitest-wish", "title": title, "authors": ["Test Author"], "publisher": "Colophon Test Press",
                "publishedDate": "2021-03-04", "identifiers": ["isbn": isbn], "tags": [], "languages": [],
                "source": ["id": "ibdb", "description": "IBDB"],
            ],
        ]
        let data = try! JSONSerialization.data(withJSONObject: records)
        return String(decoding: data, as: UTF8.self)
    }

    @MainActor
    func testScanLooksUpAndAddsToWishlist() throws {
        guard let account = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }
        let app = XCUIApplication()
        app.launchEnvironment["COLOPHON_UITEST_SCAN"] = isbn
        app.launchEnvironment["COLOPHON_UITEST_METADATA"] = stubResults
        app.launch()
        app.openLibraryList(account)

        XCTAssertFalse(app.tabBars.buttons["Wishlist"].exists, "the Wishlist is not a tab")
        app.tabBars.buttons["Settings"].tap()
        let wishlist = app.element("settings.wishlist")
        XCTAssertTrue(wishlist.waitForExistence(timeout: 10), "Wishlist under Settings")
        wishlist.tap()
        XCTAssertTrue(app.element("wishlist.scan").waitForExistence(timeout: 10), "wishlist")
        removeLeftover(app)

        XCTContext.runActivity(named: "A mistyped ISBN is refused") { _ in
            app.element("wishlist.scan").tap()
            let field = app.textFields["scan.manualField"]
            XCTAssertTrue(field.waitForExistence(timeout: 10), "scan sheet")
            field.tap()
            field.typeText("978-0-00-000000-3")
            app.buttons["scan.lookUp"].tap()
            let problem = app.element("scan.problem")
            XCTAssertTrue(problem.waitForExistence(timeout: 5))
            XCTAssertTrue(problem.label.contains("check digit"), problem.label)
        }

        XCTContext.runActivity(named: "A scan is looked up and added") { _ in
            app.buttons["scan.simulate"].tap()
            let result = app.element("scan.resultTitle")
            XCTAssertTrue(result.waitForExistence(timeout: 30), "provider result")
            // The card reads as one element: title, authors, publisher · year, provider.
            XCTAssertTrue(result.label.hasPrefix(title), result.label)
            XCTAssertTrue(result.label.contains("2021"), result.label)
            XCTAssertEqual(app.textFields["scan.title"].value as? String, title)
            let add = app.buttons["scan.addToWishlist"]
            if !add.isHittable { app.swipeUp() }
            add.tap()
            XCTAssertTrue(app.element("scan.added").waitForExistence(timeout: 5), "added")
            app.buttons["scan.done"].tap()
        }

        XCTContext.runActivity(named: "It is on the wishlist and can be found and removed") { _ in
            let row = app.elements("wishlist.row").matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), "wishlist row")
            app.searchFields.firstMatch.tap()
            app.searchFields.firstMatch.typeText("0000000002")
            XCTAssertTrue(row.waitForExistence(timeout: 5), "found by ISBN")
            row.swipeLeft()
            app.buttons["Remove"].firstMatch.tap()
            XCTAssertTrue(row.waitForNonExistence(timeout: 5), "removed")
        }
    }

    /// An interrupted earlier run may have left the test book on the wishlist.
    @MainActor
    private func removeLeftover(_ app: XCUIApplication) {
        let row = app.elements("wishlist.row").matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        if row.waitForExistence(timeout: 2) {
            row.swipeLeft()
            app.buttons["Remove"].firstMatch.tap()
            XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        }
    }
}
