import CWAClient
import Foundation
import LibraryStore
import Testing
import UIKit
@testable import Colophon

@Suite("Kobo position decisions")
struct KoboPositionTests {
    private let source = "OEBPS/ch8.xhtml"

    private func server(span: String? = "kobo.40.9", source: String? = nil, percent: Double? = 15) -> KoboReadingState {
        KoboReadingState(entitlementID: "u1", status: .reading, bookmark: KoboBookmark(
            progressPercent: percent, contentSourceProgressPercent: 30,
            location: span.map { KoboLocation(value: $0, source: source ?? self.source) }))
    }

    private func local(span: String? = "kobo.40.9", percent: Double? = 15, needsPush: Bool = false) -> ReadingProgressRecord {
        ReadingProgressRecord(bookID: 1, locatorJSON: "{}", koboSource: span == nil ? nil : source, koboSpanID: span,
                              progressPercent: percent, needsPush: needsPush)
    }

    @Test func noServerPositionStays() {
        #expect(KoboPosition.decide(local: local(), server: nil) == .stay)
        let empty = KoboReadingState(entitlementID: "u1")
        #expect(KoboPosition.decide(local: local(), server: empty) == .stay)
    }

    @Test func firstOpenJumpsToTheKobo() {
        #expect(KoboPosition.decide(local: nil, server: server()) == .jump(server()))
    }

    @Test func sameSpanStays() {
        #expect(KoboPosition.decide(local: local(), server: server(source: "/OEBPS/ch8.xhtml")) == .stay)
    }

    @Test func kobosNewerPositionJumps() {
        let newer = server(span: "kobo.24.1", source: "OEBPS/ch15.xhtml", percent: 40)
        #expect(KoboPosition.decide(local: local(), server: newer) == .jump(newer))
    }

    @Test func unsentLocalPositionOnlyOffers() {
        let newer = server(span: "kobo.24.1", percent: 40)
        #expect(KoboPosition.decide(local: local(needsPush: true), server: newer) == .offer(newer))
    }

    @Test func withoutSpansPercentagesWithinHalfAPointMatch() {
        let plain = local(span: nil, percent: 42.2)
        #expect(KoboPosition.isSame(local: plain, server: server(span: nil, percent: 42.6)))
        #expect(!KoboPosition.isSame(local: plain, server: server(span: nil, percent: 43)))
    }

    @Test func sourcesMatchAcrossEncodingAndPrefixes() {
        #expect(KoboPosition.sourcesMatch("OEBPS/Text/Chapter%201.xhtml", "/oebps/text/chapter 1.xhtml"))
        #expect(KoboPosition.sourcesMatch("Text/ch1.xhtml", "OEBPS/Text/ch1.xhtml"))
        #expect(KoboPosition.sourcesMatch("OEBPS/ch1.xhtml#kobo.1.1", "OEBPS/ch1.xhtml"))
        #expect(!KoboPosition.sourcesMatch("OEBPS/ch1.xhtml", "OEBPS/ch11.xhtml"))
    }

    @Test func readingOrderIndexPrefersExactThenSuffixThenUniqueName() {
        let hrefs = ["OEBPS/cover.xhtml", "OEBPS/Text/ch1.xhtml", "OEBPS/Text/ch2.xhtml", "Other/ch2.xhtml"]
        #expect(KoboPosition.readingOrderIndex(for: "OEBPS/Text/ch1.xhtml", hrefs: hrefs) == 1)
        #expect(KoboPosition.readingOrderIndex(for: "Text/ch1.xhtml", hrefs: hrefs) == 1)
        #expect(KoboPosition.readingOrderIndex(for: "Misc/cover.xhtml", hrefs: hrefs) == 0)
        #expect(KoboPosition.readingOrderIndex(for: "Misc/ch2.xhtml", hrefs: hrefs) == nil)
        #expect(KoboPosition.readingOrderIndex(for: "missing.xhtml", hrefs: hrefs) == nil)
    }

    @Test func finishedOnlyAtTheVeryEnd() {
        #expect(KoboPosition.status(totalProgression: 0.999, isLastResource: false, progression: 0.1) == .finished)
        #expect(KoboPosition.status(totalProgression: 0.97, isLastResource: true, progression: 0.99) == .finished)
        #expect(KoboPosition.status(totalProgression: 0.97, isLastResource: true, progression: 0.5) == .reading)
        #expect(KoboPosition.status(totalProgression: nil, isLastResource: false, progression: nil) == .reading)
    }

