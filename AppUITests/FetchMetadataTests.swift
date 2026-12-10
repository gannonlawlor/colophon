import XCTest

/// "Fetch Metadata" with stubbed providers (`COLOPHON_UITEST_METADATA`), saving to the live
/// local test server: pick the best match, switch a field off, Apply and Save, check the book,
/// then put it back through the editor. scripts/test-ui.sh also removes the stub publisher
/// afterwards if the run is interrupted (test-server/uitest_cleanup.py).
final class FetchMetadataTests: XCTestCase {
    private var app: XCUIApplication!
    private let book = "The war of the worlds"
    private let stubPublisher = "Colophon UI Test Press"

    override func setUp() {
        continueAfterFailure = false
    }

    /// Two providers: the right book (fills the empty publisher and description) and a weaker match.
    private var stubResults: String {
        let records: [[String: Any]] = [
            [
                "id": "uitest-2", "title": "War of the Worlds: The Graphic Novel", "authors": ["Someone Else"],
                "source": ["id": "google", "description": "Google"], "tags": [], "identifiers": [:], "languages": [],
            ],
            [
                "id": "uitest-1", "title": "The War of the Worlds", "authors": ["H. G. Wells"], "publisher": stubPublisher,
                "description": "<div> \n<span>Martians invade Surrey. (UI test description, never saved.)</span></div>", "publishedDate": "2004-10-02",
                "languages": ["eng"], "tags": [], "identifiers": [:], "source": ["id": "ibdb", "description": "IBDB"],
            ],
        ]
        let data = try! JSONSerialization.data(withJSONObject: records)
        return String(decoding: data, as: UTF8.self)
    }

    @MainActor
    func testFetchCompareApplyAndSave() throws {
        guard let account = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }
        app = XCUIApplication()
        app.launchEnvironment["COLOPHON_UITEST_METADATA"] = stubResults
        app.launch()
        app.openLibraryList(account)

        XCTContext.runActivity(named: "Search the providers") { _ in
            app.searchLibrary(book)
            waitUntil(app.element("library.resultCount"), "label == %@", "1 book")
            app.elements("library.book").firstMatch.tap()
            let fetch = app.buttons["detail.fetchMetadata"]
            XCTAssertTrue(fetch.waitForExistence(timeout: 10), "Fetch Metadata on the detail screen")
            fetch.tap()
            let query = app.textFields["fetch.query"]
            XCTAssertTrue(query.waitForExistence(timeout: 10))
            XCTAssertEqual(query.value as? String, "The war of the worlds H. G. Wells", "title and first author")
            let results = app.buttons.matching(identifier: "fetch.result")
            waitUntil(results, "count == 2", timeout: 20)
            XCTAssertTrue(results.element(boundBy: 0).label.contains("The War of the Worlds"), "closest match first: \(results.element(boundBy: 0).label)")
            XCTAssertTrue(results.element(boundBy: 0).label.contains("IBDB"), "labelled by provider")
            waitUntil(app.element("fetch.status"), "label BEGINSWITH %@", "2 results")
            // Provider filter.
            app.buttons["fetch.provider.google"].tap()
            waitUntil(results, "count == 1")
            app.buttons["fetch.provider.google"].tap()
            waitUntil(results, "count == 2")
            // Search Details: what each provider answered, and how long it took.
            let details = app.buttons["Search Details"].firstMatch
            var attempts = 0
            while !(details.exists && details.isHittable), attempts < 5 {
                app.swipeUp()
                attempts += 1
            }
            details.tap()
            waitUntil(app.element("fetch.detail.google"), "label CONTAINS %@", "1 result · ")
            waitUntil(app.element("fetch.detail.ibdb"), "label CONTAINS %@", "1 result · ")
            // The share row is the last of the section and may be below the screen (rows are lazy).
            let share = app.element("fetch.shareDetails")
            var shareSwipes = 0
            while !share.exists, shareSwipes < 3 {
                app.swipeUp()
                shareSwipes += 1
            }
            XCTAssertTrue(share.exists, "the details can be sent")
            for _ in 0..<shareSwipes { app.swipeDown() }
            details.tap()
            results.element(boundBy: 0).tap()
        }

        XCTContext.runActivity(named: "Compare and choose") { _ in
            let publisher = app.switches["compare.toggle.publisher"]
            XCTAssertTrue(publisher.waitForExistence(timeout: 30), "comparison loaded")
            XCTAssertEqual(publisher.value as? String, "1", "empty field chosen by default")
            let title = app.switches["compare.toggle.title"]
            XCTAssertEqual(title.value as? String, "0", "a field with a value is left alone by default")
            let description = app.switches["compare.toggle.description"]
            XCTAssertEqual(description.value as? String, "1")
            // Rendered like book detail, never as HTML source (regression).
            let proposed = app.element("compare.description.new")
            XCTAssertTrue(proposed.waitForExistence(timeout: 5), "the proposed description")
            XCTAssertTrue(proposed.label.hasPrefix("Martians invade Surrey."), "rendered text: \(proposed.label)")
            XCTAssertFalse(proposed.label.contains("<"), "no markup: \(proposed.label)")
            description.tap()
            waitUntil(description, "value == %@", "0")
            waitUntil(app.element("compare.count"), "label == %@", "1 change chosen")
            XCTAssertTrue(app.element("compare.noChange").exists, "identical fields collapsed")
        }

        XCTContext.runActivity(named: "Apply and Save") { _ in
            app.buttons["compare.applySave"].tap()
            let summary = app.element("compare.summary")
            XCTAssertTrue(summary.waitForExistence(timeout: 60), "save finished")
            XCTAssertEqual(summary.label, "Saved 1 change.")
            app.buttons["compare.done"].tap()
            waitUntil(app.element("detail.publisher"), "label CONTAINS %@", stubPublisher, timeout: 30)
            XCTAssertFalse(app.element("detail.description").exists, "the description was not chosen")
        }

        XCTContext.runActivity(named: "Restore through the editor") { _ in
            app.element("detail.edit").tap()
            XCTAssertTrue(app.textFields["editor.title"].waitForExistence(timeout: 20), "editor loaded")
            let field = app.textFields["editor.publisher"]
            var attempts = 0
            while !(field.exists && field.isHittable), attempts < 10 {
                app.element("editor.form").swipeUp(velocity: .slow)
                attempts += 1
            }
            XCTAssertTrue(field.isHittable, "publisher field reachable")
            app.replaceText(in: field, with: "")
            let save = app.buttons["editor.save"]
            waitUntil(save, "enabled == true")
            save.tap()
            waitUntil(save, "exists == false", timeout: 60)
            waitUntil(app.element("detail.publisher"), "exists == false", timeout: 30)
        }
    }
}
