import XCTest

/// Settings → Diagnostics on the synthetic library (no server, no login): the section shows the
/// stored report count, Export Diagnostics shows the whole file, and the file names no host.
final class DiagnosticsExportTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testExportPreviewIsRedacted() {
        let app = XCUIApplication()
        app.launchArguments += ["-ColophonSyntheticBooks", "30"]
        app.launch()
        XCTAssertTrue(app.element("library.resultCount").waitForExistence(timeout: 30), "synthetic library")
        app.tabBars.buttons["Settings"].tap()

        let export = app.element("settings.exportDiagnostics")
        for _ in 0..<8 where !export.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(export.isHittable, "Export Diagnostics is in Settings")
        XCTAssertEqual(app.element("settings.crashReportCount").label.contains("None"), true,
                       "no MetricKit reports in synthetic mode")
        export.tap()

        let preview = app.element("diagnostics.preview")
        XCTAssertTrue(preview.waitForExistence(timeout: 30), "the preview shows the file")
        XCTAssertTrue(app.element("diagnostics.share").exists, "Share is offered once the file is ready")
        let text = preview.label
        let attachment = XCTAttachment(string: text)
        attachment.name = "diagnostics-export.json"
        attachment.lifetime = .keepAlways
        add(attachment)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "diagnostics-preview"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        XCTAssertTrue(text.contains("colophon-diagnostics/1"))
        XCTAssertTrue(text.contains("host-1"), "the synthetic account's address is a placeholder")
        XCTAssertFalse(text.contains("127.0.0.1"))
        XCTAssertFalse(text.lowercased().contains("\"synthetic\""), "the synthetic account's user name")

        app.element("diagnostics.done").tap()
        XCTAssertTrue(export.waitForExistence(timeout: 5))
    }
}