    @Test func updateCarriesTheSpanOnlyWithItsChapter() {
        let full = local(percent: 15.25).koboUpdate(bookUUID: "u1")
        #expect(full.location == KoboLocation(value: "kobo.40.9", source: source))
        #expect(full.status == .reading)
        var noSource = local()
        noSource.koboSource = nil
        #expect(noSource.koboUpdate(bookUUID: "u1").location == nil)
        var unopened = local()
        unopened.status = .readyToRead
        #expect(unopened.koboUpdate(bookUUID: "u1").status == .reading)
    }

    @Test func bannerDescription() {
        #expect(KoboPosition.describe(server(percent: 41.6), chapterTitle: "Chapter VIII") == "Chapter VIII · 42%")
        #expect(KoboPosition.describe(server(percent: nil), chapterTitle: nil) == "a different page")
    }
}

@MainActor
@Suite("Reader helpers")
struct ReaderHelperTests {
    @Test func formatsPreferTheKoboEdition() {
        #expect(ReadingCenter.formatsToTry(available: ["epub", "PDF"], prefersKEPUB: true) == ["KEPUB", "EPUB", "PDF"])
        #expect(ReadingCenter.formatsToTry(available: ["EPUB", "KEPUB"], prefersKEPUB: false) == ["EPUB", "KEPUB"])
        #expect(ReadingCenter.formatsToTry(available: ["PDF", "MOBI"], prefersKEPUB: true) == ["PDF"])
        #expect(ReadingCenter.formatsToTry(available: ["MOBI"], prefersKEPUB: true).isEmpty)
        #expect(ReadingCenter.canRead(formats: []))
        #expect(!ReadingCenter.canRead(formats: ["MOBI", "AZW3"]))
    }

    @Test func javaScriptStringsAreQuoted() {
        #expect(KoboSpanBridge.jsString("kobo.1.2") == "\"kobo.1.2\"")
        #expect(KoboSpanBridge.jsString("a\"b\\c") == "\"a\\\"b\\\\c\"")
        #expect(KoboSpanBridge.visibleSpanScript(preferred: nil).contains("})(null)"))
        #expect(KoboSpanBridge.visibleSpanScript(preferred: "kobo.3.4").contains("})(\"kobo.3.4\")"))
    }

    @Test func preferencesRoundTripThroughDefaults() {
        let defaults = freshDefaults()
        #expect(ReaderPreferences.load(from: defaults) == ReaderPreferences())
        var prefs = ReaderPreferences()
        prefs.appearance = .sepia
        prefs.fontSize = 1.4
        prefs.typeface = .sans
        prefs.scroll = true
        prefs.save(to: defaults)
        #expect(ReaderPreferences.load(from: defaults) == prefs)
    }

    /// OpenDyslexic was removed; an install that had chosen it keeps its other reading settings.
    @Test func aRemovedTypefaceFallsBackToTheBooksFontAndKeepsTheRest() throws {
        let defaults = freshDefaults()
        var prefs = ReaderPreferences()
        prefs.appearance = .sepia
        prefs.typeface = .serif
        prefs.save(to: defaults)
        let stored = try #require(defaults.data(forKey: ReaderPreferences.key))
        let text = String(decoding: stored, as: UTF8.self)
        #expect(text.contains("\"serif\""))
        defaults.set(Data(text.replacingOccurrences(of: "\"serif\"", with: "\"dyslexic\"").utf8), forKey: ReaderPreferences.key)
        let loaded = ReaderPreferences.load(from: defaults)
        #expect(loaded.typeface == .original)
        #expect(loaded.appearance == .sepia)
    }

    /// The OpenDyslexic files Readium bundles are stripped from the app at build time (project.yml).
    @Test func theAppShipsNoOpenDyslexicFontFiles() throws {
        let root = try #require(Bundle.main.resourceURL)
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        #expect(!files.isEmpty)
        // The test bundle embedded in the host app links Readium too and is not shipped.
        let shipped = files.filter { !$0.path.contains(".xctest/") }
        #expect(shipped.contains { $0.path.contains("Readium_ReadiumNavigator.bundle") }, "Readium's resources are where this test looks")
        #expect(shipped.filter { $0.lastPathComponent.localizedCaseInsensitiveContains("dyslexic") }.isEmpty)
    }

