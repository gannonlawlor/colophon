import LibraryStore
import SwiftUI

/// A thin reading-progress bar for cells: shown for books started here or on the Kobo, hidden
/// once finished (the read checkmark covers that) and for books never opened.
struct ReadingProgressBar: View {
    let bookID: Int
    @Environment(ReadingCenter.self) private var reading: ReadingCenter?

    var body: some View {
        if let percent = Self.percent(bookID: bookID, in: reading?.overview ?? .empty) {
            ProgressView(value: percent, total: 100)
                .progressViewStyle(.linear)
                .tint(.accentColor)
                .accessibilityLabel("Reading progress")
                .accessibilityValue("\(Int(percent.rounded())) percent")
        }
    }

    /// The percentage to show, or `nil` when there is nothing to show.
    static func percent(bookID: Int, in overview: ReadingOverview) -> Double? {
        guard !overview.finished.contains(bookID), let value = overview.progress[bookID], value >= 0.5 else { return nil }
        return min(value, 100)
    }
}

/// The Library's "Continue Reading" shelf: books being read, most recently opened first. A tap
/// opens the reader (downloading the book first when it is not on this device).
struct ContinueReadingShelf: View {
    @Environment(AppModel.self) private var app
    @ScaledMetric(relativeTo: .body) private var coverWidth: CGFloat = 72

    var body: some View {
        let reading = app.reading
        let books = Array(reading.overview.continueReading.prefix(12))
        if !books.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Continue Reading")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(books) { book in
                            Button {
                                reading.read(bookID: book.id)
                            } label: {
                                ContinueReadingCard(book: book, width: min(coverWidth, 110), activity: reading.activities[book.id])
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("library.continueReading.book")
                            .contextMenu {
                                NavigationLink(value: BrowseRoute.book(book.id)) {
                                    Label("Show Details", systemImage: "info.circle")
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollClipDisabled()
            }
            .padding(.bottom, 4)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("library.continueReading")
        }
    }
}

private struct ContinueReadingCard: View {
    let book: BookListItem
    let width: CGFloat
    let activity: ReadingCenter.DownloadActivity?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            BookCoverView(book: book, width: width, cornerRadius: 4)
                .overlay {
                    if case .downloading(_, let fraction) = activity {
                        ZStack {
                            Color.black.opacity(0.35)
                            ProgressView(value: fraction ?? 0)
                                .progressViewStyle(.circular)
                                .tint(.white)
                        }
                        .clipShape(.rect(cornerRadius: 4))
                    }
                }
                .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
            ReadingProgressBar(bookID: book.id)
            Text(book.title)
                .font(.caption.weight(.semibold))
                .lineLimit(2, reservesSpace: true)
        }
        .frame(width: width)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the book")
    }
}
