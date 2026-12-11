import XCTest

/// The optional tabs and the swipe between tabs, against the live local test server: Recently
/// Added and Shelves are under the Library's Filters until switched on in Settings, then they
/// are tabs and leave the Filters; a sideways swipe on a tab's first screen moves to the tab
/// beside it. The switches are put back off at the end.
final class TabBarTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    /// Offline interactive swipe tour on a synthetic library (no server, no login): checks
    /// partial-drag cancel, edge rubber-band, slow finger drag, and rapid swipes across all tabs.
    @MainActor
    func testInteractiveTabSwipe() {
        app = XCUIApplication()
        app.launchArguments += ["-ColophonSyntheticBooks", "30"]
        app.launch()
        XCTAssertTrue(app.element("library.resultCount").waitForExistence(timeout: 30), "synthetic library")
        let tabs = app.tabBars.buttons
        let window = app.windows.firstMatch

        func drag(from startX: CGFloat, to endX: CGFloat, y: CGFloat = 0.5) {
            window.coordinate(withNormalizedOffset: CGVector(dx: startX, dy: y))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: endX, dy: y)))
        }

        // Default: Library and Settings.
        XCTAssertTrue(tabs["Library"].isSelected)

        // Edge rubber-band at the first tab stays on Library.
        drag(from: 0.25, to: 0.80)
        XCTAssertTrue(tabs["Library"].isSelected, "dragging right on Library bounces back")

        // Partial slow drag (~12% width) held briefly before release cancels and stays on Library.
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.60, dy: 0.5))
            .press(forDuration: 0.05,
                   thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.5)),
                   withVelocity: .slow,
                   thenHoldForDuration: 0.25)
        XCTAssertTrue(tabs["Library"].isSelected, "short drag cancels back to Library")

        // Slow interactive drag left slides Settings in and commits.
        drag(from: 0.85, to: 0.20)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), "slid to Settings")
        XCTAssertTrue(tabs["Settings"].isSelected)

        // Edge rubber-band at the last tab stays on Settings.
        drag(from: 0.80, to: 0.25)
        XCTAssertTrue(tabs["Settings"].isSelected, "dragging left on Settings bounces back")

        // Enable both optional tabs and interactively swipe across all four tabs and back.
        setTab("recentlyAdded", on: true)
        setTab("shelves", on: true)
        app.openSettingsRoot()
        XCTAssertTrue(tabs["Recently Added"].waitForExistence(timeout: 5))
        XCTAssertTrue(tabs["Shelves"].waitForExistence(timeout: 5))

        // Settings -> Shelves -> Recently Added -> Library
        drag(from: 0.15, to: 0.85)
        XCTAssertTrue(app.element("shelves.new").waitForExistence(timeout: 10), "slid to Shelves")
        XCTAssertTrue(tabs["Shelves"].isSelected)

        drag(from: 0.15, to: 0.85)
        XCTAssertTrue(app.element("recent.list").waitForExistence(timeout: 10), "slid to Recently Added")
        XCTAssertTrue(tabs["Recently Added"].isSelected)

        drag(from: 0.15, to: 0.85)
        XCTAssertTrue(app.element("library.resultCount").waitForExistence(timeout: 10), "slid back to Library")
        XCTAssertTrue(tabs["Library"].isSelected)

        // Library -> Recently Added -> Shelves -> Settings
        drag(from: 0.85, to: 0.15)
        XCTAssertTrue(app.element("recent.list").waitForExistence(timeout: 10), "slid forward to Recently Added")
        XCTAssertTrue(tabs["Recently Added"].isSelected)

        drag(from: 0.85, to: 0.15)
        XCTAssertTrue(app.element("shelves.new").waitForExistence(timeout: 10), "slid forward to Shelves")
        XCTAssertTrue(tabs["Shelves"].isSelected)

        drag(from: 0.85, to: 0.15)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), "slid forward to Settings")
        XCTAssertTrue(tabs["Settings"].isSelected)
    }

    @MainActor
    func testOptionalTabsAndSwipingBetweenTabs() throws {
        guard let account = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }
        app = XCUIApplication()
        app.launch()
        app.openLibraryList(account)
        let tabs = app.tabBars.buttons

        XCTContext.runActivity(named: "Without tabs, both places are under Filters") { _ in
            app.openSettingsRoot()
            setTab("recentlyAdded", on: false)
            setTab("shelves", on: false)
            XCTAssertFalse(tabs["Recently Added"].exists || tabs["Shelves"].exists, "optional tabs off")
            app.openLibraryRoot()
            app.buttons["library.filters"].firstMatch.tap()
            XCTAssertTrue(app.element("filter.place.recentlyAdded").waitForExistence(timeout: 10), "Recently Added under Filters")
            XCTAssertTrue(app.element("filter.place.shelves").exists, "Shelves under Filters")
            app.buttons["filter.done"].tap()
        }

        XCTContext.runActivity(named: "Switched on, they are tabs and leave the Filters") { _ in
            app.openSettingsRoot()
            setTab("recentlyAdded", on: true)
            XCTAssertTrue(tabs["Recently Added"].waitForExistence(timeout: 5), "Recently Added tab")
            app.openLibraryRoot()
            app.buttons["library.filters"].firstMatch.tap()
            XCTAssertTrue(app.element("filter.place.shelves").waitForExistence(timeout: 10), "Shelves still under Filters")
            XCTAssertFalse(app.element("filter.place.recentlyAdded").exists, "Recently Added has its tab")
            app.buttons["filter.done"].tap()

            app.openSettingsRoot()
            setTab("shelves", on: true)
            XCTAssertTrue(tabs["Shelves"].waitForExistence(timeout: 5), "Shelves tab")
            app.openLibraryRoot()
            app.buttons["library.filters"].firstMatch.tap()
            XCTAssertTrue(app.element("filter.read").waitForExistence(timeout: 10), "Filters")
            XCTAssertFalse(app.element("filter.place.recentlyAdded").exists || app.element("filter.place.shelves").exists,
                           "no Browse section when both have tabs")
            app.buttons["filter.done"].tap()

            tabs["Recently Added"].tap()
            XCTAssertTrue(app.element("recent.list").waitForExistence(timeout: 10), "Recently Added tab content")
            tabs["Shelves"].tap()
            XCTAssertTrue(app.element("shelves.new").waitForExistence(timeout: 10), "Shelves tab content")
            let shelf = app.elements("shelf.row").firstMatch
            XCTAssertTrue(shelf.waitForExistence(timeout: 10), "a shelf")
            shelf.tap()
            XCTAssertTrue(app.element("library.resultCount").waitForExistence(timeout: 10), "the shelf's books, on the Shelves tab")
            XCTAssertTrue(tabs["Shelves"].isSelected)
        }

        XCTContext.runActivity(named: "A sideways swipe moves between tabs; the grid's cells do not take it") { _ in
            app.openLibraryRoot()
            app.element("library.layoutToggle").tap()
            let grid = app.element("library.grid")
            XCTAssertTrue(grid.waitForExistence(timeout: 10), "grid layout")
            XCTAssertTrue(app.elements("library.book").firstMatch.waitForExistence(timeout: 10), "grid cells")
            grid.swipeRight()
            XCTAssertTrue(tabs["Library"].isSelected, "the Library is the first tab")
            grid.swipeLeft()
            XCTAssertTrue(app.element("recent.list").waitForExistence(timeout: 10), "swiped to Recently Added")
            XCTAssertTrue(tabs["Recently Added"].isSelected)

            // From Settings (rows without swipe actions) back towards the Library.
            app.openSettingsRoot()
            // Settings is scrolled to the switches; drag across a row's title, wherever it is.
            let window = app.windows.firstMatch
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)))
            // The shelf opened earlier is still pushed on the Shelves tab.
            XCTAssertTrue(app.element("library.resultCount").waitForExistence(timeout: 10), "swiped to Shelves")
            XCTAssertTrue(tabs["Shelves"].isSelected, "swiped to Shelves")
            // On a pushed screen a swipe to the right is the system's back, not a tab change.
            app.element("library.resultCount").swipeRight()
            XCTAssertTrue(app.element("shelves.new").waitForExistence(timeout: 10), "back to the shelf list")
            XCTAssertTrue(tabs["Shelves"].isSelected, "still on the Shelves tab")
            tabs["Library"].tap()
            XCTAssertTrue(grid.waitForExistence(timeout: 10))
            app.element("library.layoutToggle").tap()
            XCTAssertTrue(app.element("library.list").waitForExistence(timeout: 10), "list layout again")
        }

        XCTContext.runActivity(named: "In the list, a row's swipe still shows its actions") { _ in
            let row = app.elements("library.book").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            row.swipeLeft()
            XCTAssertTrue(app.buttons["row.toggleArchived"].waitForExistence(timeout: 5), "archive action")
            XCTAssertTrue(tabs["Library"].isSelected, "the tab did not change")
            // Close the row again without using the action.
            app.navigationBars["Library"].tap()
        }

        XCTContext.runActivity(named: "Switched off, the tabs go and the Filters rows come back") { _ in
            app.openSettingsRoot()
            setTab("recentlyAdded", on: false)
            setTab("shelves", on: false)
            XCTAssertTrue(tabs["Shelves"].waitForNonExistence(timeout: 5) && !tabs["Recently Added"].exists, "optional tabs off")
            app.openRecentlyAdded()
            app.openShelves()
            app.openLibraryRoot()
        }
    }

    /// Sets one of the Tab Bar switches in Settings → Appearance.
    @MainActor
    private func setTab(_ name: String, on: Bool) {
        if !app.navigationBars["Appearance"].exists {
            app.openSettingsSection("settings.appearance", title: "Appearance")
        }
        let toggle = app.switches["settings.tabs.\(name)"]
        let tabBarTop = app.tabBars.firstMatch.exists ? app.tabBars.firstMatch.frame.minY : app.windows.firstMatch.frame.maxY
        for _ in 0..<6 where !(toggle.exists && toggle.isHittable && toggle.frame.maxY < tabBarTop - 8) {
            app.swipeUp()
        }
        XCTAssertTrue(toggle.exists, "\(name) tab switch")
        let wanted = on ? "1" : "0"
        // A tap that lands while the list is still scrolling only stops the scroll: try again.
        for _ in 0..<3 where toggle.value as? String != wanted {
            // The control itself, at the trailing edge of the row (a tap on the title does nothing).
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            _ = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", wanted), object: toggle)], timeout: 3)
        }
        XCTAssertEqual(toggle.value as? String, wanted, "\(name) tab switch")
    }
}