    @Test func progressBarHidesFinishedAndUnstartedBooks() {
        let overview = ReadingOverview(progress: [1: 42, 2: 100, 3: 0.1], finished: [2])
        #expect(ReadingProgressBar.percent(bookID: 1, in: overview) == 42)
        #expect(ReadingProgressBar.percent(bookID: 2, in: overview) == nil)
        #expect(ReadingProgressBar.percent(bookID: 3, in: overview) == nil)
        #expect(ReadingProgressBar.percent(bookID: 4, in: overview) == nil)
    }

    @Test func downloadedSummary() {
        #expect(ReadingSettingsSection.downloadedSummary(count: 0, bytes: 0) == "None")
        #expect(ReadingSettingsSection.downloadedSummary(count: 1, bytes: 1_500_000).hasPrefix("1 book · "))
    }
}

/// Records Kobo requests made through a fake `ReadingService`.
private final class FakeKobo: @unchecked Sendable {
    private let lock = NSLock()
    private var _updates: [KoboStateUpdate] = []
    private var _formats: [String] = []
    private var _tokenReads = 0
    var server: KoboReadingState?
    var missingFormats: Set<String> = []
    var writeDelay: Duration?

    var updates: [KoboStateUpdate] { lock.withLock { _updates } }
    var formats: [String] { lock.withLock { _formats } }
    var tokenReads: Int { lock.withLock { _tokenReads } }

    func service(directory: URL) -> ReadingService {
        ReadingService(
            download: { [self] _, format, _, progress in
                lock.withLock { _formats.append(format) }
                if missingFormats.contains(format) { throw CWAError.server(status: 404, message: nil) }
                let folder = directory.appending(path: UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = folder.appending(path: "download.\(format.lowercased())")
                try Data("book".utf8).write(to: url)
                progress(4, 4)
                return DownloadedBook(fileURL: url, byteCount: 4)
            },
            koboToken: { [self] in
                lock.withLock { _tokenReads += 1 }
                return "0123456789abcdef0123456789abcdef"
            },
            readState: { [self] _, _ in server },
            writeState: { [self] _, update in
                if let writeDelay { try? await Task.sleep(for: writeDelay) }
                lock.withLock { _updates.append(update) }
            }
        )
    }
}

@MainActor
@Suite("Reading center")
struct ReadingCenterTests {
    let store: LibraryStore
    let directory: URL
    let center: ReadingCenter
    private let kobo = FakeKobo()

    init() throws {
        store = try LibraryStore.inMemory()
        _ = try store.upsertBooks([
            BookInput(id: 1, uuid: "u1", title: "Emma", titleSort: "Emma", authors: ["Jane Austen"],
                      authorSort: "Austen, Jane", dateAdded: Date(timeIntervalSince1970: 1_800_000_000)),
        ])
        directory = FileManager.default.temporaryDirectory.appending(path: "reader-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        center = ReadingCenter(store: store, files: BookFileStore(root: directory.appending(path: "Books")), defaults: freshDefaults())
    }

    private func connect(storedToken: String? = nil) {
        var token = storedToken
        center.reset(service: kobo.service(directory: directory), loadToken: { token }, saveToken: { token = $0 })
    }

    @Test func koboEditionIsOffByDefaultButAStoredChoiceIsKept() throws {
        // New install: plain EPUB first, so reading never adds a KEPUB format on the server.
        #expect(!center.prefersKEPUB)
        let defaults = freshDefaults()
        defaults.set(true, forKey: ReadingCenter.preferKEPUBKey)
        let upgraded = ReadingCenter(store: store, files: BookFileStore(root: directory.appending(path: "Other")), defaults: defaults)
        #expect(upgraded.prefersKEPUB)
        defaults.set(false, forKey: ReadingCenter.preferKEPUBKey)
        #expect(!upgraded.prefersKEPUB)
    }

    @Test func downloadAsksForEPUBFirstByDefault() async throws {
        connect()
        center.read(bookID: 1)
        await waitUntil { center.presented != nil }
        #expect(kobo.formats == ["EPUB"])
        #expect(try #require(center.presented).format == "EPUB")
    }

    @Test func settingsExplainWhatKoboOptionsDoOnTheServer() {
        let footer = ReadingSettingsSection.footer
        #expect(footer.contains("stores your reading position"))
        #expect(footer.contains("adds that format to the book in your library"))
        #expect(footer.contains("off unless you turn it on"))
    }

    @Test func downloadFallsBackFromKEPUBAndOpens() async throws {
        center.prefersKEPUB = true
        kobo.missingFormats = ["KEPUB"]
        connect()
        center.read(bookID: 1)
        await waitUntil { center.presented != nil }
        #expect(kobo.formats == ["KEPUB", "EPUB"])
        let book = try #require(center.presented)
        #expect(book.format == "EPUB")
        #expect(FileManager.default.fileExists(atPath: book.fileURL.path()))
        #expect(try store.downloadedBook(id: 1)?.format == "EPUB")
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path()).sorted() == ["Books"])
        await waitUntil { center.isDownloaded(1) }

