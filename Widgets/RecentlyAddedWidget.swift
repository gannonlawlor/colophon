import SwiftUI
import WidgetKit

/// The newest books in the library, from the snapshot the app writes after each sync. Small:
/// the newest book; medium: three covers; large: a list of six. Every book opens in the app.
@main
struct ColophonWidgets: WidgetBundle {
    var body: some Widget {
        RecentlyAddedWidget()
    }
}

struct RecentlyAddedWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: RecentlyAddedSnapshot.widgetKind, provider: RecentlyAddedProvider()) { entry in
            RecentlyAddedWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Recently Added")
        .description("The newest books in your library.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct RecentlyAddedEntry: TimelineEntry {
    var date: Date
    var snapshot: RecentlyAddedSnapshot
    /// Folder holding the cover files (`nil` in previews).
    var folder: URL?

    func cover(_ book: RecentlyAddedSnapshot.Book) -> UIImage? {
        guard let folder, let file = book.coverFile else { return nil }
        return UIImage(contentsOfFile: folder.appendingPathComponent(file).path)
    }
}

struct RecentlyAddedProvider: TimelineProvider {
    private var folder: URL? {
        RecentlyAddedSnapshot.folder(appGroup: Bundle.main.object(forInfoDictionaryKey: "ColophonAppGroup") as? String)
    }

    func placeholder(in context: Context) -> RecentlyAddedEntry {
        RecentlyAddedEntry(date: Date(), snapshot: .sample, folder: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (RecentlyAddedEntry) -> Void) {
        completion(current(preview: context.isPreview))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RecentlyAddedEntry>) -> Void) {
        // The app reloads the widget after each sync; the hourly refresh only updates "added" ages.
        completion(Timeline(entries: [current(preview: false)], policy: .after(Date().addingTimeInterval(3600))))
    }

    private func current(preview: Bool) -> RecentlyAddedEntry {
        if let folder, let snapshot = RecentlyAddedSnapshot.load(from: folder) {
            return RecentlyAddedEntry(date: Date(), snapshot: snapshot, folder: folder)
        }
        return RecentlyAddedEntry(date: Date(), snapshot: preview ? .sample : .signedOut, folder: nil)
    }
}

extension RecentlyAddedSnapshot {
    static let sample = RecentlyAddedSnapshot(generatedAt: Date(), books: [
        Book(id: 1, title: "The Time Machine", authors: "H. G. Wells", dateAdded: Date(), coverFile: nil),
        Book(id: 2, title: "Dracula", authors: "Bram Stoker", dateAdded: Date().addingTimeInterval(-86_400), coverFile: nil),
        Book(id: 3, title: "Emma", authors: "Jane Austen", dateAdded: Date().addingTimeInterval(-172_800), coverFile: nil),
    ], libraryCount: 34, isSignedIn: true)
}

struct RecentlyAddedWidgetView: View {
    let entry: RecentlyAddedEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if !entry.snapshot.isSignedIn {
            message("Open Colophon to sign in.")
        } else if entry.snapshot.books.isEmpty {
            message("No books yet.")
        } else {
            switch family {
            case .systemSmall: small
            case .systemMedium: medium
            default: large
            }
        }
    }

    private func message(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            Spacer()
            Text(text).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(RecentlyAddedSnapshot.recentlyAddedURL)
    }

    private var header: some View {
        Label("Recently Added", systemImage: "clock")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private var small: some View {
        let book = entry.snapshot.books[0]
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                WidgetCover(book: book, image: entry.cover(book))
                    .frame(width: 52, height: 78)
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
            Text(book.title).font(.footnote.weight(.semibold)).lineLimit(2)
            Text(book.authors).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(RecentlyAddedSnapshot.bookURL(book.id))
    }

    private var medium: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            HStack(alignment: .top, spacing: 10) {
                ForEach(entry.snapshot.books.prefix(3)) { book in
                    Link(destination: RecentlyAddedSnapshot.bookURL(book.id)) {
                        VStack(alignment: .leading, spacing: 3) {
                            WidgetCover(book: book, image: entry.cover(book))
                                .frame(width: 56, height: 84)
                            Text(book.title).font(.caption2.weight(.semibold)).lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var large: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                header
                Spacer()
                Text("\(entry.snapshot.libraryCount) books").font(.caption2).foregroundStyle(.secondary)
            }
            ForEach(entry.snapshot.books.prefix(6)) { book in
                Link(destination: RecentlyAddedSnapshot.bookURL(book.id)) {
                    HStack(spacing: 10) {
                        WidgetCover(book: book, image: entry.cover(book))
                            .frame(width: 26, height: 39)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(book.title).font(.footnote.weight(.semibold)).lineLimit(1)
                            Text(book.authors).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Text(book.dateAdded, format: .relative(presentation: .named))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// The book's cover, or a generated one (the same hue rule as the app's placeholder).
struct WidgetCover: View {
    let book: RecentlyAddedSnapshot.Book
    let image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                let hue = Self.hue(book.title + "\u{1F}" + book.authors)
                LinearGradient(colors: [Color(hue: hue, saturation: 0.45, brightness: 0.62),
                                        Color(hue: hue, saturation: 0.55, brightness: 0.42)],
                               startPoint: .top, endPoint: .bottom)
                    .overlay {
                        Text(book.title.prefix(1)).font(.system(.title3, design: .serif).weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                    }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .accessibilityHidden(true)
    }

    static func hue(_ text: String) -> Double {
        var value: UInt64 = 5381
        for byte in text.utf8 { value = (value &* 33) &+ UInt64(byte) }
        return Double(value % 360) / 360
    }
}
