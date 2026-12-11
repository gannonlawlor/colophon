import XCTest

/// Scrolling a synthetic library (debug launch argument; no server, no login): 5,000 books, or
/// `TEST_RUNNER_COLOPHON_PERF_BOOKS` when set. Reports hitch metrics for the grid and the list;
/// the numbers go in docs/PERFORMANCE.md.
final class LargeLibraryScrollTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testScrollGrid() {
        measureScrolling(layout: "library.grid")
    }

    @MainActor
    func testScrollList() {
        measureScrolling(layout: "library.list")
    }

    /// Late frames while the library is flung, from the app's own display link (debug overlay):
    /// the simulator reports no hitch metrics, so this is the coarse check that the main thread
    /// is not blocked while scrolling. The numbers go in docs/PERFORMANCE.md.
    @MainActor
    func testFrameGapsWhileFlinging() {
        let app = XCUIApplication()
        app.launchArguments += ["-ColophonSyntheticBooks", "\(Self.books)", "-ColophonFrameGapMonitor", "YES"]
        app.launch()
        XCTAssertTrue(app.element("library.resultCount").waitForExistence(timeout: 120), "synthetic library")
        let gaps = app.buttons["debug.frameGaps"]
        XCTAssertTrue(gaps.waitForExistence(timeout: 10), "the frame gap overlay")
        for layout in ["library.grid", "library.list"] {
            if !app.element(layout).exists { app.element("library.layoutToggle").tap() }
            let collection = app.element(layout)
            XCTAssertTrue(collection.waitForExistence(timeout: 10), layout)
            collection.swipeUp(velocity: .fast)   // first cells and covers, not counted
            gaps.tap()
            for step in 0..<16 {
                if step < 12 { collection.swipeUp(velocity: .fast) } else { collection.swipeDown(velocity: .fast) }
                print("FRAMEGAPS-STEP layout=\(layout) step=\(step) \(gaps.label)")
            }
            Thread.sleep(forTimeInterval: 1.5)    // the overlay publishes twice a second
            let summary = gaps.label
            var values: [String: Int] = [:]
            for pair in summary.split(separator: ";") {
                let parts = pair.split(separator: "=")
                if parts.count == 2, let value = Int(parts[1]) { values[String(parts[0])] = value }
            }
            print("FRAMEGAPS books=\(Self.books) layout=\(layout) \(summary)")
            let frames = values["frames"] ?? 0
            XCTAssertGreaterThan(frames, 300, "frames were counted: \(summary)")
            // Gross stalls only: a quarter of a second without a frame is a visible freeze anywhere.
            // Known defect (docs/PERFORMANCE.md "List layout stalls"): in the list layout SwiftUI's
            // `List` walks every row again whenever the list is invalidated, 1–2 s at 20,000 books
            // in a debug build. Expected to fail there until that is fixed; the grid must pass.
            if layout == "library.list" {
                XCTExpectFailure("List layout stalls at large sizes", strict: false)
            }
            XCTAssertLessThan(values["worstMs"] ?? .max, 250, "\(layout): \(summary)")
            XCTAssertLessThan((values["late"] ?? .max) * 20, frames, "\(layout): fewer than 5 % late frames: \(summary)")
        }
    }

    private static let books = Int(ProcessInfo.processInfo.environment["COLOPHON_PERF_BOOKS"] ?? "") ?? 5000

    @MainActor
    private func measureScrolling(layout: String) {
        let app = XCUIApplication()
        app.launchArguments += ["-ColophonSyntheticBooks", "\(Self.books)"]
        app.launch()
        let count = app.element("library.resultCount")
        XCTAssertTrue(count.waitForExistence(timeout: 60), "synthetic library")
        if !app.element(layout).exists {
            app.element("library.layoutToggle").tap()
        }
        let collection = app.element(layout)
        XCTAssertTrue(collection.waitForExistence(timeout: 10))

        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTOSSignpostMetric.scrollDecelerationMetric], options: options) {
            // Each iteration continues further down the library.
            for _ in 0..<4 {
                collection.swipeUp(velocity: .fast)
            }
        }
        XCTAssertGreaterThan(app.elements("library.book").count, 0)
    }
}
