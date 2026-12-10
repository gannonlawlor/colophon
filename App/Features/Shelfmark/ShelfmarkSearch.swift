#if SHELFMARK
import LibraryStore
import Observation
import SwiftUI

/// Metadata search on the Shelfmark server, with each result checked against the library.
@MainActor
@Observable
final class ShelfmarkSearchModel {
    struct Result: Identifiable, Equatable {
        var book: ShelfmarkBook
        /// The CWA library book it matches (ISBN, then title and author), if any.
        var libraryBookID: Int?
        var id: String { book.id }
        /// Ours, or the server's own library check when ours found nothing.
        var isInLibrary: Bool { libraryBookID != nil || book.library?.ownsEbook == true }
    }

    enum Phase: Equatable {
        case idle
        case searching
        case loaded
        case failed(String)
    }

    var text = ""
    private(set) var results: [Result] = []
    private(set) var phase: Phase = .idle
    private(set) var hasMore = false
    private(set) var label: String?
    /// The search that produced `results` (for paging).
    private var current: ShelfmarkSearchQuery?
    private var task: Task<Void, Never>?
    private let client: ShelfmarkClient
    private let matcher: ShelfmarkLibraryMatcher

    init(client: ShelfmarkClient, store: LibraryStore) {
        self.client = client
        self.matcher = ShelfmarkLibraryMatcher(store: store)
    }

    func submit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        run(ShelfmarkSearchRequest(text: trimmed))
    }

    /// Runs a request (typed, or handed over by another screen).
    func run(_ request: ShelfmarkSearchRequest) {
        if let text = request.text { self.text = text }
        label = request.label
        task?.cancel()
        phase = .searching
        results = []
        hasMore = false
        task = Task {
            do {
                var query = ShelfmarkSearchQuery(text: request.text, fields: request.fields, sort: request.sort)
                var page = try await client.search(query)
                // An ISBN the provider does not know: try the title and author instead.
                if page.books.isEmpty, let title = request.fallbackTitle, !title.isEmpty {
                    query = ShelfmarkSearchQuery(text: [title, request.fallbackAuthors ?? ""].filter { !$0.isEmpty }.joined(separator: " "))
                    page = try await client.search(query)
                    self.text = query.text ?? self.text
                }
                guard !Task.isCancelled else { return }
                current = query
                results = await match(page.books)
                hasMore = page.hasMore
                phase = .loaded
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(ShelfmarkCenter.message(for: error))
            }
        }
    }

    func loadMore() {
        guard hasMore, phase == .loaded, var query = current else { return }
        query.page += 1
        phase = .searching
        task = Task {
            do {
                let page = try await client.search(query)
                current = query
                let known = Set(results.map(\.id))
                results += await match(page.books.filter { !known.contains($0.id) })
                hasMore = page.hasMore && !page.books.isEmpty
                phase = .loaded
            } catch {
                phase = .failed(ShelfmarkCenter.message(for: error))
            }
        }
    }

    private func match(_ books: [ShelfmarkBook]) async -> [Result] {
        let matcher = self.matcher
        let ids = await Task.detached { matcher.libraryBookIDs(for: books) }.value
        return books.map { Result(book: $0, libraryBookID: ids[$0.id]) }
    }
}

/// The Find Book tab: the Shelfmark place on a stack of its own. A search asked for elsewhere
/// (scan, wishlist, link, intent) starts the stack again, so it is not hidden under a book page.
struct FindBookTab: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        NavigationStack {
            ShelfmarkHomeView()
                .browseDestinations()
        }
        .id(app.shelfmark.searchRequestID)
    }
}

/// The Shelfmark place ("Find Book"): search, with Downloads and Requests in the toolbar.
struct ShelfmarkHomeView: View {
    @Environment(AppModel.self) private var app
    @State private var model: ShelfmarkSearchModel?

    var body: some View {
        let center = app.shelfmark!
        let showsRequests = center.capabilities?.hasRequests == true || center.capabilities?.canReviewRequests == true
        Group {
            if let model {
                ShelfmarkSearchResults(model: model)
            } else if case .unavailable(let message) = center.state {
                ContentUnavailableView {
                    Label("Shelfmark Unavailable", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { Task { await center.refresh() } }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Find Book")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink {
                    ShelfmarkDownloadsView()
                } label: {
                    Label("Downloads", systemImage: "arrow.down.circle")
                        .badge(center.downloads.activeCount)
                }
                .accessibilityIdentifier("shelfmark.downloads")
            }
            if showsRequests {
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink {
                        ShelfmarkRequestsView()
                    } label: {
                        Label("Requests", systemImage: "tray")
                    }
                    .accessibilityIdentifier("shelfmark.requests")
                }
            }
        }
        .onAppear {
            if model == nil, let client = center.client {
                model = ShelfmarkSearchModel(client: client, store: app.store)
            }
            takePendingSearch()
        }
        .onChange(of: center.pendingSearch) { takePendingSearch() }
        .onChange(of: center.client === nil) {
            // A new connection gets a new search.
            model = center.client.map { ShelfmarkSearchModel(client: $0, store: app.store) }
        }
    }

