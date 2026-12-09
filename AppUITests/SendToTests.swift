import XCTest

/// Send To against the live local test server: the destinations for one book and for a large
/// selection, with the reasons shown for those that cannot be used. The test server has no SMTP
/// settings and no Kobo sync, so the e-reader send is refused (nothing is queued or e-mailed)
/// and Kobo is hidden. Nothing in the library changes.
final class SendToTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testSendToOptionsAndDisabledReasons() throws {
        guard let account = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }
        app = XCUIApplication()
        app.launch()
        app.openLibraryList(account)

        XCTContext.runActivity(named: "One book from its context menu") { _ in
            app.searchLibrary("Pride and Prejudice")
            waitUntil(app.element("library.resultCount"), "label == %@", "1 book")
            app.elements("library.book").firstMatch.press(forDuration: 1.0)
            let sendTo = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "row.sendTo", "Send To…")).firstMatch
            XCTAssertTrue(sendTo.waitForExistence(timeout: 5), "Send To in the context menu")
            sendTo.tap()
        }

        let share = app.buttons["send.share"]
        let ereader = app.buttons["send.ereader"]
        XCTContext.runActivity(named: "Destinations") { _ in
            XCTAssertTrue(share.waitForExistence(timeout: 10), "share destination")
            waitUntil(share, "label CONTAINS %@", "EPUB", timeout: 20)
            waitUntil(share, "isEnabled == true")
            waitUntil(ereader, "label CONTAINS %@", "example.invalid", timeout: 20)
            XCTAssertFalse(app.element("send.kobo").exists, "Kobo is hidden: the server has no Kobo sync")
        }

        XCTContext.runActivity(named: "E-reader: the server refuses, and the reason is shown") { _ in
            waitUntil(ereader, "isEnabled == true")
            ereader.tap()
            let status = app.element("send.ereaderStatus")
            XCTAssertTrue(status.waitForExistence(timeout: 20), "send result")
            XCTAssertTrue(status.label.contains("SMTP"), status.label)
            waitUntil(ereader, "isEnabled == false")
            XCTAssertTrue(ereader.label.contains("SMTP"), ereader.label)
            XCTAssertTrue(app.buttons["send.recheck"].exists, "Check Again")
            let recent = app.elements("send.recent.row").firstMatch
            XCTAssertTrue(recent.waitForExistence(timeout: 5))
            XCTAssertTrue(recent.label.contains("Pride and Prejudice"), recent.label)
            XCTAssertTrue(recent.label.contains("Not sent"), recent.label)
        }

        XCTContext.runActivity(named: "Share: downloads the EPUB and opens the share sheet") { _ in
            share.tap()
            let sheet = app.otherElements["ActivityListView"]
            let close = app.buttons.matching(NSPredicate(format: "label == %@ OR identifier == %@", "Close", "Close")).firstMatch
            let appeared = XCTWaiter().wait(for: [
                XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: sheet),
            ], timeout: 30) == .completed || close.exists
            XCTAssertTrue(appeared, "share sheet")
            if close.exists { close.tap() } else { app.swipeDown(velocity: .fast) }
            waitUntil(share, "isHittable == true", timeout: 10)
            app.buttons["send.close"].tap()
            waitUntil(app.buttons["send.close"], "exists == false")
            app.searchLibrary("")
        }

        XCTContext.runActivity(named: "The whole library: too many to share, e-reader still refused") { _ in
            waitUntil(app.element("library.resultCount"), "label ENDSWITH %@", "books")
            app.buttons["library.select"].tap()
            let selectAll = app.buttons["bulk.selectAll"]
            XCTAssertTrue(selectAll.waitForExistence(timeout: 5), "selection bar")
            selectAll.tap()
            waitUntil(app.element("bulk.count"), "label ENDSWITH %@", "books selected")
            app.buttons["bulk.actions"].tap()
            let item = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label BEGINSWITH %@", "bulk.sendTo", "Send To")).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5))
            item.tap()
            XCTAssertTrue(share.waitForExistence(timeout: 10))
            waitUntil(share, "label CONTAINS %@", "up to 10 books")
            XCTAssertFalse(share.isEnabled)
            waitUntil(ereader, "label CONTAINS %@", "SMTP")
            XCTAssertFalse(ereader.isEnabled)
            app.buttons["send.close"].tap()
            waitUntil(app.buttons["send.close"], "exists == false")
            app.buttons["bulk.done"].tap()
        }
    }
}
