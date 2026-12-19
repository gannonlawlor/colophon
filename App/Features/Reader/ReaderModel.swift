import CWAClient
import Foundation
import LibraryStore
import Observation
import os
@preconcurrency import ReadiumNavigator
@preconcurrency import ReadiumShared
@preconcurrency import ReadiumStreamer
import SwiftUI
import UIKit

/// One open book: opens the file with Readium, builds the navigator, saves the position as the
/// reader moves (with the Kobo span for a KEPUB), and reconciles it with the server's Kobo
/// reading state when the book opens and when the app comes back to the foreground.
@MainActor
@Observable
final class ReaderModel {
    enum LoadState: Equatable {
        case loading
        case ready
        case failed(String)
    }

    /// A message over the page about the Kobo position.
    enum KoboBanner: Equatable {
        /// The reader moved to the Kobo's position; `previous` is where this device was.
        case moved(description: String, previous: Locator?)
        /// The Kobo is somewhere else and this device has unsent reading: offer to go there.
        case offer(description: String, state: KoboReadingState)
        /// A manual check found the same position.
        case inStep
    }

    struct TOCEntry: Identifiable, Equatable {
        let id: Int
        let title: String
        let level: Int
        let link: ReadiumShared.Link
    }

    let book: ReaderBook
    private(set) var state: LoadState = .loading
    private(set) var navigator: (UIViewController & VisualNavigator)?
    private(set) var publication: Publication?
    /// The overlay controls (top and bottom bars).
    var chromeVisible = true
    private(set) var locator: Locator?
    /// 0–1 through the whole book.
    private(set) var totalProgression: Double = 0
    private(set) var chapterTitle: String?
    private(set) var toc: [TOCEntry] = []
    var banner: KoboBanner?
    private(set) var isCheckingKobo = false
    var preferences: ReaderPreferences {
        didSet {
            guard preferences != oldValue else { return }
            preferences.save(to: defaults)
            applyPreferences()
        }
    }
    /// Per-book comic page direction (`auto` follows `ComicInfo.xml`).
    var comicDirection: ReaderPreferences.ComicDirection {
        didSet {
            guard comicDirection != oldValue else { return }
            ReaderPreferences.saveComicDirection(comicDirection, for: book.bookID, in: defaults)
            applyPreferences()
        }
    }
    var colorScheme: ColorScheme = .light {
        didSet { if colorScheme != oldValue { applyPreferences() } }
    }
    /// Zero-based page index for comics (`nil` for reflowable books).
    private(set) var currentPageIndex: Int?

    private let center: ReadingCenter
    private let defaults: UserDefaults
    private var record: ReadingProgressRecord?
    private var saveTask: Task<Void, Never>?
    /// Set after moving to the server's position: the page that move shows is not a move of the
    /// reader's own (without Kobo spans its percentage differs slightly from the Kobo's, and
    /// sending it back would nudge the Kobo).
    private var holdingServerPosition = false
    private let openedAt = Date()
    private let logger = Logger(subsystem: "com.jackabee.colophon", category: "Reader")
    private var inputTokens: Set<InputObservableToken> = []
    private var delegateProxy: NavigatorDelegateProxy?
    /// Turns pages on edge taps and arrow keys. Must be kept: its observers hold it weakly.
    private var navigationAdapter: DirectionalNavigationAdapter?
    /// The Readium objects; kept for the life of the reader.
    private let assetRetriever: AssetRetriever
    private let publicationOpener: PublicationOpener

    var isKEPUB: Bool { book.format.uppercased() == "KEPUB" }
    var isPDF: Bool { book.format.uppercased() == "PDF" }
    var isComic: Bool {
        publication?.conforms(to: .divina) == true || ComicArchive.isComicFormat(book.format)
    }
    var totalPageCount: Int { isComic ? (publication?.readingOrder.count ?? 0) : 0 }
    var publicationDeclaresRTL: Bool { publication?.metadata.readingProgression == .rtl }

