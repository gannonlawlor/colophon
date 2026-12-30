import XCTest

/// Phase 5 offline hardening: after a normal launch has synced the library, a cold launch with
/// the server unreachable (`COLOPHON_UITEST_UNREACHABLE=1` makes every request fail as if the
/// server were down) shows the banner and browses everything from the device, with writes off.
/// The relaunch spends no login.
final class OfflineLaunchTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testColdLaunchWithTheServerUnreachable() throws {
        guard let account = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }
        app = XCUIApplication()
        var total = ""
        XCTContext.runActivity(named: "A normal launch syncs the library") { _ in
            app.launch()
            app.openLibraryList(account)
            total = app.element("library.resultCount").label
            app.terminate()
        }

        XCTContext.runActivity(named: "Relaunch with the server unreachable") { _ in
            app.launchEnvironment["COLOPHON_UITEST_UNREACHABLE"] = "1"
            app.launch()
            let banner = app.element("offline.banner")
            XCTAssertTrue(banner.waitForExistence(timeout: 30), "server-unavailable banner")
            XCTAssertTrue(app.buttons["offline.retry"].waitForExistence(timeout: 10), "Retry on the banner")
            XCTAssertFalse(app.textFields["connection.serverURL"].exists, "still signed in")
            XCTAssertTrue(app.element("home.screen").exists, "Home from the device")
            app.showLibrary()
            XCTAssertTrue(app.element("offline.banner").exists, "the banner is on the Library too")
            waitUntil(app.element("library.resultCount"), "label == %@", total, "the whole library from the device")
            app.openLibraryMenu()
            let addBooks = app.libraryMenuItem("library.addBooks", title: "Add Books…")
            XCTAssertTrue(addBooks.waitForExistence(timeout: 10), "Add Books in the … menu")
            XCTAssertFalse(addBooks.isEnabled, "uploads are off")
            app.dismissLibraryMenu()
        }

        XCTContext.runActivity(named: "Search and filter offline") { _ in
            app.setLibraryLayout("list")
            app.searchLibrary("Baskervilles")
            waitUntil(app.element("library.resultCount"), "label == %@", "1 book")
            app.searchLibrary("")
            app.openLibraryFilters()
            app.element("filter.facet.author").tap()
            let field = app.searchFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            field.tap()
            field.typeText("Austen")
            let austen = app.elements("facet.value").matching(NSPredicate(format: "label BEGINSWITH %@", "Jane Austen")).firstMatch
            XCTAssertTrue(austen.waitForExistence(timeout: 10))
            austen.tap()
            waitUntil(austen, "selected == true")
            let picker = app.navigationBars["Authors"]
            let close = picker.buttons.matching(NSPredicate(format: "label IN %@", ["Close", "Cancel"])).firstMatch
            if close.exists { close.tap() }
            picker.buttons["Filters"].tap()
            app.element("filter.done").tap()
            waitUntil(app.element("library.resultCount"), "label == %@", "4 books")
            app.element("filter.chip").tap()
            waitUntil(app.element("filter.chip"), "exists == false")
        }

        XCTContext.runActivity(named: "Book detail with writes off") { _ in
            app.searchLibrary("Hound")
            waitUntil(app.element("library.resultCount"), "label == %@", "1 book")
            app.elements("library.book").firstMatch.tap()
            let title = app.element("detail.title")
            XCTAssertTrue(title.waitForExistence(timeout: 10))
            XCTAssertEqual(title.label, "The Hound of the Baskervilles")
            XCTAssertTrue(app.element("detail.description").exists, "description from the device")
            XCTAssertTrue(app.element("detail.writeBlocked").exists, "the reason writes are off")
            XCTAssertFalse(app.buttons["detail.toggleRead"].isEnabled, "Mark Read is disabled")
            app.openBookMenu()
            XCTAssertFalse(app.bookMenuItem("detail.edit", title: "Edit Metadata…").isEnabled, "Edit is disabled")
            app.dismissLibraryMenu()
            app.navigationBars.buttons.element(boundBy: 0).tap()
            app.searchLibrary("")
        }

        XCTContext.runActivity(named: "Shelves and Needs Attention offline") { _ in
            app.openShelves()
            let detective = app.elements("shelf.row").matching(NSPredicate(format: "label BEGINSWITH %@", "Detective Fiction")).firstMatch
            XCTAssertTrue(detective.waitForExistence(timeout: 10))
            detective.tap()
            waitUntil(app.element("library.resultCount"), "label == %@", "6 books")
            app.navigationBars.buttons.element(boundBy: 0).tap()
            app.tabBars.buttons["Settings"].firstMatch.tap()
            app.element("settings.needsAttention").tap()
            // Everyday server: A Modest Proposal, The Yellow Wallpaper and the spike throwaway have no cover.
            // A freshly seeded matrix server has five such books.
            let fresh = ProcessInfo.processInfo.environment["COLOPHON_UITEST_VERSION"]?.isEmpty == false
            XCTAssertTrue(app.element("attention.rule.noCover").waitForExistence(timeout: 10), "rules with counts")
            XCTAssertTrue(app.element("attention.rule.noCover").label.contains(fresh ? "5" : "3"), app.element("attention.rule.noCover").label)
            app.navigationBars.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(app.element("offline.banner").waitForExistence(timeout: 5), "the banner stays while browsing")
        }
    }
}
