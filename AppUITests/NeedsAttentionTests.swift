import XCTest

/// The needs-attention queue against the live local test server: switch a rule on, go through
/// it with Skip, Dismiss and a real fix (a publisher, saved through the editor), restore the
/// dismissal, then put the publisher back. scripts/test-ui.sh removes the test publisher
/// afterwards if the run is interrupted (test-server/uitest_cleanup.py).
final class NeedsAttentionTests: XCTestCase {
    private var app: XCUIApplication!
    private let testPublisher = "Colophon UI Test Press"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testRecentlyAddedAttentionCardCollapses() {
        app = XCUIApplication()
        app.launchArguments += ["-ColophonSyntheticBooks", "30"]
        app.launch()
        XCTAssertTrue(app.element("library.resultCount").waitForExistence(timeout: 30), "synthetic library")

        app.openRecentlyAdded()
        let toggle = app.element("recent.attentionToggle")
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "Needs Attention card header")
        waitUntil(toggle, "label CONTAINS %@", "Needs Attention")
        XCTAssertEqual(toggle.value as? String, "Collapsed", "starts collapsed by default")
        XCTAssertFalse(app.element("recent.needsAttention").exists, "queue link hidden while collapsed")
        XCTAssertFalse(app.element("recent.gap.cover").exists, "gap legend hidden while collapsed")

        // Expand reveals the queue link and missing-metadata chips.
        toggle.tap()
        waitUntil(toggle, "value == %@", "Expanded")
        let queueLink = app.element("recent.needsAttention")
        XCTAssertTrue(queueLink.waitForExistence(timeout: 5), "Open Needs Attention link")
        XCTAssertTrue(app.element("recent.gap.cover").exists, "gap legend chips visible")

        // Tapping Open Needs Attention navigates to the queue, and returning keeps it expanded.
        queueLink.tap()
        XCTAssertTrue(app.element("attention.list").waitForExistence(timeout: 10), "opened Needs Attention")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertEqual(toggle.value as? String, "Expanded", "stays expanded after returning")

