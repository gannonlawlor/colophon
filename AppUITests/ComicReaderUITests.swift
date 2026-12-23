import UIKit
import UploadKit
import XCTest
import zlib

/// Offline UI tests for CBZ and CBR comic reading: opens real CBZ and RAR4 CBR archives via the
/// debug test-book hook, verifies page turning, page indicators, Pages sheet, and Comic Settings.
final class ComicReaderUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testCBZReadingPagesAndComicSettings() {
        let cbz = StoredZip.make([
            ("001.png", pagePNG(label: "COVER", color: .systemIndigo)),
            ("002.png", pagePNG(label: "PAGE 2", color: .systemTeal)),
            ("003.png", pagePNG(label: "PAGE 3", color: .systemOrange)),
            ("ComicInfo.xml", Data("""
            <?xml version="1.0" encoding="utf-8"?>
            <ComicInfo>
              <Title>Colophon Issue 1</Title>
              <Pages>
                <Page Image="0" Type="FrontCover"/>
                <Page Image="1" Type="Story"/>
              </Pages>
            </ComicInfo>
            """.utf8)),
        ])

        let app = launch(book: cbz, format: "CBZ")
        XCTAssertTrue(app.element("reader.content").waitForExistence(timeout: 30), "CBZ reader opened")
        XCTAssertFalse(app.element("reader.error").exists, "no reader error")
        XCTAssertTrue(app.staticTexts["Page 1 of 3"].waitForExistence(timeout: 10), "shows Page 1 of 3")
        XCTAssertEqual(app.element("reader.percent").label, "0%")

        // Swipe forward to Page 2 and Page 3 (100%).
        app.element("reader.content").swipeLeft()
        XCTAssertTrue(app.staticTexts["Page 2 of 3"].waitForExistence(timeout: 10), "advanced to Page 2 of 3")
        app.element("reader.content").swipeLeft()
        XCTAssertTrue(app.staticTexts["Page 3 of 3"].waitForExistence(timeout: 10), "advanced to Page 3 of 3")
        XCTAssertEqual(app.element("reader.percent").label, "100%")

