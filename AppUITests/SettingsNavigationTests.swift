import XCTest

/// Verifies the reorganized Settings sub-screens and Kobo position-sync mode picker on the
/// synthetic library (no server, no login).
final class SettingsNavigationTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testSettingsSubScreensAndKoboSyncMode() {
        let app = XCUIApplication()
        app.launchArguments += ["-ColophonSyntheticBooks", "30"]
        app.launch()
        XCTAssertTrue(app.element("library.resultCount").waitForExistence(timeout: 30), "synthetic library")

        XCTContext.runActivity(named: "Kobo Sync sub-screen exposes position-sync mode options") { _ in
            app.openSettingsSection("settings.kobo", title: "Kobo Sync")
            XCTAssertTrue(app.switches["settings.reading.koboSync"].waitForExistence(timeout: 5), "Kobo sync toggle")
            let modePicker = app.element("settings.reading.syncMode")
            XCTAssertTrue(modePicker.waitForExistence(timeout: 5), "Update Position picker")
            XCTAssertTrue(app.element("settings.reading.koboStatus").exists, "Kobo status")
            XCTAssertTrue(app.switches["settings.reading.preferKEPUB"].exists, "Download Kobo Edition toggle")

            modePicker.tap()
            let onClose = app.buttons["When Closing Book or App"]
            XCTAssertTrue(onClose.waitForExistence(timeout: 5), "On Close option")
            onClose.tap()

            // Return to root and confirm the summary reflects the chosen mode.
            app.openSettingsRoot()
            let koboRow = app.element("settings.kobo")
            for _ in 0..<4 where !(koboRow.exists && koboRow.isHittable) { app.swipeUp() }
            XCTAssertTrue(koboRow.label.contains("On Close"), "root summary shows On Close: \(koboRow.label)")
        }

        XCTContext.runActivity(named: "Offline & Storage sub-screen holds offline covers and downloaded books") { _ in
            app.openSettingsSection("settings.offlineStorage", title: "Offline & Storage")
            XCTAssertTrue(app.switches["offline.keepCovers"].waitForExistence(timeout: 5), "Keep Covers Offline")
            XCTAssertTrue(app.element("offline.usage").exists, "Offline covers usage")
            let downloaded = app.element("settings.reading.downloaded")
            for _ in 0..<4 where !(downloaded.exists && downloaded.isHittable) { app.swipeUp() }
            XCTAssertTrue(downloaded.exists, "Downloaded books row")
        }

        XCTContext.runActivity(named: "Server & Editing sub-screen holds server features") { _ in
            app.openSettingsSection("settings.serverAndEditing", title: "Server & Editing")
            XCTAssertTrue(app.element("settings.serverFeatures").waitForExistence(timeout: 5), "Server Features")
        }

        XCTContext.runActivity(named: "Diagnostics sub-screen holds export and sign-in diagnostics") { _ in
            app.openSettingsSection("settings.diagnostics", title: "Diagnostics")
            XCTAssertTrue(app.element("settings.exportDiagnostics").waitForExistence(timeout: 5), "Export Diagnostics")
            XCTAssertTrue(app.element("settings.crashReportCount").exists, "Crash report count")
        }
    }
}
