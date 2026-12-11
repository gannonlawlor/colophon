import XCTest

/// Removing a book from a shelf with its row's swipe action, on iPhone, against the live local
/// test server; Undo in the toast puts it back, so the server ends as it started.
///
/// Guards the flow that once made the list's collection view abort ("invalid number of items
/// in section") on iPad, when the row's actions were one view structure and the Remove button
/// had the destructive role (docs/PERFORMANCE.md, "List layout stalls"). On iPhone that abort
/// did not reproduce (with the destructive role put back this test still passed); the iPad
/// tour (`IPadTourTests`) is the one that catches it. This test keeps the flow itself working
/// on iPhone: the row goes, the count follows, Undo brings it back.
final class ShelfRowSwipeTests: XCTestCase {
    private let shelfName = "Editor Picks"
    private let book = "The Time Machine"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testRemoveFromShelfBySwipeAndUndo() throws {
        guard let account = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }
        let app = XCUIApplication()
        app.launch()
        app.openLibraryList(account)
        app.openShelves()
        let shelf = app.elements("shelf.row").matching(NSPredicate(format: "label BEGINSWITH %@", shelfName)).firstMatch
        XCTAssertTrue(shelf.waitForExistence(timeout: 10), "\(shelfName) listed")
        shelf.tap()
        XCTAssertTrue(app.navigationBars[shelfName].waitForExistence(timeout: 10))
        let count = app.element("library.resultCount")
        XCTAssertTrue(count.waitForExistence(timeout: 10), "the shelf's books")
        XCTAssertTrue(app.element("library.list").exists, "list layout")
        let before = count.label
        guard let books = Int(before.split(separator: " ").first ?? ""), books > 1 else {
            return XCTFail("unexpected count “\(before)”")
        }
        let after = books - 1 == 1 ? "1 book" : "\(books - 1) books"

        let row = app.elements("library.book").matching(NSPredicate(format: "label BEGINSWITH %@", book)).firstMatch
        // Twice: the second time the book has just been put back on the shelf (as on iPad,
        // where the tour drops a book on the shelf and then removes it).
        for round in 1...2 {
            XCTAssertTrue(row.waitForExistence(timeout: 10), "\(book) on \(shelfName) (round \(round))")
            row.swipeLeft()
            let remove = app.buttons["row.removeFromShelf"]
            XCTAssertTrue(remove.waitForExistence(timeout: 5), "Remove swipe action")
            remove.tap()
            waitUntil(count, "label == %@", after, timeout: 30, "removed from the shelf")
            XCTAssertEqual(app.state, .runningForeground, "the app is still running")
            XCTAssertFalse(row.exists, "the row is gone")

            let undo = app.buttons["toast.undo"]
            if undo.waitForExistence(timeout: 15) {
                undo.tap()
            }
            waitUntil(count, "label == %@", before, timeout: 30, "back on the shelf after Undo")
            XCTAssertTrue(row.waitForExistence(timeout: 10), "the row is back")
            // The next round's toast must not be this one.
            let dismiss = app.buttons["toast.dismiss"]
            if dismiss.waitForExistence(timeout: 10) { dismiss.tap() }
        }
    }
}
