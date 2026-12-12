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
