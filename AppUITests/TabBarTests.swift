import XCTest

/// The four tabs (Home, Library, Search, Settings) and the swipe between them: a sideways swipe
/// on a tab's first screen moves to the tab beside it, except where something uses sideways
/// movement itself (a Home row, a list row's actions) or a screen is pushed.
final class TabBarTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    /// Offline interactive swipe tour on a synthetic library (no server, no login): checks
    /// partial-drag cancel, edge rubber-band, slow finger drag, and swipes across all tabs.
    @MainActor
    func testInteractiveTabSwipe() {
        app = XCUIApplication()
        app.launchArguments += ["-ColophonSyntheticBooks", "30"]
        app.launch()
        app.waitForHome(timeout: 30)
        let tabs = app.tabBars.buttons
        let window = app.windows.firstMatch
        XCTAssertEqual(["Home", "Library", "Search", "Settings"].filter { tabs[$0].exists }.count, 4, "the four tabs")
        XCTAssertEqual(tabs.count, 4)
        XCTAssertTrue(tabs["Home"].isSelected, "the app opens on Home")

        func drag(from startX: CGFloat, to endX: CGFloat, y: CGFloat = 0.5) {
            window.coordinate(withNormalizedOffset: CGVector(dx: startX, dy: y))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: endX, dy: y)))
        }
        // Home's rows scroll sideways themselves; a section title between them does not.
        let title = app.buttons["home.recentlyAdded"]
        XCTAssertTrue(title.waitForExistence(timeout: 30), "Recently Added on Home")
        let homeY = title.frame.midY / window.frame.height

        // A row of books scrolls sideways and the tab stays.
        let firstBook = app.elements("home.recent.book").firstMatch
        XCTAssertTrue(firstBook.waitForExistence(timeout: 10))
        let homeCoverWidth = firstBook.frame.width
        firstBook.swipeLeft()
        XCTAssertTrue(tabs["Home"].isSelected, "a swipe on a row scrolls the row")
        XCTAssertTrue(title.exists, "still on Home")

        // Edge rubber-band at the first tab stays on Home.
        drag(from: 0.25, to: 0.80, y: homeY)
        XCTAssertTrue(tabs["Home"].isSelected, "dragging right on Home bounces back")

        // Partial slow drag (~12% width) held briefly before release cancels and stays on Home.
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.60, dy: homeY))
            .press(forDuration: 0.05,
                   thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: homeY)),
                   withVelocity: .slow,
                   thenHoldForDuration: 0.25)
        XCTAssertTrue(tabs["Home"].isSelected, "short drag cancels back to Home")

        // Home -> Library -> Search -> Settings
        drag(from: 0.85, to: 0.20, y: homeY)
        XCTAssertTrue(app.element("library.resultCount").waitForExistence(timeout: 10), "slid to the Library")
        XCTAssertTrue(tabs["Library"].isSelected)
        app.setLibraryLayout("grid")
        let libraryBook = app.elements("library.book").firstMatch
        XCTAssertTrue(libraryBook.waitForExistence(timeout: 10))
        XCTAssertEqual(homeCoverWidth, libraryBook.frame.width, accuracy: 1.0,
                       "Home and Library grid covers have the same width")

        drag(from: 0.85, to: 0.15)
        XCTAssertTrue(app.element("search.prompt").waitForExistence(timeout: 10), "slid to Search")
        XCTAssertTrue(tabs["Search"].isSelected)
        XCTAssertFalse(app.keyboards.firstMatch.exists, "swiping past Search does not raise the keyboard")

        drag(from: 0.85, to: 0.15)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), "slid to Settings")
        XCTAssertTrue(tabs["Settings"].isSelected)

        // Edge rubber-band at the last tab stays on Settings.
        drag(from: 0.80, to: 0.25)
        XCTAssertTrue(tabs["Settings"].isSelected, "dragging left on Settings bounces back")

        // Settings -> Search -> Library -> Home
        drag(from: 0.15, to: 0.85)
        XCTAssertTrue(app.element("search.prompt").waitForExistence(timeout: 10), "slid back to Search")
        XCTAssertTrue(tabs["Search"].isSelected)

        drag(from: 0.15, to: 0.85)
        XCTAssertTrue(app.element("library.resultCount").waitForExistence(timeout: 10), "slid back to the Library")
        XCTAssertTrue(tabs["Library"].isSelected)

        drag(from: 0.15, to: 0.85)
        XCTAssertTrue(title.waitForExistence(timeout: 10), "slid back to Home")
        XCTAssertTrue(tabs["Home"].isSelected)

        // Tapping the Search tab opens it cleanly without auto-raising the keyboard.
        tabs["Search"].tap()
        XCTAssertTrue(app.element("search.prompt").waitForExistence(timeout: 10), "Search tab opened")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "tapping Search does not pop the keyboard")
    }

    @MainActor
    func testTabsAndSwipingBetweenThem() throws {
        guard let account = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }
        app = XCUIApplication()
        app.launch()
        app.openLibraryList(account)
        let tabs = app.tabBars.buttons

        XCTContext.runActivity(named: "Home leads to Recently Added and the shelves") { _ in
            XCTAssertFalse(tabs["Recently Added"].exists || tabs["Shelves"].exists, "neither is a tab")
            app.openRecentlyAdded()
            XCTAssertTrue(tabs["Home"].isSelected, "Recently Added is pushed on Home")
            app.openShelves()
            XCTAssertTrue(tabs["Home"].isSelected, "the shelves are pushed on Home")
            let shelf = app.elements("shelf.row").firstMatch
            XCTAssertTrue(shelf.waitForExistence(timeout: 10), "a shelf")
            shelf.tap()
            XCTAssertTrue(app.element("library.resultCount").waitForExistence(timeout: 10), "the shelf's books")
            // On a pushed screen a swipe to the right is the system's back, not a tab change.
            app.element("library.resultCount").swipeRight()
            XCTAssertTrue(app.element("shelves.new").waitForExistence(timeout: 10), "back to the shelf list")
            XCTAssertTrue(tabs["Home"].isSelected, "still on Home")
            // Another tab and back: Home keeps what it shows.
            tabs["Settings"].tap()
            tabs["Home"].tap()
            XCTAssertTrue(app.element("shelves.new").waitForExistence(timeout: 10), "the shelf list is still there")
        }

        XCTContext.runActivity(named: "A sideways swipe moves between tabs; the grid's cells do not take it") { _ in
            app.openLibraryRoot()
            app.setLibraryLayout("grid")
            let grid = app.element("library.grid")
            XCTAssertTrue(app.elements("library.book").firstMatch.waitForExistence(timeout: 10), "grid cells")
            grid.swipeLeft()
            XCTAssertTrue(app.element("search.prompt").waitForExistence(timeout: 10), "swiped to Search")
            XCTAssertTrue(tabs["Search"].isSelected)

            // From Settings (rows without swipe actions) back towards the Library.
            app.openSettingsRoot()
            let window = app.windows.firstMatch
            func dragRight() {
                window.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5))
                    .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)))
            }
            dragRight()
            XCTAssertTrue(app.element("search.prompt").waitForExistence(timeout: 10), "swiped to Search")
            dragRight()
            XCTAssertTrue(grid.waitForExistence(timeout: 10), "swiped to the Library")
            XCTAssertTrue(tabs["Library"].isSelected)
            grid.swipeRight()
            // The shelf list is still pushed on Home.
            XCTAssertTrue(app.element("shelves.new").waitForExistence(timeout: 10), "swiped to Home")
            XCTAssertTrue(tabs["Home"].isSelected)
            app.openLibraryRoot()
            app.setLibraryLayout("list")
        }

        XCTContext.runActivity(named: "In the list, a row's swipe still shows its actions") { _ in
            let row = app.elements("library.book").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            row.swipeLeft()
            XCTAssertTrue(app.buttons["row.toggleArchived"].waitForExistence(timeout: 5), "archive action")
            XCTAssertTrue(tabs["Library"].isSelected, "the tab did not change")
            // Close the row again without using the action.
            app.navigationBars["Library"].tap()
            app.openTabRoot("Home")
        }
    }
}