    private func takePendingSearch() {
        guard let request = app.shelfmark.pendingSearch, let model else { return }
        app.shelfmark.pendingSearch = nil
        model.run(request)
    }
}

/// The search field and the result cards.
private struct ShelfmarkSearchResults: View {
    @Bindable var model: ShelfmarkSearchModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 260 : 150), spacing: 16, alignment: .top)]
    }

    var body: some View {
        ScrollView {
            if let label = model.label {
                Text(label)
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
            }
            LazyVGrid(columns: columns, spacing: 20) {
                ForEach(model.results) { result in
                    NavigationLink {
                        ShelfmarkBookScreen(book: result.book, libraryBookID: result.libraryBookID)
                    } label: {
                        ShelfmarkResultCard(result: result)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("shelfmark.result")
                    .onAppear {
                        if result.id == model.results.last?.id { model.loadMore() }
                    }
                }
            }
            .padding()
            if model.phase == .searching {
                ProgressView().padding()
                    .accessibilityIdentifier("shelfmark.searching")
            }
        }
        .accessibilityIdentifier("shelfmark.results")
        .overlay {
            switch model.phase {
            case .idle where model.results.isEmpty:
                ContentUnavailableView("Search Shelfmark", systemImage: "magnifyingglass",
                                       description: Text("Find a book by title, author or ISBN. Books already in your library are marked."))
            case .loaded where model.results.isEmpty:
                ContentUnavailableView.search(text: model.text)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Search Failed", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { model.submit() }
                }
                .accessibilityIdentifier("shelfmark.searchError")
            default:
                EmptyView()
            }
        }
        .searchable(text: $model.text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Title, author or ISBN")
        .onSubmit(of: .search) { model.submit() }
    }
}

/// One result: cover, title, author, year, and the In Library mark.
struct ShelfmarkResultCard: View {
    let result: ShelfmarkSearchModel.Result

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ShelfmarkCover(url: result.book.coverURL, title: result.book.title, authors: result.book.authorLine)
                .aspectRatio(2 / 3, contentMode: .fit)
                .frame(maxWidth: .infinity)
            Text(result.book.title)
                .font(.subheadline.bold())
                .lineLimit(3)
            Text(result.book.authorLine)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            if let year = result.book.publishYear {
                Text(String(year)).font(.caption2).foregroundStyle(.secondary)
            }
            // Below the cover, not on it: a placeholder cover prints the title where a badge would sit.
            if result.isInLibrary {
                InLibraryBadge()
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([
            result.book.title, result.book.authorLine.isEmpty ? nil : "by \(result.book.authorLine)",
            result.book.publishYear.map(String.init), result.isInLibrary ? "In your library" : nil,
        ].compactMap { $0 }.joined(separator: ", "))
    }
}

struct InLibraryBadge: View {
    var body: some View {
        Label("In Library", systemImage: "checkmark.circle.fill")
            .font(.caption2.bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(.green, in: .capsule)
            .foregroundStyle(.white)
            .accessibilityIdentifier("shelfmark.inLibrary")
    }
}

/// A cover from the Shelfmark server, loaded through the client (so session and key auth both
/// work), cached in memory.
struct ShelfmarkCover: View {
    let url: String?
    let title: String
    let authors: String
    @Environment(AppModel.self) private var app
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                CoverPlaceholder(title: title, authors: authors)
            }
        }
        .clipShape(.rect(cornerRadius: 6))
        .accessibilityHidden(true)
        .task(id: url) {
            guard let url, let client = app.shelfmark.client else { return }
            if let cached = ShelfmarkCoverCache.shared.image(for: url) { image = cached; return }
            if let data = try? await client.coverData(url), let loaded = UIImage(data: data) {
                ShelfmarkCoverCache.shared.store(loaded, for: url)
                image = loaded
            }
        }
    }
}

@MainActor
final class ShelfmarkCoverCache {
    static let shared = ShelfmarkCoverCache()
    private let cache = NSCache<NSString, UIImage>()
    init() { cache.countLimit = 300 }
    func image(for url: String) -> UIImage? { cache.object(forKey: url as NSString) }
    func store(_ image: UIImage, for url: String) { cache.setObject(image, forKey: url as NSString) }
}
#endif
