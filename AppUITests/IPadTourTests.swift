import XCTest

/// The iPad layout against the live local test server: the sidebar places, a keyboard
/// shortcut, the shelf inline in the sidebar, dragging a book onto a shelf (then removing it
/// again, so the server ends as it started) and the side-by-side book detail.
/// Runs only on an iPad simulator (`SIMULATOR="iPad Pro 13-inch (M5)" scripts/test-ui.sh
/// -only-testing:ColophonUITests/IPadTourTests`); skips on iPhone.
final class IPadTourTests: XCTestCase {
    private let shelfName = "Editor Picks"
    private let draggedBook = "Dracula"

    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    func testSidebarTour() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("iPad only.")
        }
        guard let account = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launch()
        app.openLibraryList(account)

        XCTContext.runActivity(named: "Sidebar places") { _ in
            XCTAssertTrue(app.element("sidebar.library").waitForExistence(timeout: 10), "sidebar")
            app.element("sidebar.home").tap()
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), "Home is a sidebar place")
            XCTAssertTrue(app.buttons["home.recentlyAdded"].waitForExistence(timeout: 10), "its Recently Added row")
            app.element("sidebar.recentlyAdded").tap()
            XCTAssertTrue(app.navigationBars["Recently Added"].waitForExistence(timeout: 10))
            app.element("sidebar.attention").tap()
            XCTAssertTrue(app.navigationBars["Needs Attention"].waitForExistence(timeout: 10))
            app.element("sidebar.wishlist").tap()
            XCTAssertTrue(app.element("wishlist.scan").waitForExistence(timeout: 10))
            app.element("sidebar.uploads").tap()
            XCTAssertTrue(app.navigationBars["Uploads"].waitForExistence(timeout: 10))
            XCTAssertFalse(app.tabBars.firstMatch.exists, "no tab bar on iPad")
            attachScreenshot(app, "sidebar")
        }

        XCTContext.runActivity(named: "⌘1 returns to the library") { _ in
            app.typeKey("1", modifierFlags: .command)
            XCTAssertTrue(app.element("library.resultCount").waitForExistence(timeout: 10))
        }

        let shelfRow = app.elements("sidebar.shelf").matching(NSPredicate(format: "label BEGINSWITH %@", shelfName)).firstMatch
        let count = app.element("library.resultCount")
        XCTContext.runActivity(named: "A shelf from the sidebar") { _ in
            XCTAssertTrue(shelfRow.waitForExistence(timeout: 10), "\(shelfName) in the sidebar")
            shelfRow.tap()
            XCTAssertTrue(app.navigationBars[shelfName].waitForExistence(timeout: 10))
            waitUntil(count, "label == %@", "3 books")
        }

        XCTContext.runActivity(named: "Drag a book onto the shelf, then remove it") { _ in
            app.typeKey("1", modifierFlags: .command)
            app.searchLibrary(draggedBook)
            let book = app.elements("library.book").matching(NSPredicate(format: "label BEGINSWITH %@", draggedBook)).firstMatch
            XCTAssertTrue(book.waitForExistence(timeout: 10))
            book.press(forDuration: 1.2, thenDragTo: shelfRow)
            let toast = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Added")).firstMatch
            _ = toast.waitForExistence(timeout: 10)
            app.searchLibrary("")

            shelfRow.tap()
            XCTAssertTrue(app.navigationBars[shelfName].waitForExistence(timeout: 10))
            waitUntil(count, "label == %@", "4 books", timeout: 30, "the dropped book was added")
            attachScreenshot(app, "after drop")
            let onShelf = app.elements("library.book").matching(NSPredicate(format: "label BEGINSWITH %@", draggedBook)).firstMatch
            XCTAssertTrue(onShelf.waitForExistence(timeout: 10))
            onShelf.swipeLeft()
            let remove = app.buttons["row.removeFromShelf"]
            XCTAssertTrue(remove.waitForExistence(timeout: 5))
            remove.tap()
            waitUntil(count, "label == %@", "3 books", timeout: 30, "removed again")
        }

        XCTContext.runActivity(named: "Book detail side by side") { _ in
            let first = app.elements("library.book").firstMatch
            XCTAssertTrue(first.waitForExistence(timeout: 10))
            first.tap()
            XCTAssertTrue(app.element("detail.list").waitForExistence(timeout: 10))
            attachScreenshot(app, "detail landscape")
            XCUIDevice.shared.orientation = .portrait
            XCTAssertTrue(app.element("detail.list").waitForExistence(timeout: 10))
            attachScreenshot(app, "detail portrait")
        }
    }

    @MainActor
    private func attachScreenshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
