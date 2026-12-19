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
        XCTAssertTrue(app.switches["reader.comic.scroll"].exists)
        app.swipeDown()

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

    // MARK: - Helpers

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