    init(book: ReaderBook, center: ReadingCenter, defaults: UserDefaults) {
        self.book = book
        self.center = center
        self.defaults = defaults
        self.preferences = ReaderPreferences.load(from: defaults)
        self.comicDirection = ReaderPreferences.comicDirection(for: book.bookID, in: defaults)
        // Downloaded files only: Readium gets no way to the network.
        let http = NoNetworkHTTPClient()
        let retriever = AssetRetriever(httpClient: http)
        self.assetRetriever = retriever
        self.publicationOpener = PublicationOpener(parser: DefaultPublicationParser(
            httpClient: http, assetRetriever: retriever, pdfFactory: DefaultPDFDocumentFactory()
        ))
    }

    // MARK: - Opening

    /// Opens the file and builds the navigator at the best starting position: this device's
    /// position, or the Kobo's when the server has moved on since (or nothing is saved here).
    func open() async {
        guard state == .loading, navigator == nil else { return }
        record = try? center.store.readingProgress(bookID: book.bookID)
        // Ask the server while the book opens; wait for it only briefly.
        let uuid = book.uuid
        let center = self.center
        let serverCheck = Task { await center.serverState(uuid: uuid) }

        guard let fileURL = FileURL(url: book.fileURL) else {
            state = .failed("The book file could not be found.")
            return
        }
        let publication: Publication
        switch await assetRetriever.retrieve(url: fileURL) {
        case .failure(let error):
            state = .failed("The book file could not be opened. \(error.localizedDescription)")
            return
        case .success(let asset):
            switch await publicationOpener.open(asset: asset, allowUserInteraction: false,
                                                onCreatePublication: ReaderContentPolicy.transform) {
            case .failure(let error):
                state = .failed("This book could not be opened. \(error.localizedDescription)")
                return
            case .success(let opened):
                publication = opened
            }
        }
        self.publication = publication
        await loadTOC(publication)

        let local = record?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
        let server = await Self.value(of: serverCheck, within: .seconds(3))
        var initial = local
        if let server {
            switch KoboPosition.decide(local: record, server: server) {
            case .stay:
                markInStep(with: server)
            case .jump(let state):
                if let target = await locator(for: state, in: publication) {
                    initial = target
                    adoptServer(state, at: target)
                    if local != nil {
                        banner = .moved(description: describe(state, in: publication), previous: local)
                    }
                }
            case .offer(let state):
                banner = .offer(description: describe(state, in: publication), state: state)
            }
        }

        do {
            navigator = try makeNavigator(publication: publication, initial: initial)
        } catch {
            state = .failed("This book could not be shown. \(error.localizedDescription)")
            return
        }
        try? center.store.markOpened(bookID: book.bookID, at: openedAt)
        if record != nil { record?.lastOpenedAt = openedAt }
        state = .ready
    }

