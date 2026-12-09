import LibraryStore
import SwiftUI

/// Phase 1 placeholder: the synced book count and a plain title list, live from the store.
/// Phase 2 replaces it with the real browsing UI.
struct LibraryPlaceholderView: View {
    @Environment(AppModel.self) private var app
    @State private var count = LiveQuery(0)
    @State private var books = LiveQuery<[BookListItem]>([])

    private static let query = BookQuery(sort: .title, ascending: true, filter: {
        var filter = BookFilter()
        filter.archived = .include
        return filter
    }())

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(count.value == 1 ? "1 book" : "\(count.value) books")
                        .font(.headline)
                        .accessibilityIdentifier("library.bookCount")
                    if case .running(let progress) = app.syncActivity {
                        Text(progress.map(SyncStatusText.detail).map { "Syncing \($0)" } ?? "Syncing…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if case .failed(let message) = app.syncActivity {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                    }
                }
                Section {
                    ForEach(books.value) { book in
                        VStack(alignment: .leading) {
                            Text(book.title)
                            Text(book.authors).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Library")
            .refreshable { app.refresh() }
            .task { await count.follow(app.store.observeTotalBookCount()) }
            .task { await books.follow(app.store.observeBooks(matching: Self.query, limit: 5_000)) }
        }
    }
}