        center.presented = nil
        center.removeDownload(bookID: 1)
        #expect(!FileManager.default.fileExists(atPath: book.fileURL.path()))
        #expect(try store.downloadedBook(id: 1) == nil)
    }

    @Test func positionIsPushedOnceWithTheTokenReadFromTheServer() async throws {
        connect()
        let record = ReadingProgressRecord(bookID: 1, koboSource: "OEBPS/ch8.xhtml", koboSpanID: "kobo.40.9",
                                           progressPercent: 15, chapterProgressPercent: 30, needsPush: true)
        center.savePosition(record, uuid: "u1", immediately: true)
        await waitUntil { !kobo.updates.isEmpty }
        await waitUntil { (try? store.readingProgress(bookID: 1))?.needsPush == false }
        #expect(kobo.updates.first?.location?.value == "kobo.40.9")
        #expect(kobo.tokenReads == 1)
        #expect(center.koboLink == .linked)

        await center.flushPending()
        #expect(kobo.updates.count == 1)
    }

    @Test func nothingIsSentWithSyncOff() async throws {
        connect(storedToken: "0123456789abcdef0123456789abcdef")
        center.syncsWithKobo = false
        #expect(center.koboLink == .off)
        center.savePosition(ReadingProgressRecord(bookID: 1, progressPercent: 10, needsPush: true), uuid: "u1", immediately: true)
        await center.flushPending()
        #expect(await center.serverState(uuid: "u1") == nil)
        #expect(kobo.updates.isEmpty)
        #expect(try store.readingProgress(bookID: 1)?.needsPush == true)
    }

    @Test func pastedTokensAreValidated() {
        connect()
        #expect(center.setToken("api_endpoint=https://example.invalid/kobo/0123456789abcdef0123456789abcdef"))
        #expect(center.koboToken == "0123456789abcdef0123456789abcdef")
        #expect(!center.setToken("not a token!"))
        #expect(center.setToken(nil))
        #expect(center.koboToken == nil)
    }

    @Test func positionSyncModeDefaultsToWhileReadingAndPersists() {
        let defaults = freshDefaults()
        let first = ReadingCenter(store: store, files: BookFileStore(root: directory.appending(path: "ModeA")), defaults: defaults)
        #expect(first.positionSyncMode == .whileReading)
        first.positionSyncMode = .onClose
        let reloaded = ReadingCenter(store: store, files: BookFileStore(root: directory.appending(path: "ModeB")), defaults: defaults)
        #expect(reloaded.positionSyncMode == .onClose)
        reloaded.positionSyncMode = .manual
        #expect(first.positionSyncMode == .manual)
    }

    @Test func onCloseModeSkipsMidReadPushesAndSendsOnClose() async throws {
        connect(storedToken: "0123456789abcdef0123456789abcdef")
        center.positionSyncMode = .onClose
        let record = ReadingProgressRecord(bookID: 1, progressPercent: 25, needsPush: true)
        center.savePosition(record, uuid: "u1", immediately: false)
        // Even waiting past the normal 1 s first-push wait sends nothing while reading.
        try await Task.sleep(for: .milliseconds(150))
        #expect(kobo.updates.isEmpty)
        #expect(try store.readingProgress(bookID: 1)?.needsPush == true)

        // While the book is presented, flushPending() also skips it in onClose mode.
        center.presented = ReaderBook(bookID: 1, uuid: "u1", title: "Emma", authors: "Jane Austen", format: "EPUB",
                                      fileURL: directory.appending(path: "emma.epub"))
        await center.flushPending()
        #expect(kobo.updates.isEmpty)

        // Closing or backgrounding pushes immediately.
        let pushed = await center.pushIfAutomatic(bookID: 1, uuid: "u1")
        #expect(pushed)
        #expect(kobo.updates.count == 1)
        #expect(try store.readingProgress(bookID: 1)?.needsPush == false)
    }