        // Collapse hides the expanded rows again.
        toggle.tap()
        waitUntil(toggle, "value == %@", "Collapsed")
        waitUntil(app.element("recent.needsAttention"), "exists == false")
        XCTAssertFalse(app.element("recent.gap.cover").exists)
    }

    @MainActor
    func testAutoTagBookDetailAndBatchNeedsAttention() {
        app = XCUIApplication()
        app.launchArguments += ["-ColophonSyntheticBooks", "30"]
        app.launchEnvironment["COLOPHON_UITEST_AUTOTAGS"] = "Science Fiction,Classic Adventure"
        app.launch()
        XCTAssertTrue(app.element("library.resultCount").waitForExistence(timeout: 30), "synthetic library")

        XCTContext.runActivity(named: "Auto-Tag button on Book Detail") { _ in
            app.elements("library.book").firstMatch.tap()
            let autoTag = app.element("detail.autoTag")
            XCTAssertTrue(autoTag.waitForExistence(timeout: 10), "Auto-Tag button on book detail")
            autoTag.tap()

            let chip = app.element("autotag.chip.Classic Adventure")
            XCTAssertTrue(chip.waitForExistence(timeout: 10), "suggested tag chip")
            let apply = app.buttons["autotag.apply"]
            XCTAssertTrue(apply.exists)
            let beforeLabel = apply.label
            chip.tap()
            waitUntil(apply, "label != %@", beforeLabel)
            app.buttons["autotag.cancel"].tap()
            waitUntil(apply, "exists == false")
        }

        XCTContext.runActivity(named: "Needs Attention batch Auto-Tag and 1-by-1 flow") { _ in
            app.tabBars.buttons["Settings"].tap()
            app.element("settings.needsAttention").tap()
            XCTAssertTrue(app.element("attention.list").waitForExistence(timeout: 10))

            let batchButton = app.element("attention.autoTagAll")
            XCTAssertTrue(batchButton.waitForExistence(timeout: 10), "Auto-Tag Untagged Books on Needs Attention")
            batchButton.tap()
            let batchApply = app.buttons["batchAutotag.apply"]
            XCTAssertTrue(batchApply.waitForExistence(timeout: 15), "batch review ready to save")
            XCTAssertTrue(batchApply.label.contains("Save Tags"), batchApply.label)
            app.buttons["batchAutotag.close"].tap()
            waitUntil(batchApply, "exists == false")

            // Inside the No Tags rule: both Auto-Tag All and Fix One by One are present.
            let noTagsRule = app.element("attention.rule.noTags")
            XCTAssertTrue(noTagsRule.waitForExistence(timeout: 10))
            noTagsRule.tap()
            XCTAssertTrue(app.element("attention.rule.autoTagAll").waitForExistence(timeout: 10), "Auto-Tag All in No Tags rule")
            let fixOneByOne = app.buttons["attention.fix"]
            XCTAssertTrue(fixOneByOne.exists, "Fix One by One still present")
            fixOneByOne.tap()
            XCTAssertTrue(app.buttons["fix.autoTag"].waitForExistence(timeout: 10), "Auto-Tag in 1-by-1 fix flow")
            app.buttons["fix.done"].tap()
        }
    }

    @MainActor
    func testFixSkipDismiss() throws {
        guard let account = TestServerAccount.fromEnvironment else {
            throw XCTSkip("Run through scripts/test-ui.sh to provide the test server and account.")
        }
        app = XCUIApplication()
        app.launch()
        app.openLibraryList(account)

        XCTContext.runActivity(named: "Recently Added collapsible Needs Attention card") { _ in
            app.openRecentlyAdded()
            let toggle = app.element("recent.attentionToggle")
            XCTAssertTrue(toggle.waitForExistence(timeout: 10), "Needs Attention card header")
            waitUntil(toggle, "label CONTAINS %@", "book")
            // Ensure we start collapsed, then verify expand and collapse.
            if toggle.value as? String == "Expanded" {
                toggle.tap()
                waitUntil(toggle, "value == %@", "Collapsed")
            }
            XCTAssertEqual(toggle.value as? String, "Collapsed")
            XCTAssertFalse(app.element("recent.needsAttention").exists, "queue link hidden while collapsed")
            XCTAssertFalse(app.element("recent.gap.cover").exists, "gap legend hidden while collapsed")

            toggle.tap()
            waitUntil(toggle, "value == %@", "Expanded")
            XCTAssertTrue(app.element("recent.needsAttention").waitForExistence(timeout: 5), "Needs Attention entry")
            XCTAssertTrue(app.element("recent.gap.cover").exists, "gap indicators link to their rules")

            toggle.tap()
            waitUntil(toggle, "value == %@", "Collapsed")
            waitUntil(app.element("recent.needsAttention"), "exists == false")
        }

        XCTContext.runActivity(named: "Switch on No Publisher from Settings") { _ in
            app.tabBars.buttons["Settings"].tap()
            app.element("settings.needsAttention").tap()
            XCTAssertTrue(app.element("attention.list").waitForExistence(timeout: 10))
            let toggle = revealRuleSwitch("noPublisher")
            if toggle.value as? String != "1" { flip(toggle) }
            waitUntil(toggle, "value == %@", "1")
            app.navigationBars.buttons.element(boundBy: 0).tap()
            let rule = app.element("attention.rule.noPublisher")
            var attempts = 0
            while !(rule.exists && rule.isHittable), attempts < 6 {
                app.element("attention.list").swipeDown(velocity: .fast)
                attempts += 1
            }
            XCTAssertTrue(rule.isHittable, "rule listed once switched on")
            rule.tap()
        }

        var dismissedTitle = ""
        var fixedTitle = ""
        XCTContext.runActivity(named: "Skip, Dismiss, then fix one") { _ in
            let fix = app.buttons["attention.fix"]
            XCTAssertTrue(fix.waitForExistence(timeout: 15), "fix button")
            fix.tap()
            let title = app.element("fix.title")
            XCTAssertTrue(title.waitForExistence(timeout: 10), "first book")
            let first = title.label
            app.buttons["fix.skip"].tap()
            waitUntil(title, "label != %@", first)
            dismissedTitle = title.label
            app.buttons["fix.dismiss"].tap()
            waitUntil(title, "label != %@", dismissedTitle)
            waitUntil(app.element("fix.progress"), "label CONTAINS %@", "1 dismissed · 1 skipped")
            fixedTitle = title.label

            app.buttons["fix.edit"].tap()
            XCTAssertTrue(app.textFields["editor.title"].waitForExistence(timeout: 20), "editor loaded")
            let publisher = app.textFields["editor.publisher"]
            var attempts = 0
            while !(publisher.exists && publisher.isHittable), attempts < 10 {
                app.element("editor.form").swipeUp(velocity: .slow)
                attempts += 1
            }
            app.replaceText(in: publisher, with: testPublisher)
            let save = app.buttons["editor.save"]
            waitUntil(save, "enabled == true")
            save.tap()
            waitUntil(save, "exists == false", timeout: 60)
            XCTAssertTrue(app.element("fix.fixedBanner").waitForExistence(timeout: 30), "the fixed book left the queue")
            // The next book loads after the banner appears.
            XCTAssertTrue(title.waitForExistence(timeout: 15), "next book loaded")
            XCTAssertNotEqual(title.label, fixedTitle, "moved on")
            XCTAssertTrue(app.element("fix.progress").label.contains("1 fixed"), app.element("fix.progress").label)
            app.buttons["fix.done"].tap()
        }

        XCTContext.runActivity(named: "Restore the dismissed book") { _ in
            let dismissed = app.element("attention.dismissed")
            XCTAssertTrue(dismissed.waitForExistence(timeout: 10), "Dismissed link")
            dismissed.tap()
            let restore = app.buttons.matching(identifier: "attention.restore")
                .matching(NSPredicate(format: "label == %@", "Restore \(dismissedTitle) to the queue")).firstMatch
            XCTAssertTrue(restore.waitForExistence(timeout: 10), "the dismissed book is listed")
            restore.tap()
            waitUntil(restore, "exists == false")
            // Leave no dismissals behind (from this or an interrupted earlier run).
            let any = app.buttons.matching(identifier: "attention.restore").firstMatch
            var attempts = 0
            while any.exists, attempts < 20 {
                any.tap()
                attempts += 1
            }
        }

        XCTContext.runActivity(named: "Switch the rule off again") { _ in
            var backs = 0
            while !app.element("attention.list").exists, backs < 3 {
                app.navigationBars.buttons.element(boundBy: 0).tap()
                _ = app.element("attention.list").waitForExistence(timeout: 2)
                backs += 1
            }
            if !app.element("attention.list").exists {
                app.element("settings.needsAttention").tap()
            }
            XCTAssertTrue(app.element("attention.list").waitForExistence(timeout: 5))
            let toggle = revealRuleSwitch("noPublisher")
            flip(toggle)
            waitUntil(toggle, "value == %@", "0")
        }

        XCTContext.runActivity(named: "Put the publisher back") { _ in
            app.openLibraryRoot()
            app.searchLibrary(fixedTitle)
            waitUntil(app.element("library.resultCount"), "label == %@", "1 book")
            app.elements("library.book").firstMatch.tap()
            waitUntil(app.element("detail.publisher"), "label CONTAINS %@", testPublisher, timeout: 20)
            app.element("detail.edit").tap()
            XCTAssertTrue(app.textFields["editor.title"].waitForExistence(timeout: 20), "editor loaded")
            let field = app.textFields["editor.publisher"]
            var attempts = 0
            while !(field.exists && field.isHittable), attempts < 10 {
                app.element("editor.form").swipeUp(velocity: .slow)
                attempts += 1
            }
            app.replaceText(in: field, with: "")
            let save = app.buttons["editor.save"]
            waitUntil(save, "enabled == true")
            save.tap()
            waitUntil(save, "exists == false", timeout: 60)
            waitUntil(app.element("detail.publisher"), "exists == false", timeout: 30)
        }
    }

    /// Opens "Choose Rules" and scrolls to a rule's switch.
    @MainActor
    private func revealRuleSwitch(_ rule: String) -> XCUIElement {
        app.element("attention.chooseRules").tap()
        let toggle = app.switches["attention.toggle.\(rule)"]
        XCTAssertTrue(app.element("attention.rulesList").waitForExistence(timeout: 5), "rules screen")
        var attempts = 0
        while !(toggle.exists && toggle.isHittable), attempts < 6 {
            app.element("attention.rulesList").swipeUp(velocity: .slow)
            attempts += 1
        }
        XCTAssertTrue(toggle.isHittable, "rule switch \(rule)")
        return toggle
    }

    /// Taps a toggle row's switch (at its trailing edge).
    @MainActor
    private func flip(_ toggle: XCUIElement) {
        // The switch itself sits at the trailing edge of the row-wide element.
        let inner = toggle.switches.firstMatch
        if inner.exists { inner.tap() } else { toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
    }
}
