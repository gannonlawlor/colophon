import XCTest

/// Selection mode and a bulk tag change against the live local test server: select H. G. Wells'
/// books by long-press and Select All, add a test tag, check it, then remove it the same way.
/// scripts/test-ui.sh removes the tag afterwards if the run is interrupted.
final class BulkEditTests: XCTestCase {
    private var app: XCUIApplication!
    private let tag = "Colophon UI Test Tag"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testBulkAddAndRemoveTag() throws {
        guard let account = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }
        app = XCUIApplication()
        app.launch()
        app.openLibraryList(account)

        runJob(named: "Add the tag", menuItem: "bulk.addTags", confirmPrefix: "Add tag")
        XCTContext.runActivity(named: "Both books have the tag") { _ in
            app.searchLibrary(tag)
            waitUntil(app.element("library.resultCount"), "label == %@", "2 books", timeout: 20)
        }
        runJob(named: "Remove the tag", menuItem: "bulk.removeTags", confirmPrefix: "Remove tag")
        XCTContext.runActivity(named: "No book has the tag") { _ in
            app.searchLibrary(tag)
            XCTAssertTrue(app.element("library.noResults").waitForExistence(timeout: 20), "tag removed everywhere")
            app.searchLibrary("")
        }
    }

    /// The whole library: Select All without loading rows, a refusal shown with its reason (the
    /// book with a comma tag), and the throughput (in the job sheet and the BulkJob log).
    @MainActor
    func testBulkTagWholeLibraryWithARefusal() throws {
        guard let account = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }
        app = XCUIApplication()
        app.launch()
        app.openLibraryList(account)
        for (menuItem, prefix) in [("bulk.addTags", "Add tag"), ("bulk.removeTags", "Remove tag")] {
            XCTContext.runActivity(named: prefix + " on every book") { _ in
                let selectAll = app.buttons["bulk.selectAll"]
                waitUntil(app.element("library.resultCount"), "label ENDSWITH %@", "books")
                app.buttons["library.select"].tap()
                if !selectAll.waitForExistence(timeout: 5) { app.buttons["library.select"].tap() }
                XCTAssertTrue(selectAll.waitForExistence(timeout: 5), "selection bar")
                selectAll.tap()
                let count = app.element("bulk.count")
                waitUntil(count, "label ENDSWITH %@", "books selected")
                startJob(menuItem: menuItem, confirmPrefix: prefix, expectedBooks: count.label.replacingOccurrences(of: " books selected", with: ""))
                let summary = app.element("job.summary")
                XCTAssertTrue(summary.waitForExistence(timeout: 10), "job sheet")
                waitUntil(app.buttons["job.done"], "exists == true", timeout: 240)
                if menuItem == "bulk.addTags" {
                    // Adding a tag to the book with a comma tag would split that tag: refused, with the reason.
                    XCTAssertTrue(summary.label.hasSuffix("· 1 refused"), summary.label)
                    let problem = app.elements("job.problem").firstMatch
                    XCTAssertTrue(problem.label.contains("The Hound of the Baskervilles"), problem.label)
                    XCTAssertTrue(problem.label.contains("comma"), problem.label)
                } else {
                    // That book never got the tag, so there is nothing to remove from it.
                    XCTAssertTrue(summary.label.hasSuffix("· 1 already set"), summary.label)
                    XCTAssertFalse(app.elements("job.problem").firstMatch.exists)
                }
                app.buttons["job.done"].tap()
                waitUntil(app.buttons["job.done"], "exists == false")
            }
        }
    }

    @MainActor
    private func startJob(menuItem: String, confirmPrefix: String, expectedBooks: String) {
        app.buttons["bulk.actions"].tap()
        let item = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label BEGINSWITH %@", menuItem,
                                                    menuItem == "bulk.addTags" ? "Add Tags" : "Remove Tags")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "\(menuItem) in the actions menu")
        item.tap()
        let entry = app.textFields["bulk.tagEntry"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        app.replaceText(in: entry, with: tag)
        app.buttons["bulk.next"].tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", confirmPrefix)).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "confirmation")
        XCTAssertTrue(confirm.label.hasSuffix("\(expectedBooks) Books"), confirm.label)
        confirm.tap()
    }

    @MainActor
    private func runJob(named name: String, menuItem: String, confirmPrefix: String) {
        XCTContext.runActivity(named: name) { _ in
            app.searchLibrary("Wells")
            waitUntil(app.element("library.resultCount"), "label == %@", "2 books", timeout: 20)
            // Long-press a row and choose Select.
            let first = app.elements("library.book").firstMatch
            first.press(forDuration: 1.0)
            let select = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "row.select", "Select")).firstMatch
            XCTAssertTrue(select.waitForExistence(timeout: 5), "Select in the context menu")
            select.tap()
            waitUntil(app.element("bulk.count"), "label == %@", "1 book selected")
            app.buttons["bulk.selectAll"].tap()
            waitUntil(app.element("bulk.count"), "label == %@", "2 books selected")

            startJob(menuItem: menuItem, confirmPrefix: confirmPrefix, expectedBooks: "2")

            let summary = app.element("job.summary")
            XCTAssertTrue(summary.waitForExistence(timeout: 10), "job sheet")
            waitUntil(app.buttons["job.done"], "exists == true", timeout: 90)
            XCTAssertEqual(summary.label, "2 changed")
            app.buttons["job.done"].tap()
            waitUntil(app.buttons["job.done"], "exists == false")
        }
    }
}
