import UIKit
import UploadKit
import XCTest

/// Whether a book's content can make the reader reach the network. The test builds an EPUB whose
/// page references "remote" resources of every kind (an image, a stylesheet and its `@import`, a
/// web font, a script, an inline script that loads an image, an iframe, a meta refresh) and a link,
/// all on a loopback HTTP server in the test runner standing in for a remote host, so nothing
/// leaves the machine. The reader opens the book in the synthetic library (no CWA server) and the
/// server records what arrives. A PDF with a link annotation is checked the same way.
final class ReaderRemoteContentTests: XCTestCase {
    private var server: LoopbackHTTPServer!

    /// Every path the book's page references, by kind.
    static let resourcePaths = ["/remote-image.png", "/remote-style.css", "/remote-import.css", "/remote-font.woff2",
                                "/remote-script.js", "/inline-script-image.png", "/remote-frame.html", "/remote-refresh.html"]

    override func setUpWithError() throws {
        continueAfterFailure = false
        server = try LoopbackHTTPServer()
        XCTAssertNotEqual(server.port, 0, "loopback server")
    }

    override func tearDown() {
        XCUIApplication(bundleIdentifier: "com.apple.mobilesafari").terminate()
        super.tearDown()
    }

    // MARK: - Tests

    /// The reader as it would be without `ReaderContentPolicy` (debug switch): records what an
    /// unprotected book page loads. A measurement for the report, so it asserts only that the book
    /// opened and attaches the requests.
    @MainActor
    func testBaselineWithoutThePolicyIsRecorded() {
        let app = launch(book: epub(), format: "EPUB", extraArguments: ["-ColophonReaderAllowsRemoteContent", "YES"])
        waitForPage(app)
        waitForRequests(seconds: 6)
        record("baseline-without-policy")
    }

