import XCTest

/// Send To against the live local test server: the destinations for one book and for a large
/// selection, with the reasons shown for those that cannot be used. The test server has no SMTP
/// settings, so the e-reader send is refused (nothing is queued or e-mailed). Kobo sync is on and
/// the editor syncs selected shelves (Phase 7 seed), so Kobo adds the book to "Kobo Reading";
/// the test takes it off again from the book's shelf picker.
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
            waitUntil(ereader, "label CONTAINS %@", "may not be set up to send e-mail", timeout: 20)
            let kobo = app.buttons["send.kobo"]
            XCTAssertTrue(kobo.waitForExistence(timeout: 20), "Kobo is offered: the server syncs selected shelves")
            waitUntil(kobo, "label CONTAINS %@", "Kobo Reading")
        }

        XCTContext.runActivity(named: "Kobo: adds the book to the Kobo shelf") { _ in
            app.buttons["send.kobo"].tap()
            let status = app.element("send.koboStatus")
            XCTAssertTrue(status.waitForExistence(timeout: 20), "Kobo result")
            XCTAssertTrue(status.label.contains("Added to “Kobo Reading”"), status.label)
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
            // With the Kobo row the list is taller: Recent Sends may start below the fold.
            for _ in 0..<4 where !recent.waitForExistence(timeout: 2) { app.swipeUp() }
            XCTAssertTrue(recent.waitForExistence(timeout: 5))
            XCTAssertTrue(recent.label.contains("Pride and Prejudice"), recent.label)
            XCTAssertTrue(recent.label.contains("Not sent"), recent.label)
            for _ in 0..<4 where !app.buttons["send.share"].isHittable { app.swipeDown() }
        }

        XCTContext.runActivity(named: "Share: downloads the EPUB and opens the share sheet") { _ in
            share.tap()
            let sheet = app.otherElements["ActivityListView"]
            // The share sheet's own Close: the Search field under the sheets has one too.
            let close = app.navigationBars["UIActivityContentView"].buttons.matching(NSPredicate(format: "label == %@ OR identifier == %@", "Close", "Close")).firstMatch
            let appeared = XCTWaiter().wait(for: [
                XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: sheet),
            ], timeout: 30) == .completed || close.exists
            XCTAssertTrue(appeared, "share sheet")
            if close.exists { close.tap() } else { app.swipeDown(velocity: .fast) }
            waitUntil(share, "isHittable == true", timeout: 10)
            app.buttons["send.close"].tap()
            waitUntil(app.buttons["send.close"], "exists == false")
        }

        XCTContext.runActivity(named: "Take the book off the Kobo shelf again") { _ in
            app.elements("library.book").firstMatch.tap()
            let shelves = app.buttons["detail.shelves"]
            XCTAssertTrue(shelves.waitForExistence(timeout: 10))
            shelves.tap()
            let row = app.buttons.matching(identifier: "shelfPicker.row")
                .matching(NSPredicate(format: "label == %@", "Kobo Reading")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), "Kobo Reading in the shelf picker")
            waitUntil(row, "value == %@", "On this shelf", timeout: 30)
            waitUntil(row, "enabled == true", timeout: 30)
            row.tap()
            waitUntil(row, "value == %@", "Not on this shelf", timeout: 30)
            waitUntil(row, "enabled == true", timeout: 30)
            app.buttons["shelfPicker.done"].tap()
            app.navigationBars.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10), "back in the library")
            app.searchLibrary("")
        }

        XCTContext.runActivity(named: "The whole library: too many to share, e-reader still refused") { _ in
            waitUntil(app.element("library.resultCount"), "label ENDSWITH %@", "books")
            app.beginSelection()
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
