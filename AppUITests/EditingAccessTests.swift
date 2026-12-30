import XCTest

/// Settings → Editing on an untested server version, against the live local test server. The test
/// server runs the tested version (4.0.8), so the app is launched with
/// `COLOPHON_UITEST_UNTESTED_VERSION=1`, which makes it treat that version as untested (debug
/// builds only). Then: write controls are off with the reason, Settings → Editing explains why,
/// turning editing on runs the real write self-check against the server, writes work, one
/// reversible change (mark read, mark unread), and editing is turned off again.
///
/// The self-check changes and restores one book's series number; `test-server/uitest_cleanup.py`
/// puts it back if a run is interrupted mid-check, and marks the book unread again. Reuses the
/// stored session (signs in only when the app starts signed out).
final class EditingAccessTests: XCTestCase {
    private var app: XCUIApplication!
    private let book = "The war of the worlds"
    private static let version = ProcessInfo.processInfo.environment["COLOPHON_UITEST_VERSION"].flatMap { $0.isEmpty ? nil : $0 } ?? "4.0.8"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testTurnOnEditingForAnUntestedVersion() throws {
        guard let account = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }
        app = XCUIApplication()
        app.launchEnvironment["COLOPHON_UITEST_UNTESTED_VERSION"] = "1"
        app.launch()
        app.openLibraryList(account)

        XCTContext.runActivity(named: "Start read-only (turn off a grant an interrupted run left)") { _ in
            app.openSettingsSection("settings.serverAndEditing", title: "Server & Editing")
            let on = app.element("settings.editingOn")
            let off = app.element("settings.editingOff")
            waitUntilEither(on, off, "the Editing section once the server's version is read")
            if on.exists {
                turnOffEditing()
            }
        }

        XCTContext.runActivity(named: "A book's write controls are off, with the reason") { _ in
            openBook()
            let reason = app.element("detail.writeBlocked")
            XCTAssertTrue(reason.waitForExistence(timeout: 20), "the reason is shown")
            XCTAssertTrue(reason.label.contains("hasn’t been tested with CWA \(Self.version)"), reason.label)
            XCTAssertTrue(reason.label.contains("Settings"), "says where to turn editing on: \(reason.label)")
            XCTAssertFalse(app.buttons["detail.toggleRead"].isEnabled, "Mark Read is off")
            app.openBookMenu()
            XCTAssertFalse(app.bookMenuItem("detail.edit", title: "Edit Metadata…").isEnabled, "Edit is off")
            app.dismissLibraryMenu()
        }

        XCTContext.runActivity(named: "Settings → Server & Editing explains and turns editing on") { _ in
            app.openSettingsSection("settings.serverAndEditing", title: "Server & Editing")
            let off = app.element("settings.editingOff")
            XCTAssertTrue(off.waitForExistence(timeout: 10), "editing is off")
            XCTAssertTrue(off.label.contains(Self.version), off.label)
            let explanation = app.element("settings.editingExplanation")
            XCTAssertTrue(explanation.waitForExistence(timeout: 5), "the section explains the check")
            XCTAssertTrue(explanation.label.contains("one small change to a book and undoes it"), explanation.label)

            let turnOn = app.buttons["settings.turnOnEditing"]
            for _ in 0..<4 where !turnOn.isHittable { app.swipeUp() }
            turnOn.tap()

            let plan = app.element("selfCheck.explanation")
            XCTAssertTrue(plan.waitForExistence(timeout: 10), "the check is explained before it runs")
            XCTAssertTrue(plan.label.contains("“Pride and Prejudice”"), "the oldest book without a series: \(plan.label)")
            XCTAssertTrue(plan.label.contains("not shown anywhere"), plan.label)
            app.buttons["selfCheck.run"].tap()

            let result = app.element("selfCheck.result")
            XCTAssertTrue(result.waitForExistence(timeout: 90), "the check finished")
            let passed = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "The check passed")).firstMatch
            XCTAssertTrue(passed.waitForExistence(timeout: 5),
                          "the self-check passed against the server: \(app.staticTexts.allElementsBoundByIndex.map(\.label))")
            app.navigationBars.buttons["Done"].tap()
            XCTAssertTrue(app.element("settings.editingOn").waitForExistence(timeout: 10), "editing is on")
            XCTAssertTrue(app.element("settings.editingOn").label.contains(Self.version))
        }

        XCTContext.runActivity(named: "Writes work: mark read and unread again") { _ in
            openBook()
            XCTAssertFalse(app.element("detail.writeBlocked").exists, "no reason shown")
            app.openBookMenu()
            XCTAssertTrue(app.bookMenuItem("detail.edit", title: "Edit Metadata…").isEnabled, "Edit is on")
            app.dismissLibraryMenu()
            let toggle = app.buttons["detail.toggleRead"]
            waitUntil(toggle, "enabled == true")
            XCTAssertEqual(toggle.label, "Mark Read", "starts unread")
            toggle.tap()
            waitUntil(toggle, "label == %@", "Mark Unread", timeout: 30)
            waitUntil(toggle, "enabled == true", timeout: 30)
            toggle.tap()
            waitUntil(toggle, "label == %@", "Mark Read", timeout: 30)
            waitUntil(toggle, "enabled == true", timeout: 30)
        }

        XCTContext.runActivity(named: "Turn editing off again") { _ in
            app.openSettingsSection("settings.serverAndEditing", title: "Server & Editing")
            turnOffEditing()
            openBook()
            XCTAssertTrue(app.element("detail.writeBlocked").waitForExistence(timeout: 10), "read-only again")
            XCTAssertFalse(app.buttons["detail.toggleRead"].isEnabled)
        }
    }

    // MARK: - Helpers

    @MainActor
    private func openBook() {
        app.openLibraryRoot()
        app.searchLibrary(book)
        waitUntil(app.element("library.resultCount"), "label == %@", "1 book")
        app.elements("library.book").firstMatch.tap()
        waitUntil(app.element("detail.title"), "label == %@", book)
    }

    /// From the Settings root: Turn Off Editing, confirmed.
    @MainActor
    private func turnOffEditing() {
        let off = app.buttons["settings.turnOffEditing"]
        for _ in 0..<4 where !off.isHittable { app.swipeUp() }
        off.tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@", "Turn Off Editing"))
            .matching(NSPredicate(format: "identifier != %@", "settings.turnOffEditing")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "confirmation")
        confirm.tap()
        XCTAssertTrue(app.element("settings.editingOff").waitForExistence(timeout: 10), "editing is off")
    }

    @MainActor
    private func waitUntilEither(_ first: XCUIElement, _ second: XCUIElement, _ message: String) {
        let either = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in first.exists || second.exists }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [either], timeout: 60), .completed, message)
    }
}