    @Test func manualModeNeverPushesAutomaticallyButManualPushWorks() async throws {
        connect(storedToken: "0123456789abcdef0123456789abcdef")
        center.positionSyncMode = .manual
        let record = ReadingProgressRecord(bookID: 1, progressPercent: 30, needsPush: true)
        center.savePosition(record, uuid: "u1", immediately: true)
        let autoPushed = await center.pushIfAutomatic(bookID: 1, uuid: "u1")
        center.pushInBackgroundIfAutomatic(bookID: 1, uuid: "u1")
        await center.flushPending()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!autoPushed)
        #expect(kobo.updates.isEmpty)
        #expect(try store.readingProgress(bookID: 1)?.needsPush == true)

        // Explicit manual sync still sends the position.
        let manualPushed = await center.push(bookID: 1, uuid: "u1")
        #expect(manualPushed)
        #expect(kobo.updates.count == 1)
        #expect(try store.readingProgress(bookID: 1)?.needsPush == false)
    }

    @Test func concurrentPushesForTheSameBookSendOnce() async throws {
        kobo.writeDelay = .milliseconds(80)
        connect(storedToken: "0123456789abcdef0123456789abcdef")
        let record = ReadingProgressRecord(bookID: 1, progressPercent: 40, needsPush: true)
        center.savePosition(record, uuid: "u1", immediately: false, scheduleNetworkPush: false)
        async let first = center.push(bookID: 1, uuid: "u1")
        async let second = center.push(bookID: 1, uuid: "u1")
        let results = await (first, second)
        #expect(results.0 && results.1)
        #expect(kobo.updates.count == 1)
    }

    @Test func koboSettingsRowSummaryReflectsLinkAndMode() {
        connect(storedToken: "0123456789abcdef0123456789abcdef")
        #expect(KoboSettingsView.summary(for: center) == "Linked")
        center.positionSyncMode = .onClose
        #expect(KoboSettingsView.summary(for: center) == "Linked · On Close")
        center.positionSyncMode = .manual
        #expect(KoboSettingsView.summary(for: center) == "Linked · Manual")
        center.syncsWithKobo = false
        #expect(KoboSettingsView.summary(for: center) == "Off")
    }
}

@Suite("Stored switches")
struct StoredBoolTests {
    @Test @MainActor func readsBooleansAndLaunchArgumentStrings() throws {
        let suite = "colophon-storedbool-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(defaults.storedBool(forKey: ReadingCenter.preferKEPUBKey) == nil, "nothing stored: the default applies")
        defaults.set(false, forKey: ReadingCenter.preferKEPUBKey)
        #expect(defaults.storedBool(forKey: ReadingCenter.preferKEPUBKey) == false)
        // `-reader.preferKEPUB YES` on the command line arrives as a string.
        defaults.set("YES", forKey: ReadingCenter.preferKEPUBKey)
        #expect(defaults.object(forKey: ReadingCenter.preferKEPUBKey) as? Bool == nil, "what the old read missed")
        #expect(defaults.storedBool(forKey: ReadingCenter.preferKEPUBKey) == true)
        defaults.set("NO", forKey: ReadingCenter.preferKEPUBKey)
        #expect(defaults.storedBool(forKey: ReadingCenter.preferKEPUBKey) == false)
    }
}

@Suite("Reader chrome")
struct ReaderChromeTests {
    @Test func pageMarginsClearTheFloatingControls() {
        let phone = ReaderChromeMetrics.contentInset(safeArea: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0), compactHeight: false)
        #expect(phone.top >= 62 + ReaderChromeMetrics.button, "the close button and title sit above the first line")
        #expect(phone.bottom >= 34 + ReaderChromeMetrics.button, "the scrubber and menu sit below the last line")
        #expect(phone.left == 0 && phone.right == 0)
    }

    @Test func landscapeKeepsSideSafeAreasAndUsesLessHeight() {
        let safeArea = UIEdgeInsets(top: 0, left: 62, bottom: 21, right: 62)
        let landscape = ReaderChromeMetrics.contentInset(safeArea: safeArea, compactHeight: true)
        let portrait = ReaderChromeMetrics.contentInset(safeArea: safeArea, compactHeight: false)
        #expect(landscape.left == 62 && landscape.right == 62, "clear of the sensor housing")
        #expect(landscape.top < portrait.top && landscape.bottom < portrait.bottom)
        #expect(landscape.top >= 16 + 40, "no safe area at the top: still below the controls")
    }
}