    /// With the policy (the default), opening the book requests nothing from the remote host,
    /// including after the page's meta refresh would have fired.
    @MainActor
    func testBookContentLoadsNothingRemote() {
        let app = launch(book: epub(), format: "EPUB")
        waitForPage(app)
        waitForRequests(seconds: 6)
        record("with-policy")
        XCTAssertEqual(server.paths, [], "the book's page reached the remote host")
        XCTAssertTrue(app.webViews.staticTexts["Remote content test"].exists, "still on the book's own page")

        // Readium's own scripts are not the book's: pagination still works and reports progress.
        let debug = app.element("reader.debug")
        XCTAssertTrue(debug.waitForExistence(timeout: 5), "reader debug line")
        app.webViews.firstMatch.swipeLeft()
        let moved = NSPredicate { _, _ in !(debug.label.contains("percent=0|") || debug.label.contains("percent=-1|")) }
        let progressed = XCTNSPredicateExpectation(predicate: moved, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [progressed], timeout: 10), .completed,
                       "turning the page moved the position (\(debug.label))")
        XCTAssertEqual(server.paths, [], "turning the page reached the remote host")
    }

    /// A link the reader taps opens in Safari, outside the reader, and only after the tap.
    @MainActor
    func testTappedLinkOpensInSafari() {
        let app = launch(book: epub(), format: "EPUB")
        waitForPage(app)
        waitForRequests(seconds: 2)
        XCTAssertEqual(server.paths, [], "nothing before the tap")
        let link = app.webViews.links["Remote link"]
        XCTAssertTrue(link.waitForExistence(timeout: 5), "the link")
        link.tap()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 20), "Safari opened the link")
        record("after-link-tap")
        XCTAssertFalse(server.paths.contains { Self.resourcePaths.contains($0) }, "no book resource was loaded")
        // Back in Colophon, the reader is still on the book's own page (the link did not navigate it).
        app.activate()
        XCTAssertTrue(app.webViews.staticTexts["Remote content test"].waitForExistence(timeout: 10), "still on the book")
    }

    /// A PDF's link annotation opens in Safari after the tap; opening the PDF requests nothing.
    @MainActor
    func testPDFLinkOpensInSafari() {
        let app = launch(book: pdf(), format: "PDF")
        XCTAssertTrue(app.element("reader.content").waitForExistence(timeout: 30), "the PDF opened")
        waitForRequests(seconds: 3)
        XCTAssertEqual(server.paths, [], "opening the PDF requested nothing")
        // The link covers the middle of the page.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 20), "Safari opened the PDF's link")
        record("pdf-after-link-tap")
    }

    // MARK: - Helpers

    @MainActor
    private func launch(book: Data, format: String, extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-ColophonSyntheticBooks", "5"] + extraArguments
        app.launchEnvironment["COLOPHON_UITEST_READER_BOOK"] = book.base64EncodedString()
        app.launchEnvironment["COLOPHON_UITEST_READER_FORMAT"] = format
        app.launchEnvironment["COLOPHON_UITEST_READER_DEBUG"] = "1"
        app.launch()
        return app
    }

    @MainActor
    private func waitForPage(_ app: XCUIApplication) {
        let text = app.webViews.staticTexts["Remote content test"]
        if !text.waitForExistence(timeout: 30) {
            XCTFail("the book's page did not appear; reader error: \(app.element("reader.error").exists)")
        }
    }

    private func waitForRequests(seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func record(_ name: String) {
        let text = server.requests.joined(separator: "\n")
        print("ReaderRemoteContentTests \(name): \(server.requests)")
        let attachment = XCTAttachment(string: text.isEmpty ? "(no requests)" : text)
        attachment.name = "requests-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// One reflowable page that references every kind of remote resource.
    private func epub() -> Data {
        let base = server.url("")
        let page = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Remote content test</title>
        <meta http-equiv="refresh" content="3;url=\(base)/remote-refresh.html"/>
        <link rel="stylesheet" type="text/css" href="\(base)/remote-style.css"/>
        <style type="text/css">@import url("\(base)/remote-import.css");</style>
        <style type="text/css">@font-face { font-family: "Remote"; src: url("\(base)/remote-font.woff2") format("woff2"); }
        p.font { font-family: "Remote", serif; }</style>
        <script type="text/javascript" src="\(base)/remote-script.js"></script>
        <script type="text/javascript">new Image().src = "\(base)/inline-script-image.png";</script>
        </head><body>
        <h1>Remote content test</h1>
        <p><a href="\(base)/remote-link.html">Remote link</a></p>
        <p class="font">Text in a remote font.</p>
        <p><img src="\(base)/remote-image.png" alt="Remote image" width="40" height="40"/></p>
        <iframe src="\(base)/remote-frame.html" width="100" height="40"></iframe>
        \((1...60).map { "<p>Filler paragraph \($0), so the chapter has several pages to turn through.</p>" }.joined(separator: "\n"))
        </body></html>
        """
        let container = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """
        let opf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="id">urn:uuid:7d3f4a52-6a8e-4f0e-9a51-reader-remote</dc:identifier>
            <dc:title>Remote content test</dc:title><dc:creator>Colophon</dc:creator><dc:language>en</dc:language>
            <meta property="dcterms:modified">2026-01-01T00:00:00Z</meta>
          </metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="text" href="text.xhtml" media-type="application/xhtml+xml" properties="remote-resources scripted"/>
          </manifest>
          <spine><itemref idref="text"/></spine>
        </package>
        """
        let nav = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head>
        <body><nav epub:type="toc"><ol><li><a href="text.xhtml">Remote content test</a></li></ol></nav></body></html>
        """
        return StoredZip.make([
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data(container.utf8)),
            ("OEBPS/content.opf", Data(opf.utf8)),
            ("OEBPS/nav.xhtml", Data(nav.utf8)),
            ("OEBPS/text.xhtml", Data(page.utf8)),
        ])
    }

    /// One page with a link annotation over its middle.
    private func pdf() -> Data {
        let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let link = URL(string: server.url("/pdf-link.html"))!
        return UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            let area = bounds.insetBy(dx: 60, dy: 200)
            UIColor.systemBlue.withAlphaComponent(0.2).setFill()
            UIRectFill(area)
            ("Remote link" as NSString).draw(at: CGPoint(x: area.minX + 20, y: area.midY),
                                             withAttributes: [.font: UIFont.systemFont(ofSize: 36)])
            context.setURL(link, for: area)
        }
    }
}
