import XCTest

/// Phase 3 editing against the live local test server (docs/TEST_SERVER.md). Every step puts
/// back what it changed, except the replaced cover: `scripts/test-ui.sh` saves the original
/// before the run and restores it afterwards (test-server/cover.py). One launch, at most one
/// login; waits use predicates, never sleeps.
final class EditingTourTests: XCTestCase {
    private var app: XCUIApplication!

    /// A book whose full-form round trip is clean (no comma tags, no half star, the default
    /// author sort, a pubdate without a time-zone suffix), so the cover restore cannot disturb it.
    private let book = "The war of the worlds"
    private let editedTitle = "The war of the worlds (UI Test)"
    private let addedTag = "Gothic fiction"
    private let shelfName = "Editor Picks"
    private let newShelfName = "UI Test Shelf"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testEditingTour() throws {
        guard let account = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }
        app = XCUIApplication()
        app.launchEnvironment["COLOPHON_UITEST_COVER"] = "1"
        app.launch()

        XCTContext.runActivity(named: "Sign in and sync") { _ in
            let count = app.element("library.resultCount")
            let first = XCTWaiter().wait(for: [
                XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: count),
            ], timeout: 15)
            if first != .completed, app.textFields["connection.serverURL"].exists {
                app.signIn(account)
            }
            XCTAssertTrue(count.waitForExistence(timeout: 120), "library after sync")
            waitUntil(count, "label MATCHES %@", "^[1-9][0-9,]* books?$")
            app.dismissEarlierJobReport()
            if app.element("library.grid").exists {
                app.element("library.layoutToggle").tap()
            }
            XCTAssertTrue(app.element("library.list").waitForExistence(timeout: 10), "list layout")
        }

        XCTContext.runActivity(named: "Edit the title and add a tag with autocomplete") { _ in
            openBook(book)
            app.element("detail.edit").tap()
            let title = app.textFields["editor.title"]
            XCTAssertTrue(title.waitForExistence(timeout: 20), "editor loaded")
            replaceText(in: title, with: editedTitle)

            let tagEntry = app.textFields["editor.tags.entry"]
            scrollEditor(to: tagEntry)
            tagEntry.tap()
            tagEntry.typeText("gothic f")
            let suggestion = app.buttons.matching(identifier: "editor.tags.suggestion")
                .matching(NSPredicate(format: "label BEGINSWITH %@", addedTag)).firstMatch
            XCTAssertTrue(suggestion.waitForExistence(timeout: 10), "autocomplete offers \(addedTag)")
            suggestion.tap()
            XCTAssertTrue(app.elements("editor.tags.item").matching(NSPredicate(format: "label == %@", addedTag)).firstMatch
                .waitForExistence(timeout: 5), "tag added to the draft")

            save()
            waitUntil(app.element("detail.title"), "label == %@", editedTitle, timeout: 30)
            XCTAssertTrue(app.elements("detail.tag").matching(NSPredicate(format: "label CONTAINS %@", addedTag)).firstMatch
                .waitForExistence(timeout: 10), "detail shows the new tag")
        }

        XCTContext.runActivity(named: "The list shows the new title") { _ in
            goBack()
            search(editedTitle)
            waitUntil(app.element("library.resultCount"), "label == %@", "1 book")
            XCTAssertTrue(firstBook.label.hasPrefix(editedTitle + ","), firstBook.label)
        }

        XCTContext.runActivity(named: "Restore the title and tag") { _ in
            firstBook.tap()
            app.element("detail.edit").tap()
            let title = app.textFields["editor.title"]
            XCTAssertTrue(title.waitForExistence(timeout: 20), "editor loaded")
            replaceText(in: title, with: book)
            let tag = app.elements("editor.tags.item").matching(NSPredicate(format: "label == %@", addedTag)).firstMatch
            scrollEditor(to: tag)
            tag.swipeLeft()
            let delete = app.buttons["Delete"].firstMatch
            XCTAssertTrue(delete.waitForExistence(timeout: 5), "delete action on the tag")
            delete.tap()
            waitUntil(tag, "exists == false")
            save()
            waitUntil(app.element("detail.title"), "label == %@", book, timeout: 30)
            XCTAssertFalse(app.elements("detail.tag").matching(NSPredicate(format: "label CONTAINS %@", addedTag)).firstMatch.exists)
            goBack()
        }

        XCTContext.runActivity(named: "Mark read with a swipe") { _ in
            search(book)
            waitUntil(app.element("library.resultCount"), "label == %@", "1 book")
            XCTAssertFalse(firstBook.label.contains(", read"), "starts unread: \(firstBook.label)")
            firstBook.swipeRight()
            let read = app.buttons["row.toggleRead"].firstMatch
            if read.waitForExistence(timeout: 3) { read.tap() }
            waitForToast("Marked “\(book)” as read.")
            waitUntil(firstBook, "label CONTAINS %@", ", read")
        }

        XCTContext.runActivity(named: "Mark unread from the detail screen") { _ in
            firstBook.tap()
            let toggle = app.buttons["detail.toggleRead"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 10))
            waitUntil(toggle, "label == %@", "Mark Unread")
            toggle.tap()
            waitForToast("Marked “\(book)” as unread.")
            waitUntil(toggle, "label == %@", "Mark Read")
        }

        XCTContext.runActivity(named: "Add the book to a shelf and remove it") { _ in
            app.buttons["detail.shelves"].tap()
            let row = app.buttons.matching(identifier: "shelfPicker.row")
                .matching(NSPredicate(format: "label == %@", shelfName)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), "\(shelfName) in the shelf picker")
            // Toggle twice: on then off (or off then on), ending where it started.
            let start = row.value as? String ?? ""
            XCTAssertTrue(["On this shelf", "Not on this shelf"].contains(start), "row value \(start)")
            let flipped = start == "On this shelf" ? "Not on this shelf" : "On this shelf"
            row.tap()
            waitUntil(row, "value == %@", flipped, timeout: 30)
            // The shelf write finishes before the row can be tapped again.
            waitUntil(row, "enabled == true", timeout: 30)
            row.tap()
            waitUntil(row, "value == %@", start, timeout: 30)
            waitUntil(row, "enabled == true", timeout: 30)
            app.buttons["shelfPicker.done"].tap()
        }

        XCTContext.runActivity(named: "Replace the cover with the test image") { _ in
            app.element("detail.replaceCover").tap()
            let testImage = app.buttons["cover.testImage"]
            XCTAssertTrue(testImage.waitForExistence(timeout: 10), "test image source (COLOPHON_UITEST_COVER)")
            testImage.tap()
            let replace = app.buttons["cover.replace"]
            XCTAssertTrue(replace.waitForExistence(timeout: 10), "before/after confirmation")
            replace.tap()
            let toast = app.staticTexts["toast.message"]
            let failure = app.element("cover.error")
            let outcome = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                toast.exists || failure.exists
            }, object: nil)], timeout: 60)
            XCTAssertEqual(outcome, .completed, "the upload finished")
            XCTAssertFalse(failure.exists, "upload failed: \(failure.label)")
            XCTAssertEqual(toast.label, "Replaced the cover of “\(book)”.")
            goBack()
            search("")
        }

        XCTContext.runActivity(named: "Create and delete a shelf") { _ in
            app.tabBars.buttons["Shelves"].firstMatch.tap()
            app.element("shelves.new").tap()
            let name = app.textFields["shelfForm.name"]
            XCTAssertTrue(name.waitForExistence(timeout: 10))
            name.typeText(newShelfName)
            // Phase 7: Kobo sync is on and the editor syncs selected shelves, so the form offers it.
            let kobo = app.switches["shelfForm.kobo"]
            XCTAssertTrue(kobo.waitForExistence(timeout: 5), "Sync with Kobo is offered")
            kobo.tap()
            if (kobo.value as? String) != "1" { kobo.switches.firstMatch.tap() }
            waitUntil(kobo, "value == %@", "1")
            app.buttons["shelfForm.save"].tap()
            let created = app.elements("shelf.row").matching(NSPredicate(format: "label BEGINSWITH %@", newShelfName)).firstMatch
            XCTAssertTrue(created.waitForExistence(timeout: 30), "new shelf listed")
            created.press(forDuration: 1.0)
            // Context-menu items carry their titles, not identifiers.
            let delete = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label BEGINSWITH %@", "shelf.delete", "Delete")).firstMatch
            XCTAssertTrue(delete.waitForExistence(timeout: 5), "delete in the context menu")
            delete.tap()
            let confirm = app.buttons["shelf.confirmDelete"].firstMatch
            XCTAssertTrue(confirm.waitForExistence(timeout: 5), "delete confirmation")
            confirm.tap()
            waitUntil(created, "exists == false", timeout: 30)
        }
    }

    // MARK: - Helpers

    private var firstBook: XCUIElement { app.elements("library.book").firstMatch }

    @MainActor
    private func openBook(_ title: String) {
        search(title)
        waitUntil(app.element("library.resultCount"), "label == %@", "1 book")
        firstBook.tap()
        waitUntil(app.element("detail.title"), "label == %@", title)
    }

    @MainActor
    private func goBack() {
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10), "back in the library")
    }

    @MainActor
    private func save() {
        let save = app.buttons["editor.save"]
        waitUntil(save, "enabled == true")
        save.tap()
        // The editor closes once every field is saved and verified.
        waitUntil(save, "exists == false", timeout: 60)
    }

    @MainActor
    private func replaceText(in field: XCUIElement, with text: String) {
        // Tapping the far end puts the insertion point after the last character.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        let current = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 2))
        field.typeText(text)
        waitUntil(field, "value == %@", text)
    }

    @MainActor
    private func scrollEditor(to element: XCUIElement) {
        let window = app.windows.firstMatch
        func visible() -> Bool {
            guard element.exists, element.isHittable else { return false }
            let keyboard = app.keyboards.firstMatch
            let bottom = keyboard.exists ? keyboard.frame.minY : window.frame.maxY - 80
            return element.frame.maxY < bottom && element.frame.minY > window.frame.minY + 100
        }
        var attempts = 0
        while !visible(), attempts < 12 {
            // Short drags, so the target cannot scroll past the top unnoticed.
            let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            start.press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)))
            attempts += 1
        }
        XCTAssertTrue(element.isHittable, "\(element) reachable in the editor")
    }

    @MainActor
    private func waitForToast(_ message: String, timeout: TimeInterval = 30) {
        let toast = app.staticTexts["toast.message"]
        waitUntil(toast, "label == %@", message, timeout: timeout)
    }

    /// Replaces the library search text; an empty string clears it and ends the search.
    @MainActor
    private func search(_ text: String) {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "search field")
        field.tap()
        let clear = field.buttons["Clear text"]
        if clear.exists {
            clear.tap()
        } else if let current = field.value as? String, !current.isEmpty, current != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        if text.isEmpty {
            let close = app.navigationBars.buttons.matching(NSPredicate(format: "label IN %@", ["Close", "Cancel"])).firstMatch
            if close.exists { close.tap() }
            XCTAssertTrue(app.element("library.layoutToggle").waitForExistence(timeout: 10), "search ended")
        } else {
            field.typeText(text)
        }
    }
}