    /// The value of a task if it finishes within `limit`, else `nil` (the task keeps running).
    private static func value<T: Sendable>(of task: Task<T?, Never>, within limit: Duration) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await task.value }
            group.addTask { try? await Task.sleep(for: limit); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func makeNavigator(publication: Publication, initial: Locator?) throws -> UIViewController & VisualNavigator {
        let proxy = NavigatorDelegateProxy(model: self)
        delegateProxy = proxy
        let navigator: UIViewController & VisualNavigator
        if publication.conforms(to: .pdf) {
            let pdf = try PDFNavigatorViewController(
                publication: publication, initialLocation: initial,
                config: .init(preferences: preferences.pdf(for: colorScheme)), delegate: proxy
            )
            navigator = pdf
        } else {
            var config = EPUBNavigatorViewController.Configuration()
            if publication.conforms(to: .divina) || ComicArchive.isComicFormat(book.format) {
                config.preferences = preferences.comic(for: colorScheme, direction: comicDirection)
            } else {
                config.preferences = preferences.epub(for: colorScheme)
                config.defaults = EPUBDefaults(pageMargins: 1.0)
            }
            let epub = try EPUBNavigatorViewController(publication: publication, initialLocation: initial, config: config)
            epub.delegate = proxy
            navigator = epub
        }
        let adapter = DirectionalNavigationAdapter()
        adapter.bind(to: navigator)
        navigationAdapter = adapter
        navigator.addObserver(.tap { [weak self] _ in
            guard let self else { return false }
            withAnimation(.easeInOut(duration: 0.2)) { self.chromeVisible.toggle() }
            return true
        }).store(in: &inputTokens)
        return navigator
    }

    private func loadTOC(_ publication: Publication) async {
        let links = (try? await publication.tableOfContents().get()) ?? []
        var entries: [TOCEntry] = []
        if links.isEmpty, publication.conforms(to: .divina) || ComicArchive.isComicFormat(book.format) {
            for (index, link) in publication.readingOrder.enumerated() {
                let explicit = (link.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let label: String
                if !explicit.isEmpty {
                    label = explicit
                } else if link.rels.contains(.cover) {
                    label = "Page \(index + 1) · Cover"
                } else if link.rels.contains(.start) {
                    label = "Page \(index + 1) · Story"
                } else {
                    label = "Page \(index + 1)"
                }
                entries.append(TOCEntry(id: index, title: label, level: 0, link: link))
            }
            toc = entries
            return
        }
        func walk(_ links: [ReadiumShared.Link], level: Int) {
            for link in links {
                let title = (link.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                entries.append(TOCEntry(id: entries.count, title: title.isEmpty ? "Untitled" : title, level: level, link: link))
                walk(link.children, level: level + 1)
            }
        }
        walk(links.isEmpty ? publication.readingOrder : links, level: 0)
        toc = entries
    }

    // MARK: - Navigation

    func go(to entry: TOCEntry) {
        Task { _ = await navigator?.go(to: entry.link, options: .none) }
    }

    /// The progress slider let go: jump to that point of the book.
    func go(toProgression progression: Double) {
        guard let publication else { return }
        let clamped = min(1, max(0, progression))
        Task {
            if isComic, !publication.readingOrder.isEmpty {
                let pageIndex = min(
                    publication.readingOrder.count - 1,
                    max(0, Int((clamped * Double(publication.readingOrder.count - 1)).rounded()))
                )
                _ = await navigator?.go(to: publication.readingOrder[pageIndex], options: .none)
                return
            }
            if let target = await publication.locate(progression: clamped) {
                _ = await navigator?.go(to: target, options: .none)
            }
        }
    }

    func goForward() { Task { _ = await navigator?.goForward(options: .none) } }
    func goBackward() { Task { _ = await navigator?.goBackward(options: .none) } }

    private func applyPreferences() {
        if let epub = navigator as? EPUBNavigatorViewController {
            if isComic {
                epub.submitPreferences(preferences.comic(for: colorScheme, direction: comicDirection))
            } else {
                epub.submitPreferences(preferences.epub(for: colorScheme))
            }
        } else if let pdf = navigator as? PDFNavigatorViewController {
            pdf.submitPreferences(preferences.pdf(for: colorScheme))
        }
    }

    /// The reader's background, matching the theme (for the area behind the bars).
    var backgroundColor: UIColor {
        if isComic {
            return preferences.comicBackgroundColor(for: colorScheme)
        }
        if let epub = navigator as? EPUBNavigatorViewController {
            return epub.settings.effectiveBackgroundColor.uiColor
        }
        return preferences.isDark(for: colorScheme) ? .black : .systemBackground
    }

    // MARK: - Position

    /// Normalized 0–1 progression for display and saving. For fixed-page comics, maps page `0..<N`
    /// cleanly across `0...1` so the final page reaches `1.0` (`100%`).
    nonisolated static func comicProgression(pageIndex: Int, totalPages: Int) -> Double {
        guard totalPages > 1 else { return 1.0 }
        let clamped = min(max(pageIndex, 0), totalPages - 1)
        return Double(clamped) / Double(totalPages - 1)
    }

    /// Readium reported a new position: show it, and save it shortly (after the page settles,
    /// so the Kobo span is read from the page actually shown).
    func locationDidChange(_ locator: Locator) {
        self.locator = locator
        if isComic, let publication, !publication.readingOrder.isEmpty {
            let index = KoboPosition.readingOrderIndex(
                for: locator.href.string,
                hrefs: publication.readingOrder.map(\.href)
            )
            currentPageIndex = index
            if let index {
                let total = publication.readingOrder.count
                totalProgression = Self.comicProgression(pageIndex: index, totalPages: total)
                chapterTitle = "Page \(index + 1) of \(total)"
            } else {
                totalProgression = locator.locations.totalProgression ?? totalProgression
                chapterTitle = locator.title ?? chapterTitle(for: locator)
            }
        } else {
            currentPageIndex = nil
            totalProgression = locator.locations.totalProgression ?? totalProgression
            chapterTitle = locator.title ?? chapterTitle(for: locator)
        }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            await self?.savePosition(locator)
        }
    }

    private func chapterTitle(for locator: Locator) -> String? {
        let href = KoboPosition.normalise(locator.href.string)
        return toc.last { KoboPosition.normalise($0.link.href) == href }?.title
    }

    /// Saves the current position; `immediately` also sends it to the server now when
    /// `scheduleNetworkPush` is true and the sync mode allows it.
    func savePosition(_ locator: Locator, immediately: Bool = false, scheduleNetworkPush: Bool = true) async {
        guard let publication else { return }
        let hrefs = publication.readingOrder.map(\.href)
        let index = KoboPosition.readingOrderIndex(for: locator.href.string, hrefs: hrefs)
        let source = Self.koboSource(for: locator.href.string)
        let sameChapter = record?.koboSource.map { KoboPosition.sourcesMatch($0, source) } ?? false
        var span: String?
        if isKEPUB, let epub = navigator as? EPUBNavigatorViewController {
            let preferred = sameChapter ? record?.koboSpanID : nil
            if case .success(let value) = await epub.evaluateJavaScript(KoboSpanBridge.visibleSpanScript(preferred: preferred)) {
                span = value as? String
            }
        }
        let effectiveTotalProgression: Double?
        if isComic, let index, !hrefs.isEmpty {
            effectiveTotalProgression = Self.comicProgression(pageIndex: index, totalPages: hrefs.count)
        } else {
            effectiveTotalProgression = locator.locations.totalProgression
        }
        let total = (effectiveTotalProgression ?? 0) * 100
        let chapter = (locator.locations.progression ?? 0) * 100
        let status = KoboPosition.status(
            totalProgression: effectiveTotalProgression,
            isLastResource: index == hrefs.count - 1,
            progression: locator.locations.progression,
            isFixedPage: isComic
        )
        let previous = record
        let moved: Bool
        if let previous {
            if let span, let oldSpan = previous.koboSpanID {
                moved = span != oldSpan || !sameChapter
            } else {
                moved = abs((previous.progressPercent ?? -100) - total) >= 0.05 || !sameChapter
            }
        } else {
            moved = true
        }
        let changedStatus = previous?.status != status
        if holdingServerPosition {
            holdingServerPosition = false
            if var held = previous {
                held.locatorJSON = (try? locator.jsonString()) ?? held.locatorJSON
                record = held
                try? center.store.saveReadingProgress(held)
            }
            return
        }
        var next = previous ?? ReadingProgressRecord(bookID: book.bookID)
        next.locatorJSON = (try? locator.jsonString()) ?? next.locatorJSON
        next.chapterTitle = chapterTitle
        next.lastOpenedAt = openedAt
        if moved || changedStatus {
            // Keep the Kobo's own spelling of the chapter path when still in its chapter.
            next.koboSource = sameChapter ? (previous?.koboSource ?? source) : source
            next.koboSpanID = span
            next.progressPercent = total
            next.chapterProgressPercent = chapter
            next.status = status
            next.localUpdatedAt = Date()
            next.needsPush = true
        }
        record = next
        center.savePosition(next, uuid: book.uuid, immediately: immediately && next.needsPush, scheduleNetworkPush: scheduleNetworkPush)
    }

    /// Kobo's `Source`: the chapter's path inside the EPUB, without percent-encoding.
    static func koboSource(for href: String) -> String {
        var value = href.removingPercentEncoding ?? href
        if let hash = value.firstIndex(of: "#") { value = String(value[..<hash]) }
        while value.hasPrefix("/") { value.removeFirst() }
        return value
    }

    /// The reader is closing or the app is leaving: save the latest position and (unless the
    /// sync mode is manual) send it to the server under a background task assertion.
    func flush(awaitPush: Bool = true) async {
        saveTask?.cancel()
        saveTask = nil
        let run: () async -> Void = {
            if let locator = self.navigator?.currentLocation ?? self.locator {
                await self.savePosition(locator, immediately: false, scheduleNetworkPush: false)
            }
            if awaitPush {
                await self.center.pushIfAutomatic(bookID: self.book.bookID, uuid: self.book.uuid)
            } else {
                self.center.pushInBackgroundIfAutomatic(bookID: self.book.bookID, uuid: self.book.uuid)
            }
        }
        if awaitPush {
            await center.withBackgroundTime("Sync reading position", work: run)
        } else {
            await run()
        }
    }

    // MARK: - Kobo

    /// The Readium position for the server's: the Kobo span in its chapter (KEPUB), else the
    /// chapter's progress, else the book's.
    func locator(for state: KoboReadingState, in publication: Publication) async -> Locator? {
        let bookmark = state.bookmark
        if let location = bookmark.location, !location.source.isEmpty,
           let index = KoboPosition.readingOrderIndex(for: location.source, hrefs: publication.readingOrder.map(\.href)),
           var target = await publication.locate(publication.readingOrder[index]) {
            if location.isKoboSpan, isKEPUB {
                target.locations.fragments = [location.value]
            } else if let chapter = bookmark.contentSourceProgressPercent {
                target.locations.progression = min(1, max(0, chapter / 100))
            }
            if let total = bookmark.progressPercent { target.locations.totalProgression = total / 100 }
            return target
        }
        if let total = bookmark.progressPercent {
            return await publication.locate(progression: min(1, max(0, total / 100)))
        }
        return nil
    }

    private func describe(_ state: KoboReadingState, in publication: Publication) -> String {
        var title: String?
        if let source = state.bookmark.location?.source,
           let index = KoboPosition.readingOrderIndex(for: source, hrefs: publication.readingOrder.map(\.href)) {
            let href = KoboPosition.normalise(publication.readingOrder[index].href)
            title = toc.last { KoboPosition.normalise($0.link.href) == href }?.title
        }
        return KoboPosition.describe(state, chapterTitle: title)
    }

    /// The server's position becomes this device's (nothing to send back).
    private func adoptServer(_ state: KoboReadingState, at target: Locator) {
        var next = record ?? ReadingProgressRecord(bookID: book.bookID)
        next.locatorJSON = (try? target.jsonString()) ?? next.locatorJSON
        next.koboSource = state.bookmark.location?.source
        next.koboSpanID = state.bookmark.location?.isKoboSpan == true ? state.bookmark.location?.value : nil
        next.progressPercent = state.bookmark.progressPercent
        next.chapterProgressPercent = state.bookmark.contentSourceProgressPercent
        next.status = state.status == .finished ? .finished : .reading
        next.localUpdatedAt = Date()
        next.serverSyncedAt = Date()
        next.serverPriorityTimestamp = state.priorityTimestamp
        next.needsPush = false
        next.lastOpenedAt = openedAt
        record = next
        holdingServerPosition = true
        center.adoptServerPosition(next)
    }

    private func markInStep(with state: KoboReadingState) {
        guard var next = record else { return }
        next.serverPriorityTimestamp = state.priorityTimestamp ?? next.serverPriorityTimestamp
        record = next
    }

    /// Checks the server again (foreground, or the menu's "Sync Position").
    func checkKobo(manual: Bool = false) async {
        guard let publication, state == .ready, !isCheckingKobo else { return }
        isCheckingKobo = true
        defer { isCheckingKobo = false }
        // Make sure this device's latest position is saved before comparing.
        saveTask?.cancel()
        if let current = navigator?.currentLocation ?? locator { await savePosition(current, scheduleNetworkPush: false) }
        guard let server = await center.serverState(uuid: book.uuid) else {
            if manual { await center.push(bookID: book.bookID, uuid: book.uuid) }
            return
        }
        switch KoboPosition.decide(local: record, server: server) {
        case .stay:
            markInStep(with: server)
            if record?.needsPush == true, manual || center.positionSyncMode == .whileReading {
                await center.push(bookID: book.bookID, uuid: book.uuid)
            }
            if manual { banner = .inStep }
        case .jump(let state):
            guard let target = await locator(for: state, in: publication) else { return }
            let previous = navigator?.currentLocation
            adoptServer(state, at: target)
            saveTask?.cancel()
            _ = await navigator?.go(to: target, options: .none)
            banner = .moved(description: describe(state, in: publication), previous: previous)
        case .offer(let state):
            banner = .offer(description: describe(state, in: publication), state: state)
        }
    }

    /// The banner's action: go back (after a move) or jump (an offer).
    func acceptBanner() {
        guard let banner, let publication else { return }
        self.banner = nil
        switch banner {
        case .moved(_, let previous):
            guard let previous else { return }
            Task { _ = await navigator?.go(to: previous, options: .none) }
        case .offer(_, let state):
            Task {
                guard let target = await locator(for: state, in: publication) else { return }
                adoptServer(state, at: target)
                saveTask?.cancel()
                _ = await navigator?.go(to: target, options: .none)
            }
        case .inStep:
            break
        }
    }

    /// The Kobo span on the visible page (tests and diagnostics).
    func visibleKoboSpan() async -> String? {
        guard let epub = navigator as? EPUBNavigatorViewController else { return nil }
        if case .success(let value) = await epub.evaluateJavaScript(KoboSpanBridge.visibleSpanScript(preferred: nil)) {
            return value as? String
        }
        return nil
    }

    /// What the reader last saved (the debug overlay in UI tests).
    var savedRecord: ReadingProgressRecord? { record }
}

/// Readium's delegate protocols are class-bound and called on the main actor; this forwards
/// to the model without the model having to conform to Readium's protocols.
@MainActor
final class NavigatorDelegateProxy: NSObject, EPUBNavigatorDelegate, PDFNavigatorDelegate {
    weak var model: ReaderModel?

    init(model: ReaderModel) {
        self.model = model
    }

    func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {
        model?.locationDidChange(locator)
    }

    func navigator(_ navigator: Navigator, presentError error: NavigatorError) {}

    /// EPUB pages keep clear of the reader's floating controls. PDFs keep Readium's own
    /// layout (the page fitted to the screen; the controls pass over it).
    func navigatorContentInset(_ navigator: VisualNavigator) -> UIEdgeInsets? {
        // Fixed-layout books (comics, picture books) are fitted to the screen like PDFs.
        guard navigator is EPUBNavigatorViewController, navigator.publication.metadata.layout != .fixed else { return nil }
        let view = navigator.view
        return ReaderChromeMetrics.contentInset(
            safeArea: view?.window?.safeAreaInsets ?? .zero,
            compactHeight: view?.traitCollection.verticalSizeClass == .compact
        )
    }

    /// A link the reader tapped: opened outside the reader (never inside the book's web view).
    func navigator(_ navigator: Navigator, presentExternalURL url: URL) {
        ReaderContentPolicy.open(url)
    }

    func navigator(_ navigator: Navigator, didFailToLoadResourceAt href: RelativeURL, withError error: ReadError) {
        Logger(subsystem: "com.jackabee.colophon", category: "Reader")
            .error("Resource failed to load: \(href.string, privacy: .private)")
    }
}
