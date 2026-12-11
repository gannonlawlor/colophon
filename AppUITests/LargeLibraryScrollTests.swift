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
