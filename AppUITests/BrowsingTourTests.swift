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
            let connection = app.textFields["connection.serverURL"]
            let count = app.element("library.resultCount")
            let first = XCTWaiter().wait(for: [
                XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: count),
            ], timeout: 15)
            if first != .completed, connection.exists {
                app.signIn(account)
            }
            XCTAssertTrue(count.waitForExistence(timeout: 120), "library after sync")
            waitUntil(count, "label MATCHES %@", "^[1-9][0-9,]* books?$")
            app.dismissEarlierJobReport()
            XCTAssertTrue(app.element("sync.status").exists, "sync status line")
        }

        XCTContext.runActivity(named: "Switch grid and list") { _ in
            let toggle = app.element("library.layoutToggle")
            if app.element("library.list").exists {
                toggle.tap()
            }
            XCTAssertTrue(app.element("library.grid").waitForExistence(timeout: 10), "grid layout")
            XCTAssertGreaterThan(app.elements("library.book").count, 0)
            toggle.tap()
            XCTAssertTrue(app.element("library.list").waitForExistence(timeout: 10), "list layout")
            XCTAssertFalse(app.element("library.grid").exists)
        }

        XCTContext.runActivity(named: "Search for a known title") { _ in
            search("Baskervilles")
            waitUntil(app.element("library.resultCount"), "label == %@", "1 book")
            XCTAssertTrue(firstBook.label.hasPrefix("The Hound of the Baskervilles"), firstBook.label)
            search("")
            waitUntil(app.element("library.resultCount"), "NOT (label == %@)", "1 book")
        }

        XCTContext.runActivity(named: "Apply an author filter") { _ in
            app.element("library.filters").tap()
            app.element("filter.facet.author").tap()
            let field = app.searchFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            field.tap()
            field.typeText("Austen")
            let austen = app.elements("facet.value").matching(NSPredicate(format: "label BEGINSWITH %@", "Jane Austen")).firstMatch
            XCTAssertTrue(austen.waitForExistence(timeout: 10), "Jane Austen in the author picker")
            XCTAssertEqual(austen.label, "Jane Austen, 4 books", "picker shows the book count")
            austen.tap()
            waitUntil(austen, "selected == true")
            let picker = app.navigationBars["Authors"]
            let close = picker.buttons.matching(NSPredicate(format: "label IN %@", ["Close", "Cancel"])).firstMatch
            if close.exists { close.tap() }
            picker.buttons["Filters"].tap()
            XCTAssertTrue(app.element("filter.done").waitForExistence(timeout: 10))
            app.element("filter.done").tap()
            XCTAssertTrue(app.element("filter.chip").waitForExistence(timeout: 10), "filter chip")
            XCTAssertEqual(app.element("filter.chip").label, "Remove filter Jane Austen")
            waitUntil(app.element("library.resultCount"), "label == %@", "4 books")
        }

        XCTContext.runActivity(named: "Change the sort and verify the order") { _ in
            chooseSort("Title")
            chooseSort("A to Z")
            let austen = ["Emma", "Persuasion", "Pride and Prejudice", "Sense and Sensibility"]
            waitForTitles(austen)
            chooseSort("Z to A")
            waitForTitles(austen.reversed())
        }

        XCTContext.runActivity(named: "Search, filter and sort compose") { _ in
            search("p")
            waitUntil(app.element("library.resultCount"), "label == %@", "2 books")
            waitForTitles(["Pride and Prejudice", "Persuasion"])
            XCTAssertTrue(app.element("filter.chip").exists, "the filter stays while searching")
            // The sort menu stays reachable while the search field is active.
            chooseSort("A to Z")
            waitForTitles(["Persuasion", "Pride and Prejudice"])
            search("")
            waitUntil(app.element("library.resultCount"), "label == %@", "4 books")
        }

        XCTContext.runActivity(named: "Remove the filter") { _ in
            app.element("filter.chip").tap()
            waitUntil(app.element("filter.chip"), "exists == false")
            waitUntil(app.element("library.resultCount"), "NOT (label == %@)", "4 books")
            chooseSort("Date Added")
        }

        XCTContext.runActivity(named: "Open a book and check its fields") { _ in
            search("Hound")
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
            XCTAssertEqual(app.tabBars.buttons.count, app.tabBars.buttons["Find Book"].exists ? 3 : 2,
                           "tabs: Library, Settings and, with Shelfmark, Find Book")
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

    /// Replaces the library search text; an empty string clears it and ends the search.
    @MainActor
    private func search(_ text: String) {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "search field")
        field.tap()
        if let current = field.value as? String, !current.isEmpty, current != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        if text.isEmpty {
            // End the search: the navigation bar buttons come back.
            let close = app.navigationBars.buttons.matching(NSPredicate(format: "label IN %@", ["Close", "Cancel"])).firstMatch
            if close.exists { close.tap() }
            XCTAssertTrue(app.element("library.layoutToggle").waitForExistence(timeout: 10), "search ended")
        } else {
            field.typeText(text)
        }
    }

    @MainActor
    private func chooseSort(_ option: String) {
        app.element("library.sortMenu").tap()
        let button = app.buttons[option].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "sort option \(option)")
        button.tap()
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