        // Open Pages sheet from the menu and jump back to Page 1.
        let more = app.buttons["reader.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let pagesItem = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label BEGINSWITH %@", "reader.contents", "Pages")).firstMatch
        XCTAssertTrue(pagesItem.waitForExistence(timeout: 5), "Pages menu item")
        pagesItem.tap()
        XCTAssertTrue(app.navigationBars["Pages"].waitForExistence(timeout: 5))
        let coverEntry = app.buttons["Page 1 · Cover"]
        XCTAssertTrue(coverEntry.waitForExistence(timeout: 5), "Cover page entry from ComicInfo.xml")
        coverEntry.tap()
        XCTAssertTrue(app.staticTexts["Page 1 of 3"].waitForExistence(timeout: 10), "jumped back to Page 1")

        // Open Comic Settings sheet and verify comic-specific controls.
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let settingsItem = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "reader.appearance", "Comic Settings")).firstMatch
        XCTAssertTrue(settingsItem.waitForExistence(timeout: 5), "Comic Settings menu item")
        settingsItem.tap()
        XCTAssertTrue(app.navigationBars["Comic Settings"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Reading Direction"].exists)
        // Below Guided View: out of sight at the sheet's first height on an iPhone.
        let scroll = app.switches["reader.comic.scroll"]
        if !scroll.exists { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))
        app.buttons["reader.comic.done"].tap()

        let close = app.buttons["reader.close"]
        if close.waitForExistence(timeout: 5) {
            close.tap()
        }
    }

    @MainActor
    func testRAR4CBRUnpacksAndOpens() {
        let cbr = makeRAR4Archive(entries: [
            ("001.png", pagePNG(label: "CBR 1", color: .systemPurple)),
            ("002.png", pagePNG(label: "CBR 2", color: .systemPink)),
        ])

        let app = launch(book: cbr, format: "CBR")
        XCTAssertTrue(app.element("reader.content").waitForExistence(timeout: 30), "CBR reader opened")
        XCTAssertFalse(app.element("reader.error").exists, "no reader error on CBR")
        XCTAssertTrue(app.staticTexts["Page 1 of 2"].waitForExistence(timeout: 10), "shows Page 1 of 2")
        app.element("reader.content").swipeLeft()
        XCTAssertTrue(app.staticTexts["Page 2 of 2"].waitForExistence(timeout: 10), "advanced to Page 2 of 2")
        XCTAssertEqual(app.element("reader.percent").label, "100%")
    }

    /// Guided View from the button to leaving it: hint, taps, swipe, whole page, settings.
    @MainActor
    func testGuidedViewPanelByPanel() {
        let cbz = StoredZip.make([
            ("001.png", panelPNG(rows: 2, columns: 1)),
            ("002.png", pagePNG(label: "SPLASH", color: .systemTeal)),
            ("003.png", panelPNG(rows: 2, columns: 2)),
        ])
        let app = launch(book: cbz, format: "CBZ")
        let button = app.buttons["reader.guidedView"]
        XCTAssertTrue(button.waitForExistence(timeout: 30), "Guided View button")
        XCTAssertEqual(button.value as? String, "Off")
        button.tap()

        let page = app.element("reader.guided")
        XCTAssertTrue(page.waitForExistence(timeout: 10), "Guided View opened")
        let hint = app.buttons["reader.guided.hint.dismiss"]
        XCTAssertTrue(hint.waitForExistence(timeout: 5), "first-time hint")
        attach(app, "guided-hint")
        hint.tap()
        XCTAssertTrue(hint.waitForNonExistence(timeout: 5))
        expect(page, "Panel 1 of 2, Page 1 of 3")
        XCTAssertTrue(app.staticTexts["Page 1 of 3 · Panel 1 of 2"].waitForExistence(timeout: 5), "footer names the panel")

        let right = page.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        let left = page.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        let middle = page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        right.tap()
        expect(page, "Panel 2 of 2, Page 1 of 3")
        XCTAssertTrue(button.waitForNonExistence(timeout: 5), "reading on hides the controls")
        attach(app, "guided-panel")
        page.swipeLeft()
        expect(page, "Page 2 of 3")
        left.tap()
        expect(page, "Panel 2 of 2, Page 1 of 3")
        right.tap()
        expect(page, "Page 2 of 3")
        right.tap()
        expect(page, "Panel 1 of 4, Page 3 of 3")

        // Looking around: the next tap only returns to the panel.
        page.pinch(withScale: 0.5, velocity: -1)
        right.tap()
        expect(page, "Panel 1 of 4, Page 3 of 3")
        right.tap()
        expect(page, "Panel 2 of 4, Page 3 of 3")

        // This page whole, and back.
        middle.tap()
        XCTAssertTrue(button.waitForExistence(timeout: 5), "a tap in the middle shows the controls")
        XCTAssertEqual(button.value as? String, "On")
        app.buttons["reader.more"].tap()
        let whole = app.buttons["Show This Page Whole"]
        XCTAssertTrue(whole.waitForExistence(timeout: 5))
        whole.tap()
        expect(page, "Page 3 of 3")
        app.buttons["reader.more"].tap()
        let panels = app.buttons["Show This Page’s Panels"]
        XCTAssertTrue(panels.waitForExistence(timeout: 5))
        panels.tap()
        // A busy simulator sometimes drops a tap on a menu that is still opening.
        if !panels.waitForNonExistence(timeout: 3) { panels.tap() }
        expect(page, "Panel 1 of 4, Page 3 of 3")

        // The switch in Comic Settings leaves Guided View too.
        app.buttons["reader.more"].tap()
        let settings = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "reader.appearance", "Comic Settings")).firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        let toggle = app.switches["reader.comic.guided"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "1")
        XCTAssertTrue(app.element("reader.comic.guidedFullPage").exists)
        attach(app, "guided-settings")
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        XCTAssertTrue(page.waitForNonExistence(timeout: 10), "left Guided View")
        app.buttons["reader.comic.done"].tap()
        XCTAssertTrue(app.navigationBars["Comic Settings"].waitForNonExistence(timeout: 5), "settings closed")
        XCTAssertTrue(app.staticTexts["Page 3 of 3"].waitForExistence(timeout: 10), "still on the same page")
        app.element("reader.content").swipeRight()
        XCTAssertTrue(app.staticTexts["Page 2 of 3"].waitForExistence(timeout: 10), "whole pages turn as before")
    }

    // MARK: - Helpers

    @MainActor
    private func expect(_ element: XCUIElement, _ value: String, file: StaticString = #filePath, line: UInt = #line) {
        let met = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        if XCTWaiter().wait(for: [met], timeout: 10) != .completed {
            XCTFail("expected “\(value)”, got “\(element.value ?? "nothing")”", file: file, line: line)
        }
    }

    @MainActor
    private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Black-framed panels on white paper.
    private func panelPNG(rows: Int, columns: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 800, height: 1200)
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let w = (720 - 24 * CGFloat(columns - 1)) / CGFloat(columns), h = (1120 - 24 * CGFloat(rows - 1)) / CGFloat(rows)
            for index in 0..<rows * columns {
                let box = CGRect(x: 40 + CGFloat(index % columns) * (w + 24), y: 40 + CGFloat(index / columns) * (h + 24), width: w, height: h)
                UIColor(hue: CGFloat(index) / CGFloat(rows * columns), saturation: 0.7, brightness: 0.7, alpha: 1).setFill()
                ctx.fill(box)
                UIColor.black.setStroke()
                ctx.cgContext.setLineWidth(6)
                ctx.cgContext.stroke(box.insetBy(dx: 3, dy: 3))
                ("\(index + 1)" as NSString).draw(at: CGPoint(x: box.midX - 20, y: box.midY - 40), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 80), .foregroundColor: UIColor.white])
            }
        }.pngData()!
    }

    @MainActor
    private func launch(book: Data, format: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-ColophonSyntheticBooks", "5"]
        app.launchEnvironment["COLOPHON_UITEST_READER_BOOK"] = book.base64EncodedString()
        app.launchEnvironment["COLOPHON_UITEST_READER_FORMAT"] = format
        app.launch()
        return app
    }

    private func pagePNG(label: String, color: UIColor) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 400, height: 600)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 48),
                .foregroundColor: UIColor.white,
            ]
            (label as NSString).draw(at: CGPoint(x: 60, y: 260), withAttributes: attrs)
        }
        return image.pngData()!
    }

    private func makeRAR4Archive(entries: [(name: String, data: Data)]) -> Data {
        var archive = Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00])

        var mainBody = Data([0x73])
        mainBody.appendLE(UInt16(0))
        mainBody.appendLE(UInt16(13))
        mainBody.appendLE(UInt16(0))
        mainBody.appendLE(UInt32(0))
        archive.appendLE(UInt16(crc32(for: mainBody) & 0xFFFF))
        archive.append(mainBody)

        for (name, data) in entries {
            let nameData = Data(name.utf8)
            var fileBody = Data([0x74])
            fileBody.appendLE(UInt16(0x8000))
            fileBody.appendLE(UInt16(32 + nameData.count))
            fileBody.appendLE(UInt32(data.count))
            fileBody.appendLE(UInt32(data.count))
            fileBody.append(3)
            fileBody.appendLE(crc32(for: data))
            fileBody.appendLE(UInt32(0))
            fileBody.append(20)
            fileBody.append(0x30)
            fileBody.appendLE(UInt16(nameData.count))
            fileBody.appendLE(UInt32(0))
            fileBody.append(nameData)
            archive.appendLE(UInt16(crc32(for: fileBody) & 0xFFFF))
            archive.append(fileBody)
            archive.append(data)
        }

        var endBody = Data([0x7B])
        endBody.appendLE(UInt16(0x4000))
        endBody.appendLE(UInt16(7))
        archive.appendLE(UInt16(crc32(for: endBody) & 0xFFFF))
        archive.append(endBody)
        return archive
    }

    private func crc32(for data: Data) -> UInt32 {
        data.withUnsafeBytes { raw in
            guard let ptr = raw.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            return UInt32(zlib.crc32(0, ptr, uInt(raw.count)))
        }
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
