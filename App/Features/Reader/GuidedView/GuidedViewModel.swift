import CoreGraphics
import Foundation
import Observation
import PanelKit

/// Guided View of one comic: which page and which stop on it, and the pages around it, decoded
/// and searched for panels ahead of time.
@MainActor
@Observable
final class GuidedViewModel {
    /// What is on the screen.
    struct Frame: Equatable {
        var page: Int
        var index: Int
        var steps: [GuidedStep]
        /// `nil` when the page could not be decoded.
        var image: CGImage?

        var step: GuidedStep { steps[index] }

        /// "Panel 2 of 6", or `nil` on a whole page.
        var panelCaption: String? {
            guard case .panel = step else { return nil }
            let panels = steps.indices.filter { steps[$0] != .page }
            guard let number = panels.firstIndex(of: index) else { return nil }
            return "Panel \(number + 1) of \(panels.count)"
        }

        static func == (a: Frame, b: Frame) -> Bool {
            a.page == b.page && a.index == b.index && a.steps == b.steps && a.image === b.image
        }
    }

    /// Where to come in on a page.
    enum Entry: Equatable {
        case first, last, step(Int)
    }

    let pageCount: Int
    private(set) var frame: Frame?
    /// The page asked for is still being decoded.
    private(set) var isPreparing = false
    var direction: ReadingDirection { didSet { if direction != oldValue { rebuild() } } }
    var fullPage: GuidedFullPage { didSet { if fullPage != oldValue { rebuild() } } }
    /// Pages the reader asked to see whole.
    private(set) var wholePages: Set<Int>

    private let read: @MainActor (Int) async -> Data?
    private let cache: PanelCache?
    private let onMove: @MainActor (GuidedViewModel) -> Void
    private let onWholePagesChange: @MainActor (Set<Int>) -> Void
    private var pages: [Int: PreparedComicPage] = [:]
    private var preparing: [Int: Task<PreparedComicPage, Never>] = [:]
    /// The latest request wins when pages arrive out of order.
    private var request = 0

    init(
        pageCount: Int,
        direction: ReadingDirection,
        fullPage: GuidedFullPage,
        wholePages: Set<Int> = [],
        cache: PanelCache? = nil,
        read: @escaping @MainActor (Int) async -> Data?,
        onMove: @escaping @MainActor (GuidedViewModel) -> Void = { _ in },
        onWholePagesChange: @escaping @MainActor (Set<Int>) -> Void = { _ in }
    ) {
        self.pageCount = pageCount
        self.direction = direction
        self.fullPage = fullPage
        self.wholePages = wholePages
        self.cache = cache
        self.read = read
        self.onMove = onMove
        self.onWholePagesChange = onWholePagesChange
    }

    // MARK: Moving

    /// On the last stop of the last page.
    var isAtEnd: Bool {
        guard let frame else { return false }
        return frame.page == pageCount - 1 && frame.index == frame.steps.count - 1
    }

    /// The next stop. False at the end of the comic.
    @discardableResult
    func advance() async -> Bool {
        guard let frame, !isPreparing else { return true }
        if frame.index + 1 < frame.steps.count {
            show(page: frame.page, index: frame.index + 1)
        } else if frame.page + 1 < pageCount {
            await go(toPage: frame.page + 1, entry: .first)
        } else {
            return false
        }
        return true
    }

    /// The stop before. False at the start of the comic.
    @discardableResult
    func goBack() async -> Bool {
        guard let frame, !isPreparing else { return true }
        if frame.index > 0 {
            show(page: frame.page, index: frame.index - 1)
        } else if frame.page > 0 {
            await go(toPage: frame.page - 1, entry: .last)
        } else {
            return false
        }
        return true
    }

    func go(toPage page: Int, entry: Entry = .first) async {
        guard pageCount > 0 else { return }
        let page = min(pageCount - 1, max(0, page))
        request += 1
        let mine = request
        if pages[page] == nil {
            isPreparing = true
            let prepared = await prepare(page).value
            guard mine == request else { return }
            pages[page] = prepared
        }
        isPreparing = false
        let count = steps(of: page).count
        switch entry {
        case .first: show(page: page, index: 0)
        case .last: show(page: page, index: count - 1)
        case .step(let index): show(page: page, index: min(count - 1, max(0, index)))
        }
        prefetch(around: page)
    }

    /// Stops the work in the background; the reader left Guided View.
    func stop() {
        request += 1
        preparing.values.forEach { $0.cancel() }
        preparing = [:]
        pages = [:]
    }

    // MARK: Whole pages

    /// The current page has panels, or had until the reader asked for it whole.
    var canToggleWholePage: Bool {
        guard let frame else { return false }
        return pages[frame.page]?.layout.isWholePage == false
    }

    var showsCurrentPageWhole: Bool { frame.map { wholePages.contains($0.page) } ?? false }

    func toggleWholePage() {
        guard let frame, canToggleWholePage else { return }
        if wholePages.remove(frame.page) == nil { wholePages.insert(frame.page) }
        onWholePagesChange(wholePages)
        show(page: frame.page, index: 0)
    }

    // MARK: Pages

    private func steps(of page: Int) -> [GuidedStep] {
        guard let prepared = pages[page] else { return [.page] }
        return GuidedStep.steps(for: prepared.layout.ordered(for: direction), fullPage: fullPage, showWhole: wholePages.contains(page))
    }

    private func show(page: Int, index: Int) {
        let steps = steps(of: page)
        frame = Frame(page: page, index: min(index, steps.count - 1), steps: steps, image: pages[page]?.image)
        onMove(self)
    }

    /// The order or the stops changed: stay on the same panel.
    private func rebuild() {
        guard let frame else { return }
        let steps = steps(of: frame.page)
        show(page: frame.page, index: steps.firstIndex(of: frame.step) ?? 0)
    }

    private func prepare(_ page: Int) -> Task<PreparedComicPage, Never> {
        if let task = preparing[page] { return task }
        let read = read, cache = cache
        let task = Task { () -> PreparedComicPage in
            let known = await cache?.layout(page: page)
            guard !Task.isCancelled, let data = await read(page) else {
                return PreparedComicPage(image: nil, layout: PanelLayout(panels: [], confidence: 0))
            }
            let prepared = await ComicPagePreparer.prepare(data, known: known)
            if known == nil, prepared.image != nil { await cache?.store(prepared.layout, page: page) }
            return prepared
        }
        preparing[page] = task
        return task
    }

    /// Gets the neighbours ready and lets go of the rest: decoded pages are large.
    private func prefetch(around page: Int) {
        let near = [page + 1, page - 1].filter { (0..<pageCount).contains($0) }
        for (other, task) in preparing where other != page && !near.contains(other) {
            task.cancel()
            preparing[other] = nil
        }
        pages = pages.filter { $0.key == page || near.contains($0.key) }
        preparing[page] = nil
        for other in near where pages[other] == nil && preparing[other] == nil {
            let task = prepare(other)
            Task { [weak self] in
                let prepared = await task.value
                guard let self, self.preparing[other] == task else { return }
                self.preparing[other] = nil
                self.pages[other] = prepared
            }
        }
    }
}
