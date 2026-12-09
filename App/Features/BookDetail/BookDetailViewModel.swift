import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import Observation

/// The network actions the detail screen uses. `live` wires the signed-in client and sync
/// engine; tests pass closures.
struct BookDetailActions: Sendable {
    /// Fetches `/ajax/book` (rating, formats, sizes, dates) and writes it into the index.
    var refreshDetails: @Sendable (_ bookID: Int, _ uuid: String) async throws -> Void
    /// Reads the edit form's identifiers and writes them into the index.
    var loadIdentifiers: @Sendable (_ bookID: Int) async throws -> Void
    /// Downloads one format to a temporary file and returns it.
    var download: @Sendable (_ bookID: Int, _ format: String, _ title: String, _ progress: @escaping DownloadProgressHandler) async throws -> URL

    static func live(client: CWAClient, engine: SyncEngine) -> BookDetailActions {
        BookDetailActions(
            refreshDetails: { bookID, uuid in
                if let details = try await client.bookDetails(uuid: uuid), details.id == bookID {
                    try engine.apply(details: details)
                }
            },
            loadIdentifiers: { bookID in
                try engine.apply(editForm: try await client.editForm(bookID: bookID))
            },
            download: { bookID, format, title, progress in
                try await client.downloadBook(bookID: bookID, format: format, fallbackName: title, progress: progress).fileURL
            }
        )
    }
}

/// Book detail: follows the stored book, refreshes its on-demand data without blocking what is
/// already local, renders the description, and runs downloads.
@MainActor
@Observable
final class BookDetailViewModel {
    enum RefreshState: Equatable {
        case idle, refreshing, done
        /// Non-blocking: the stored details stay on screen.
        case failed(String)
    }

    enum DownloadState: Equatable {
        case idle
        /// `fraction` is `nil` while the size is unknown.
        case downloading(format: String, fraction: Double?)
        case ready(URL)
        case failed(String)
    }

    let bookID: Int
    private(set) var detail: BookDetail?
    /// `false` until the first value arrived; `true` with `detail == nil` means the book is gone.
    private(set) var hasLoaded = false
    private(set) var description: AttributedString?
    private(set) var seriesBooks: [BookListItem] = []
    private(set) var refreshState: RefreshState = .idle
    private(set) var download: DownloadState = .idle

    private let store: LibraryStore
    private let actions: BookDetailActions?
    /// Whether the account may read the edit form (identifiers); `nil` when unknown.
    private let canEdit: Bool?
    private var renderedComments: String?
    private var downloadTask: Task<Void, Never>?

    init(bookID: Int, store: LibraryStore, actions: BookDetailActions?, canEdit: Bool?) {
        self.bookID = bookID
        self.store = store
        self.actions = actions
        self.canEdit = canEdit
    }

    // MARK: - Local data

    /// Follows the stored book until cancelled.
    func follow() async {
        do {
            for try await value in store.observeBookDetail(id: bookID) {
                apply(value)
            }
        } catch {}
    }

    func apply(_ value: BookDetail?) {
        detail = value
        hasLoaded = true
        let comments = value?.comments
        if comments != renderedComments {
            renderedComments = comments
            let trimmed = comments?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rendered = trimmed.isEmpty ? nil : DescriptionRenderer.render(trimmed)
            description = rendered.flatMap { $0.characters.isEmpty ? nil : $0 }
        }
        loadSeries()
    }

    private func loadSeries() {
        guard let series = detail?.series else {
            seriesBooks = []
            return
        }
        var filter = BookFilter()
        filter.seriesIDs = [series.id]
        filter.archived = .include
        seriesBooks = (try? store.books(matching: BookQuery(sort: .series, ascending: true, filter: filter), limit: 200)) ?? []
    }

    /// Whether the identifiers shown are known (loaded at least once).
    var identifiersKnown: Bool { detail?.enrichment.identifiersAt != nil }

    /// Identifiers need the edit role (they come from the edit form).
    var canLoadIdentifiers: Bool { canEdit != false && actions != nil }

    // MARK: - Refresh

    /// Fetches the book's details and identifiers in the background; the stored values stay on
    /// screen and update when the results are written to the index.
    func refresh() async {
        guard let actions, refreshState != .refreshing else { return }
        guard let uuid = detail?.item.uuid ?? (try? store.bookDetail(id: bookID))?.item.uuid else { return }
        refreshState = .refreshing
        let bookID = self.bookID
        let wantsIdentifiers = canLoadIdentifiers
        // Both run to completion even if the screen closes: their results go into the index.
        let details = Task { try await actions.refreshDetails(bookID, uuid) }
        let identifiers = wantsIdentifiers ? Task { try await actions.loadIdentifiers(bookID) } : nil
        var failure: (any Error)?
        do { try await details.value } catch { failure = failure ?? error }
        do { try await identifiers?.value } catch { failure = failure ?? error }
        if let failure, !(failure is CancellationError) {
            refreshState = .failed(Self.refreshMessage(for: failure))
        } else {
            refreshState = .done
        }
    }

    /// A format was uploaded for this book: read its formats again.
    func refreshAfterFormatUpload() async {
        guard let actions, let uuid = detail?.item.uuid else { return }
        try? await actions.refreshDetails(bookID, uuid)
    }

    static func refreshMessage(for error: any Error) -> String {
        "Couldn’t refresh from the server. \(AppModel.message(for: error)) Showing saved details."
            .replacingOccurrences(of: " The library is still available.", with: "")
    }

    // MARK: - Download

    /// Formats to offer, EPUB first, then by name.
    var downloadFormats: [BookFormatInfo] {
        (detail?.formats ?? []).sorted { lhs, rhs in
            if (lhs.format == "EPUB") != (rhs.format == "EPUB") { return lhs.format == "EPUB" }
            return lhs.format < rhs.format
        }
    }

    var isDownloading: Bool {
        if case .downloading = download { return true }
        return false
    }

    func startDownload(format: String) {
        guard let actions, let detail, !isDownloading else { return }
        let bookID = detail.id
        let title = detail.item.title
        download = .downloading(format: format, fraction: nil)
        downloadTask = Task { [weak self] in
            do {
                let url = try await actions.download(bookID, format, title) { received, expected in
                    guard let expected, expected > 0 else { return }
                    let fraction = min(1, Double(received) / Double(expected))
                    Task { @MainActor in self?.reportProgress(format: format, fraction: fraction) }
                }
                self?.download = .ready(url)
            } catch is CancellationError {
                self?.download = .idle
            } catch {
                self?.download = .failed("Download failed. \(AppModel.message(for: error))")
            }
        }
    }

    private func reportProgress(format: String, fraction: Double) {
        guard case .downloading(let current, _) = download, current == format else { return }
        download = .downloading(format: format, fraction: fraction)
    }

    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        download = .idle
    }

    /// The share sheet closed: remove the temporary file.
    func finishSharing() {
        if case .ready(let url) = download {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        download = .idle
    }

    func dismissDownloadError() {
        if case .failed = download { download = .idle }
    }
}
