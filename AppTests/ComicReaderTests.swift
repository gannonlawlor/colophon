import CWAClient
import Foundation
import LibraryStore
@preconcurrency import ReadiumNavigator
@preconcurrency import ReadiumShared
@preconcurrency import ReadiumStreamer
import Testing
import UIKit
@testable import Colophon

@MainActor
@Suite("Comic reader (CBZ / CBR)")
struct ComicReaderTests {
    // MARK: - Helpers

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("colophon-comic-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makePNG(color: UIColor, width: Int = 64, height: Int = 96) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        let image = renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return try #require(image.pngData())
    }

    private var mangaComicInfoXML: Data {
        Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <ComicInfo>
          <Title>Test Manga Vol. 1</Title>
          <Series>Test Manga</Series>
          <Number>1</Number>
          <Manga>YesAndRightToLeft</Manga>
          <Pages>
            <Page Image="0" Type="FrontCover"/>
            <Page Image="1" Type="Story"/>
            <Page Image="2" DoublePage="true"/>
          </Pages>
        </ComicInfo>
        """.utf8)
    }

    /// Builds a valid RAR4 (v2.9) archive with stored (uncompressed, method `0x30`) entries so
    /// tests can exercise real `UnrarKit` / `libunrar` extraction without external binaries.
    private func makeRAR4Archive(entries: [(name: String, data: Data)]) -> Data {
        var archive = Data()
        // 1. RAR4 signature marker block.
        archive.append(contentsOf: [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00])

        // 2. Main archive header (13 bytes).
        var mainBody = Data()
        mainBody.append(0x73)                // HEAD_TYPE = MAIN_HEAD
        mainBody.appendTestLE(UInt16(0))     // HEAD_FLAGS
        mainBody.appendTestLE(UInt16(13))    // HEAD_SIZE
        mainBody.appendTestLE(UInt16(0))     // RESERVED1
        mainBody.appendTestLE(UInt32(0))     // RESERVED2
        archive.appendTestLE(UInt16(StoredZipWriter.crc32Value(for: mainBody) & 0xFFFF))
        archive.append(mainBody)

        // 3. Stored file headers + payloads.
        for (name, data) in entries {
            let nameData = Data(name.utf8)
            let headSize = UInt16(32 + nameData.count)
            var fileBody = Data()
            fileBody.append(0x74)                                        // HEAD_TYPE = FILE_HEAD
            fileBody.appendTestLE(UInt16(0x8000))                        // HEAD_FLAGS = LHD_LONG_BLOCK
            fileBody.appendTestLE(headSize)                              // HEAD_SIZE
            fileBody.appendTestLE(UInt32(data.count))                    // PACK_SIZE
            fileBody.appendTestLE(UInt32(data.count))                    // UNP_SIZE
            fileBody.append(3)                                           // HOST_OS = Unix
            fileBody.appendTestLE(StoredZipWriter.crc32Value(for: data)) // FILE_CRC
            fileBody.appendTestLE(UInt32(0))                             // FTIME
            fileBody.append(20)                                          // UNP_VER
            fileBody.append(0x30)                                        // METHOD = store
            fileBody.appendTestLE(UInt16(nameData.count))                // NAME_SIZE
            fileBody.appendTestLE(UInt32(0))                             // ATTR
            fileBody.append(nameData)
            archive.appendTestLE(UInt16(StoredZipWriter.crc32Value(for: fileBody) & 0xFFFF))
            archive.append(fileBody)
            archive.append(data)
        }

        // 4. End-of-archive marker block (7 bytes).
        var endBody = Data()
        endBody.append(0x7B)                 // HEAD_TYPE = ENDARC_HEAD
        endBody.appendTestLE(UInt16(0x4000)) // HEAD_FLAGS
        endBody.appendTestLE(UInt16(7))      // HEAD_SIZE
        archive.appendTestLE(UInt16(StoredZipWriter.crc32Value(for: endBody) & 0xFFFF))
        archive.append(endBody)

        return archive
    }

    private func writeCBZ(at url: URL, entries: [(String, Data)]) throws {
        let writer = try StoredZipWriter(url: url)
        for (path, data) in entries {
            try writer.addStoredEntry(path: path, data: data)
        }
        try writer.finish()
    }

    private func openWithReadium(_ url: URL) async throws -> Publication {
        let http = NoNetworkHTTPClient()
        let retriever = AssetRetriever(httpClient: http)
        let opener = PublicationOpener(parser: DefaultPublicationParser(
            httpClient: http, assetRetriever: retriever, pdfFactory: DefaultPDFDocumentFactory()
        ))
        let fileURL = try #require(FileURL(url: url))
        let asset = try await retriever.retrieve(url: fileURL).get()
        return try await opener.open(asset: asset, allowUserInteraction: false,
                                     onCreatePublication: ReaderContentPolicy.transform).get()
    }

    // MARK: - Formats & Storage

    @Test func formatsToTryAndCanReadIncludeCBZAndCBR() {
        #expect(ReadingCenter.formatsToTry(available: ["cbz", "pdf"], prefersKEPUB: true) == ["CBZ", "PDF"])
        #expect(ReadingCenter.formatsToTry(available: ["cbr", "cbz"], prefersKEPUB: false) == ["CBZ", "CBR"])
        #expect(ReadingCenter.formatsToTry(available: ["CBR"], prefersKEPUB: true) == ["CBR"])
        #expect(ReadingCenter.formatsToTry(available: ["epub", "cbz", "cbr", "pdf"], prefersKEPUB: true)
                == ["KEPUB", "EPUB", "CBZ", "CBR", "PDF"])
        #expect(ReadingCenter.canRead(formats: ["CBZ"]))
        #expect(ReadingCenter.canRead(formats: ["CBR"]))
        #expect(!ReadingCenter.canRead(formats: ["MOBI", "AZW3"]))
    }

    @Test func bookFileStoreMapsComicFormatsToCBZ() {
        #expect(BookFileStore.fileName(format: "CBZ") == "book.cbz")
        #expect(BookFileStore.fileName(format: "CBR") == "book.cbz")
        #expect(BookFileStore.fileName(format: "cbr") == "book.cbz")
        #expect(BookFileStore.fileName(format: "PDF") == "book.pdf")
        #expect(BookFileStore.fileName(format: "EPUB") == "book.epub")
        #expect(BookFileStore.fileName(format: "KEPUB") == "book.epub")
    }

    @Test func sanitizeEntryPathFiltersUnsafeAndNonComicEntries() {
        #expect(ComicArchive.sanitizeEntryPath("001.jpg") == "001.jpg")
        #expect(ComicArchive.sanitizeEntryPath("Vol 1\\002.PNG") == "Vol 1/002.PNG")
        #expect(ComicArchive.sanitizeEntryPath("ComicInfo.xml") == "ComicInfo.xml")
        #expect(ComicArchive.sanitizeEntryPath("sub/comicinfo.xml") == "sub/comicinfo.xml")
        #expect(ComicArchive.sanitizeEntryPath("../evil.png") == nil)
        #expect(ComicArchive.sanitizeEntryPath("a/../b.jpg") == nil)
        #expect(ComicArchive.sanitizeEntryPath("__MACOSX/001.jpg") == nil)
        #expect(ComicArchive.sanitizeEntryPath("._001.jpg") == nil)
        #expect(ComicArchive.sanitizeEntryPath(".DS_Store") == nil)
        #expect(ComicArchive.sanitizeEntryPath("Thumbs.db") == nil)
        #expect(ComicArchive.sanitizeEntryPath("readme.txt") == nil)
    }

    // MARK: - CBZ & CBR Archive Pipeline

    @Test func storedZipWriterProducesCBZReadableByReadiumWithComicInfo() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cbzURL = dir.appendingPathComponent("manga.cbz")
        try writeCBZ(at: cbzURL, entries: [
            ("010.png", try makePNG(color: .systemGreen)),
            ("002.png", try makePNG(color: .systemBlue)),
            ("001.png", try makePNG(color: .systemRed)),
            ("ComicInfo.xml", mangaComicInfoXML),
        ])

        #expect(ComicArchive.sniffContainerKind(at: cbzURL) == .zip)
        let publication = try await openWithReadium(cbzURL)
        #expect(publication.conforms(to: .divina))
        #expect(publication.metadata.layout == .fixed)
        #expect(publication.metadata.readingProgression == .rtl)
        #expect(publication.readingOrder.count == 3)
        #expect(publication.readingOrder.map(\.href) == ["001.png", "002.png", "010.png"], "natural page sort")
        #expect(publication.readingOrder[0].rels.contains(.cover))
        #expect(publication.readingOrder[1].rels.contains(.start))
        #expect(publication.readingOrder[2].properties.page == .center)
    }

    @Test func unrarKitRepacksRealRAR4CBRToCBZReadableByReadium() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let rarData = makeRAR4Archive(entries: [
            ("Chapter 1/002.png", try makePNG(color: .systemBlue)),
            ("Chapter 1/001.png", try makePNG(color: .systemRed)),
            ("Chapter 1/003.png", try makePNG(color: .systemOrange)),
            ("ComicInfo.xml", mangaComicInfoXML),
            ("../escape.png", try makePNG(color: .black)),
            ("__MACOSX/._001.png", Data([1, 2, 3])),
            ("notes.txt", Data("ignore me".utf8)),
        ])
        let downloadDir = dir.appendingPathComponent("download", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadDir, withIntermediateDirectories: true)
        let cbrURL = downloadDir.appendingPathComponent("issue.cbr")
        try rarData.write(to: cbrURL)

        #expect(ComicArchive.sniffContainerKind(at: cbrURL) == .rar)

        let store = BookFileStore(root: dir.appendingPathComponent("Books", isDirectory: true))
        let stored = try store.adopt(cbrURL, bookID: 42, format: "CBR")
        #expect(stored.fileName == "book.cbz")
        #expect(stored.size > 0)
        #expect(!FileManager.default.fileExists(atPath: cbrURL.path), "temporary CBR removed after repack")

        let finalURL = store.directory(for: 42).appendingPathComponent(stored.fileName)
        #expect(ComicArchive.sniffContainerKind(at: finalURL) == .zip)

        let publication = try await openWithReadium(finalURL)
        #expect(publication.conforms(to: .divina))
        #expect(publication.metadata.readingProgression == .rtl)
        #expect(publication.readingOrder.count == 3, "unsafe/hidden/text entries excluded")
        #expect(publication.readingOrder.map(\.href) == ["Chapter%201/001.png", "Chapter%201/002.png", "Chapter%201/003.png"])
    }

    @Test func misnamedZIPWithCBRExtensionAdoptsDirectly() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let misnamed = dir.appendingPathComponent("misnamed.cbr")
        try writeCBZ(at: misnamed, entries: [
            ("001.png", try makePNG(color: .systemTeal)),
            ("002.png", try makePNG(color: .systemIndigo)),
        ])
        #expect(ComicArchive.sniffContainerKind(at: misnamed) == .zip)

        let destination = dir.appendingPathComponent("book.cbz")
        let size = try ComicArchive.prepareForReading(source: misnamed, format: "CBR", destination: destination)
        #expect(size > 0)
        let publication = try await openWithReadium(destination)
        #expect(publication.readingOrder.count == 2)
    }

    @Test func rarWithoutImagesThrowsNoImagesAndLeavesNoStrayFile() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let rarURL = dir.appendingPathComponent("empty.cbr")
        try makeRAR4Archive(entries: [("readme.txt", Data("no images".utf8))]).write(to: rarURL)
        let destination = dir.appendingPathComponent("out.cbz")

        #expect(throws: ComicArchiveError.noImages) {
            _ = try ComicArchive.prepareForReading(source: rarURL, format: "CBR", destination: destination)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    // MARK: - Progress & Preferences

    @Test func comicFinishedStatusTriggersOnLastPage() {
        #expect(KoboPosition.status(totalProgression: 0.90, isLastResource: true, progression: 0, isFixedPage: true) == .finished)
        #expect(KoboPosition.status(totalProgression: 0.90, isLastResource: false, progression: 0, isFixedPage: true) == .reading)
        #expect(KoboPosition.status(totalProgression: 0.90, isLastResource: true, progression: 0, isFixedPage: false) == .reading)

        #expect(ReaderModel.comicProgression(pageIndex: 0, totalPages: 5) == 0.0)
        #expect(ReaderModel.comicProgression(pageIndex: 2, totalPages: 5) == 0.5)
        #expect(ReaderModel.comicProgression(pageIndex: 4, totalPages: 5) == 1.0)
        #expect(ReaderModel.comicProgression(pageIndex: 0, totalPages: 1) == 1.0)
    }

    @Test func comicPreferencesAndPerBookDirectionPersistAndUpgradeCleanly() throws {
        let suite = "comic-prefs-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Legacy stored preferences JSON without any comic* keys must decode cleanly.
        let legacyJSON = Data("""
        {"appearance":"sepia","fontSize":1.3,"typeface":"serif","spacing":"loose","margins":1.5,"scroll":true}
        """.utf8)
        defaults.set(legacyJSON, forKey: ReaderPreferences.key)
        let upgraded = ReaderPreferences.load(from: defaults)
        #expect(upgraded.appearance == .sepia)
        #expect(upgraded.fontSize == 1.3)
        #expect(upgraded.comicFit == .page)
        #expect(upgraded.comicBackground == .black)
        #expect(upgraded.comicOffsetFirstPage == true)

        var prefs = upgraded
        prefs.comicFit = .width
        prefs.comicSpread = .double
        prefs.comicOffsetFirstPage = false
        prefs.comicBackground = .dark
        prefs.comicScroll = true
        prefs.save(to: defaults)
        #expect(ReaderPreferences.load(from: defaults) == prefs)

        // Per-book comic reading direction stays isolated per bookID.
        #expect(ReaderPreferences.comicDirection(for: 10, in: defaults) == .auto)
        ReaderPreferences.saveComicDirection(.rtl, for: 10, in: defaults)
        ReaderPreferences.saveComicDirection(.ltr, for: 20, in: defaults)
        #expect(ReaderPreferences.comicDirection(for: 10, in: defaults) == .rtl)
        #expect(ReaderPreferences.comicDirection(for: 20, in: defaults) == .ltr)
        ReaderPreferences.saveComicDirection(.auto, for: 10, in: defaults)
        #expect(ReaderPreferences.comicDirection(for: 10, in: defaults) == .auto)

        let epubPrefs = prefs.comic(for: .light, direction: .rtl)
        #expect(epubPrefs.readingProgression == .rtl)
        #expect(epubPrefs.fit == .width)
        #expect(epubPrefs.spread == .always)
        #expect(epubPrefs.offsetFirstPage == false)
        #expect(epubPrefs.scroll == true)
        #expect(epubPrefs.imageFilter == nil, "dark backgrounds must never invert comic artwork")
    }

    // MARK: - End-to-End ReaderModel & ReadingCenter

    @Test func readerModelOpensCBZWithComicPagesAndNavigator() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cbzURL = dir.appendingPathComponent("book.cbz")
        try writeCBZ(at: cbzURL, entries: [
            ("001.png", try makePNG(color: .systemRed)),
            ("002.png", try makePNG(color: .systemBlue)),
            ("003.png", try makePNG(color: .systemGreen)),
            ("ComicInfo.xml", mangaComicInfoXML),
        ])

        let store = try LibraryStore.inMemory()
        let suite = "comic-model-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let center = ReadingCenter(store: store, files: BookFileStore(root: dir), defaults: defaults)
        let book = ReaderBook(bookID: 7, uuid: "comic-7", title: "Test Manga", authors: "Author",
                              format: "CBZ", fileURL: cbzURL)
        let model = ReaderModel(book: book, center: center, defaults: defaults)
        await model.open()

        #expect(model.state == .ready)
        #expect(model.isComic)
        #expect(!model.isPDF)
        #expect(!model.isKEPUB)
        #expect(model.publicationDeclaresRTL)
        #expect(model.totalPageCount == 3)
        #expect(model.toc.map(\.title) == ["Page 1 · Cover", "Page 2 · Story", "Page 3"])
        #expect(model.navigator is EPUBNavigatorViewController)

        // Saving the final page marks the comic finished at 100%.
        let lastLink = try #require(model.publication?.readingOrder.last)
        let lastLocator = try #require(await model.publication?.locate(lastLink))
        model.locationDidChange(lastLocator)
        #expect(model.chapterTitle == "Page 3 of 3")
        #expect(model.totalProgression == 1.0)
        await model.savePosition(lastLocator, immediately: false, scheduleNetworkPush: false)
        #expect(model.savedRecord?.status == .finished)
        #expect(model.savedRecord?.progressPercent == 100)
    }

    @Test func readingCenterDownloadsAndRepacksCBR() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let rarData = makeRAR4Archive(entries: [
            ("001.png", try makePNG(color: .systemPurple)),
            ("002.png", try makePNG(color: .systemYellow)),
        ])

        let store = try LibraryStore.inMemory()
        _ = try store.upsertBooks([
            BookInput(id: 99, uuid: "cbr-99", title: "Comic Issue", titleSort: "Comic Issue",
                      authors: ["Artist"], authorSort: "Artist", dateAdded: Date(timeIntervalSince1970: 1_800_000_000)),
        ])
        try store.applyEnrichment([
            EnrichmentInput(bookID: 99, source: .opds, pubdate: nil,
                            formats: [FormatInput(format: "CBR", size: Int64(rarData.count), modified: nil)]),
        ])

        let suite = "comic-center-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let files = BookFileStore(root: dir.appendingPathComponent("Books", isDirectory: true))
        let center = ReadingCenter(store: store, files: files, defaults: defaults)
        center.reset(
            service: ReadingService(
                download: { _, format, _, progress in
                    let tmp = dir.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
                    let url = tmp.appendingPathComponent("dl.\(format.lowercased())")
                    try rarData.write(to: url)
                    progress(Int64(rarData.count), Int64(rarData.count))
                    return DownloadedBook(fileURL: url, byteCount: Int64(rarData.count))
                },
                koboToken: { "0123456789abcdef0123456789abcdef" },
                readState: { _, _ in nil },
                writeState: { _, _ in }
            ),
            loadToken: { nil },
            saveToken: { _ in }
        )

        center.download(bookID: 99, thenOpen: false)
        for _ in 0..<60 {
            if center.overview.downloaded[99] != nil || center.activities[99] == nil {
                if center.overview.downloaded[99] != nil { break }
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        let record = try #require(try store.downloadedBook(id: 99))
        #expect(record.format == "CBR")
        #expect(record.fileName == "book.cbz")
        #expect(files.exists(record))
        let publication = try await openWithReadium(files.fileURL(for: record))
        #expect(publication.readingOrder.count == 2)
    }
}

private extension Data {
    mutating func appendTestLE(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendTestLE(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
