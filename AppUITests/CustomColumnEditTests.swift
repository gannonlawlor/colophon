import XCTest

/// Phase 5 custom columns against the live local test server: Dracula has a value in every
/// seeded column (test-server/seed.py). Detail shows them formatted; the editor changes an
/// integer and a yes/no column through the save pipeline, then puts both back.
final class CustomColumnEditTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testEditCustomColumnsAndRestore() throws {
        guard let account = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }
        app = XCUIApplication()
        app.launch()
        app.openLibraryList(account)

        XCTContext.runActivity(named: "Detail shows the columns formatted") { _ in
            app.searchLibrary("Dracula")
            waitUntil(app.element("library.resultCount"), "label == %@", "1 book")
            app.elements("library.book").firstMatch.tap()
            waitUntil(app.element("detail.title"), "label == %@", "Dracula")
            let rating = app.element("detail.column.8")
            scrollDetail(to: rating)
            XCTAssertTrue(rating.label.contains("★★★★½"), rating.label)
            XCTAssertTrue(app.element("detail.column.4").label.contains("Yes"), app.element("detail.column.4").label)
            XCTAssertTrue(app.element("detail.column.3").label.contains("Horror, Epistolary"), app.element("detail.column.3").label)
            XCTAssertTrue(app.element("detail.column.2").label.contains("2"), app.element("detail.column.2").label)
        }

        XCTContext.runActivity(named: "Change Times Read and Finished") { _ in
            edit(timesRead: "3", finished: "No")
            waitUntil(app.element("detail.column.2"), "label CONTAINS %@", "3", timeout: 30)
            waitUntil(app.element("detail.column.4"), "label CONTAINS %@", "No")
        }

        XCTContext.runActivity(named: "Put them back") { _ in
            edit(timesRead: "2", finished: "Yes")
            waitUntil(app.element("detail.column.2"), "label CONTAINS %@", "2", timeout: 30)
            waitUntil(app.element("detail.column.4"), "label CONTAINS %@", "Yes")
        }
    }

    @MainActor
    private func edit(timesRead: String, finished: String) {
        app.chooseInBookMenu("detail.edit", title: "Edit Metadata…")
        XCTAssertTrue(app.textFields["editor.title"].waitForExistence(timeout: 20), "editor loaded")
        let count = app.textFields["editor.column.2"]
        scrollEditor(to: count)
        app.replaceText(in: count, with: timesRead)
        let finishedControl = app.segmentedControls["editor.column.4"]
        scrollEditor(to: finishedControl)
        let segment = finishedControl.buttons[finished]
        segment.tap()
        if !segment.isSelected { segment.tap() } // the first tap can only end the number field's editing
        waitUntil(segment, "selected == true")
        let save = app.buttons["editor.save"]
        waitUntil(save, "enabled == true")
        save.tap()
        waitUntil(save, "exists == false", timeout: 60)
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
        while !visible(), attempts < 25 {
            let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            start.press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)))
            attempts += 1
        }
        XCTAssertTrue(visible(), "scrolled to \(element)")
    }

    @MainActor
    private func scrollDetail(to element: XCUIElement) {
        var attempts = 0
        while !(element.exists && element.isHittable), attempts < 15 {
            app.swipeUp()
            attempts += 1
        }
        XCTAssertTrue(element.exists, "detail shows \(element)")
    }
}
