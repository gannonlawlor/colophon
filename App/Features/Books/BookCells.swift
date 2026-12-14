import LibraryStore
import SwiftUI

/// Formatting shared by cells and the detail screen.
enum BookText {
    /// "5", "1.5": a series position without a pointless ".0".
    static func seriesPosition(_ index: Double) -> String {
        index.rounded() == index ? String(Int(index)) : index.formatted(.number.precision(.fractionLength(0...2)))
    }

    /// "Sherlock Holmes #5", or just the name when there is no index.
    static func series(_ name: String?, _ index: Double?) -> String? {
        guard let name else { return nil }
        guard let index else { return name }
        return "\(name) #\(seriesPosition(index))"
    }

    /// The VoiceOver description of a book in a list or grid.
    static func accessibilityLabel(_ item: BookListItem) -> String {
        var parts = [item.title]
        if !item.authors.isEmpty { parts.append("by \(item.authors)") }
        if let name = item.seriesName {
            parts.append(item.seriesIndex.map { "\(name), book \(seriesPosition($0))" } ?? name)
        }
        if item.isRead { parts.append("read") }
        if item.isArchived { parts.append("archived") }
        return parts.joined(separator: ", ")
    }
}

/// Small read/archived markers.
struct BookStatusIcons: View {
    let isRead: Bool
    let isArchived: Bool
    var axis: Axis = .vertical

    var body: some View {
        let layout = axis == .vertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        layout {
            if isRead {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel("Read")
            }
            if isArchived {
                Image(systemName: "archivebox.fill")
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Archived")
            }
        }
        .font(.footnote)
        .imageScale(.medium)
    }
}

/// A list row: thumbnail, title, authors, series and markers. Shows a placeholder with the same
/// shape until its row is loaded.
struct BookListRow: View {
    let item: BookListItem?
    @ScaledMetric(relativeTo: .body) private var thumbnailWidth: CGFloat = 46
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let accessible = dynamicTypeSize.isAccessibilitySize
        let width = min(thumbnailWidth, 72)
        HStack(alignment: .top, spacing: 12) {
            Group {
                if let item {
                    BookCoverView(book: item, width: width, cornerRadius: 4)
                } else {
                    RoundedRectangle(cornerRadius: 4).fill(.quaternary).aspectRatio(2 / 3, contentMode: .fit)
                }
            }
            .frame(width: width)
            VStack(alignment: .leading, spacing: 2) {
                Text(item?.title ?? "Loading title")
                    .font(.headline)
                    .lineLimit(accessible ? nil : 2)
                Text(item?.authors ?? "Loading author")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(accessible ? nil : 1)
                if let series = BookText.series(item?.seriesName, item?.seriesIndex) {
                    Label(series, systemImage: "books.vertical")
                        .labelStyle(.titleOnly)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(accessible ? nil : 1)
                }
                if let item {
                    ReadingProgressBar(bookID: item.id)
                        .frame(maxWidth: 160)
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let item {
                BookStatusIcons(isRead: item.isRead, isArchived: item.isArchived)
            }
        }
        .redacted(reason: item == nil ? .placeholder : [])
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.map(BookText.accessibilityLabel) ?? "Loading")
    }
}

/// A grid cell: cover, title and authors, with reserved text lines so every cell has the same
/// height whether or not its row or cover has arrived.
struct BookGridCell: View {
    let item: BookListItem?
    let width: CGFloat
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let accessible = dynamicTypeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if let item {
                    BookCoverView(book: item, width: width)
                        .overlay(alignment: .bottomTrailing) {
                            if item.isRead || item.isArchived {
                                BookStatusIcons(isRead: item.isRead, isArchived: item.isArchived, axis: .horizontal)
                                    .padding(4)
                                    .background(.ultraThinMaterial, in: .capsule)
                                    .padding(4)
                            }
                        }
                        .overlay(alignment: .bottom) {
                            ReadingProgressBar(bookID: item.id)
                                .padding(.horizontal, 6)
                                .padding(.bottom, item.isRead || item.isArchived ? 30 : 6)
                        }
                } else {
                    RoundedRectangle(cornerRadius: 6).fill(.quaternary).aspectRatio(2 / 3, contentMode: .fit)
                }
            }
            .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(item?.title ?? " ")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(accessible ? 3 : 1, reservesSpace: true)
                Text(item?.authors ?? " ")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(accessible ? 2 : 1, reservesSpace: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.map(BookText.accessibilityLabel) ?? "Loading")
    }
}
