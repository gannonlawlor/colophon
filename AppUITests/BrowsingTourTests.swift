import XCTest

/// Phase 2 browsing against the live local test server and its seed library
/// (docs/TEST_SERVER.md). One test method, one launch: the stored session from an earlier run
/// is reused and the app signs in only when it shows the connection screen, so a run costs at
/// most one login. Waits use predicates, never sleeps.
final class BrowsingTourTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testBrowsingTour() throws {
        guard let account = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }
        app = XCUIApplication()
        app.launch()

        XCTContext.runActivity(named: "Sign in and sync") { _ in
            app.waitForHome(account)
            app.dismissEarlierJobReport()
            XCTAssertTrue(app.element("sync.status").exists, "sync status line")
            for tab in ["Home", "Library", "Search", "Settings"] {
                XCTAssertTrue(app.tabBars.buttons[tab].exists, "\(tab) tab")
            }
            XCTAssertEqual(app.tabBars.buttons.count, 4, "four tabs")
        }

        XCTContext.runActivity(named: "Home leads into the library") { _ in
            XCTAssertTrue(app.buttons["home.recentlyAdded"].waitForExistence(timeout: 30), "Recently Added row")
            XCTAssertGreaterThan(app.elements("home.recent.book").count, 0, "recently added books")
            XCTAssertTrue(app.elements("home.series").firstMatch.waitForExistence(timeout: 10), "recent series")
            app.elements("home.recent.book").firstMatch.tap()
            XCTAssertTrue(app.element("detail.title").waitForExistence(timeout: 10), "a book opens from Home")
            app.navigationBars.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(app.buttons["home.recentlyAdded"].waitForExistence(timeout: 10), "back on Home")
        }

        XCTContext.runActivity(named: "The Library tab shows every book") { _ in
            let count = app.showLibrary(timeout: 120)
            waitUntil(count, "label MATCHES %@", "^[1-9][0-9,]* books?$")
            XCTAssertFalse(app.searchFields.firstMatch.exists, "search has its own tab")
            XCTAssertEqual(app.navigationBars["Library"].buttons.count, 1, "one button in the top bar: the … menu")
        }

        XCTContext.runActivity(named: "Switch grid and list") { _ in
            app.setLibraryLayout("grid")
            XCTAssertGreaterThan(app.elements("library.book").count, 0)
            app.setLibraryLayout("list")
            XCTAssertFalse(app.element("library.grid").exists)
        }

        XCTContext.runActivity(named: "Apply an author filter") { _ in
            app.openLibraryFilters()
            chooseAuthor("Austen", expecting: "Jane Austen, 4 books")
            XCTAssertTrue(app.element("filter.chip").waitForExistence(timeout: 10), "filter chip")
            XCTAssertEqual(app.element("filter.chip").label, "Remove filter Jane Austen")
            waitUntil(app.element("library.resultCount"), "label == %@", "4 books")
        }

        XCTContext.runActivity(named: "Change the sort and verify the order") { _ in
            app.chooseLibrarySort("Title")
            app.chooseLibrarySort("A to Z")
            let austen = ["Emma", "Persuasion", "Pride and Prejudice", "Sense and Sensibility"]
            waitForTitles(austen)
            app.chooseLibrarySort("Z to A")
            waitForTitles(austen.reversed())
        }

        XCTContext.runActivity(named: "Remove the filter") { _ in
            app.element("filter.chip").tap()
            waitUntil(app.element("filter.chip"), "exists == false")
            waitUntil(app.element("library.resultCount"), "NOT (label == %@)", "4 books")
            app.chooseLibrarySort("Date Added")
        }

        XCTContext.runActivity(named: "Search for a known title") { _ in
            app.tabBars.buttons["Search"].tap()
            XCTAssertTrue(app.element("search.prompt").waitForExistence(timeout: 10), "nothing listed before a search")
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10), "its tab bar button starts typing")
            app.searchLibrary("Baskervilles")
            waitUntil(app.element("library.resultCount"), "label == %@", "1 book")
            XCTAssertTrue(firstBook.label.hasPrefix("The Hound of the Baskervilles"), firstBook.label)
        }

        XCTContext.runActivity(named: "Search, filter and sort compose") { _ in
            app.searchLibrary("p")
            waitUntil(app.element("library.resultCount"), "NOT (label == %@)", "1 book")
            // Sort and Filters stay reachable while the search field is active.
            app.openLibraryFilters()
            chooseAuthor("Austen", expecting: "Jane Austen, 4 books")
            waitUntil(app.element("library.resultCount"), "label == %@", "2 books")
            XCTAssertTrue(app.element("library.list").exists, "Search uses the layout chosen in the Library")
            app.chooseLibrarySort("Title")
            app.chooseLibrarySort("Z to A")
            waitForTitles(["Pride and Prejudice", "Persuasion"])
            app.chooseLibrarySort("A to Z")
            waitForTitles(["Persuasion", "Pride and Prejudice"])
            app.element("filter.chip").tap()
            waitUntil(app.element("filter.chip"), "exists == false")
            app.chooseLibrarySort("Date Added")
        }

        XCTContext.runActivity(named: "Open a book and check its fields") { _ in
            app.searchLibrary("Hound")
            waitUntil(app.element("library.resultCount"), "label == %@", "1 book")
            firstBook.tap()
            let title = app.element("detail.title")
            XCTAssertTrue(title.waitForExistence(timeout: 10))
            XCTAssertEqual(title.label, "The Hound of the Baskervilles")
            XCTAssertEqual(app.element("detail.author").label, "Arthur Conan Doyle")
            XCTAssertTrue(app.element("detail.series").label.contains("Sherlock Holmes"), app.element("detail.series").label)
            XCTAssertTrue(app.element("detail.series").label.contains("5"), app.element("detail.series").label)
            XCTAssertTrue(app.element("detail.rating").exists, "rating")
            XCTAssertTrue(app.element("detail.description").label.contains("spectral hound"), "description")
            XCTAssertTrue(app.element("detail.download").exists, "download action")
            scrollTo("detail.publisher")
            XCTAssertTrue(text(of: app.element("detail.publisher")).contains("George Newnes"), text(of: app.element("detail.publisher")))
            scrollTo("detail.format")
            XCTAssertTrue(text(of: app.element("detail.format")).contains("EPUB"), text(of: app.element("detail.format")))
            XCTAssertTrue(app.element("detail.added").exists)
        }

        XCTContext.runActivity(named: "Open the series from the detail screen") { _ in
            let series = app.element("detail.series")
            if !series.isHittable { app.swipeDown() }
            series.tap()
            waitUntil(app.element("library.resultCount"), "label == %@", "6 books")
            XCTAssertTrue(app.navigationBars["Sherlock Holmes"].exists)
            waitForTitles(["A Study in Scarlet", "The Sign of the Four", "The Adventures of Sherlock Holmes",
                           "The Memoirs of Sherlock Holmes", "The Hound of the Baskervilles", "The Return of Sherlock Holmes"])
        }

        XCTContext.runActivity(named: "Open Recently Added") { _ in
            app.openRecentlyAdded()
            XCTAssertTrue(app.element("recent.list").waitForExistence(timeout: 10))
            XCTAssertTrue(app.element("recent.section").waitForExistence(timeout: 10), "day sections")
            XCTAssertGreaterThan(app.elements("recent.book").count, 0)
        }

        XCTContext.runActivity(named: "Open a shelf") { _ in
            app.openShelves()
            let detective = app.elements("shelf.row").matching(NSPredicate(format: "label BEGINSWITH %@", "Detective Fiction")).firstMatch
            XCTAssertTrue(detective.waitForExistence(timeout: 10), "Detective Fiction shelf")
            detective.tap()
            waitUntil(app.element("library.resultCount"), "label == %@", "6 books")
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }

        XCTContext.runActivity(named: "Open a magic shelf") { _ in
            let magic = app.elements("shelf.magicRow").firstMatch
            XCTAssertTrue(magic.waitForExistence(timeout: 10), "magic shelves are listed")
            magic.tap()
            // Contents come from the server: wait for loading to end, then expect a collection.
            waitUntil(app.element("magic.loading"), "exists == false", timeout: 30)
            XCTAssertFalse(app.element("magic.failed").exists, "magic shelf loaded from the test server")
        }
    }

    // MARK: - Helpers

    /// Label and value together (a `LabeledContent` puts its content in the value).
    private func text(of element: XCUIElement) -> String {
        [element.label, element.value as? String].compactMap { $0 }.joined(separator: " ")
    }

    private var firstBook: XCUIElement { app.elements("library.book").firstMatch }

    /// In the open filter sheet: picks an author by searching the picker, then closes the sheet.
    @MainActor
    private func chooseAuthor(_ text: String, expecting label: String) {
        app.element("filter.facet.author").tap()
        XCTAssertTrue(app.navigationBars["Authors"].waitForExistence(timeout: 10), "author picker")
        // The picker's field, not the Search tab's under the sheet: the last in the hierarchy.
        let field = app.searchFields.allElementsBoundByIndex.last ?? app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(text)
        let author = app.elements("facet.value").matching(NSPredicate(format: "label BEGINSWITH %@", String(label.split(separator: ",")[0]))).firstMatch
        XCTAssertTrue(author.waitForExistence(timeout: 10), "\(label) in the author picker")
        XCTAssertEqual(author.label, label, "picker shows the book count")
        author.tap()
        waitUntil(author, "selected == true")
        let picker = app.navigationBars["Authors"]
        let close = picker.buttons.matching(NSPredicate(format: "label IN %@", ["Close", "Cancel"])).firstMatch
        if close.exists { close.tap() }
        picker.buttons["Filters"].tap()
        XCTAssertTrue(app.element("filter.done").waitForExistence(timeout: 10))
        app.element("filter.done").tap()
    }

    /// Waits until the leading book cells start with these titles, in this order.
    @MainActor
    private func waitForTitles<S: Sequence<String>>(_ titles: S, file: StaticString = #filePath, line: UInt = #line) {
        let expected = Array(titles)
        let predicate = NSPredicate { [unowned self] _, _ in
            let shown = labels(of: app.elements("library.book")).prefix(expected.count)
            return shown.count == expected.count && zip(shown, expected).allSatisfy { $0.hasPrefix($1 + ",") }
        }
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: 15)
        if result != .completed {
            XCTFail("Order \(labels(of: app.elements("library.book"))) does not start with \(expected)", file: file, line: line)
        }
    }

    @MainActor
    private func scrollTo(_ identifier: String) {
        let element = app.element(identifier)
        var attempts = 0
        while !(element.exists && element.isHittable), attempts < 6 {
            app.element("detail.list").swipeUp()
            attempts += 1
        }
        XCTAssertTrue(element.exists, "\(identifier) on the detail screen")
    }
}
