import LibraryStore
import SwiftUI
import UIKit

/// A book's detail: everything the index knows, refreshed from the server in the background.
struct BookDetailScreen: View {
    let bookID: Int
    @Environment(AppModel.self) private var app
    @State private var model: BookDetailViewModel?

    var body: some View {
        Group {
            if let model {
                BookDetailContent(model: model)
            } else {
                ProgressView()
            }
        }
        .onAppear {
            if model == nil {
                model = BookDetailViewModel(
                    bookID: bookID, store: app.store, actions: app.detailActions,
                    canEdit: app.serverInfo?.permissions.canEdit
                )
            }
        }
    }
}

private struct BookDetailContent: View {
    let model: BookDetailViewModel
    @Environment(AppModel.self) private var app
    @State private var showsFullCover = false
    @State private var editor: MetadataEditorViewModel?
    @State private var coverEditor: CoverEditorModel?
    @State private var fetchModel: MetadataSearchModel?
    /// "Apply and Review" choices waiting for the fetch sheet to close before the editor opens.
    @State private var reviewAfterFetch: ReviewedProposal?

    var body: some View {
        Group {
            if let detail = model.detail {
                content(detail)
            } else if model.hasLoaded {
                ContentUnavailableView("Book Not Found", systemImage: "book.closed",
                                       description: Text("This book is no longer in the library."))
            } else {
                ProgressView()
            }
        }
        .navigationTitle(model.detail?.item.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.follow() }
        .task { await model.refresh() }
    }

    private func content(_ detail: BookDetail) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                BookDetailHeader(detail: detail, onCoverTap: { showsFullCover = true })
                BookActionBar(model: model, detail: detail, onEdit: { openEditor(detail) }, onReplaceCover: { openCoverEditor(detail) },
                              onFetchMetadata: { openFetch(detail) })
                if case .failed(let message) = model.refreshState {
                    Label(message, systemImage: "wifi.exclamationmark")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("detail.refreshError")
                }

                if let description = model.description {
                    DetailCard("Description") {
                        Text(description)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("detail.description")
                    }
                }

                if !detail.tags.isEmpty {
                    DetailCard("Tags") {
                        FlowLayout(spacing: 8) {
                            ForEach(detail.tags) { tag in
                                NavigationLink(value: BrowseRoute.collection(.value(.tag, tag))) {
                                    Text(tag.name)
                                        .font(.footnote)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(.tint.opacity(0.12), in: .capsule)
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint("Shows books with this tag")
                                .accessibilityIdentifier("detail.tag")
                            }
                        }
                    }
                }

                if let series = detail.series, model.seriesBooks.count > 1 {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            DetailCardTitle("More in \(series.name)")
                            Spacer()
                            NavigationLink(value: BrowseRoute.collection(.value(.series, series))) {
                                Text("Show All").font(.footnote)
                            }
                            .accessibilityIdentifier("detail.seriesShowAll")
                        }
                        SeriesStrip(books: model.seriesBooks, currentID: detail.id)
                    }
                }

                BookFactsSection(detail: detail)
                BookFilesSection(detail: detail, identifiersKnown: model.identifiersKnown, canLoadIdentifiers: model.canLoadIdentifiers)

                if !detail.shelves.isEmpty {
                    DetailCard("On Shelves") {
                        ForEach(detail.shelves) { shelf in
                            NavigationLink(value: BrowseRoute.shelf(shelf)) {
                                HStack {
                                    Label(shelf.name, systemImage: shelf.isPublic ? "person.2" : "square.stack")
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("detail.shelf")
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .accessibilityIdentifier("detail.list")
        .fullScreenCover(isPresented: $showsFullCover) {
            FullScreenCover(detail: detail)
        }
        .sheet(item: $editor) { model in
            MetadataEditorView(model: model)
        }
        .sheet(item: $coverEditor) { model in
            CoverEditorView(model: model, current: detail.item)
        }
        .sheet(item: $fetchModel, onDismiss: {
            if let reviewed = reviewAfterFetch {
                reviewAfterFetch = nil
                openEditor(detail, review: reviewed)
            }
        }) { search in
            if let setup = fetchSetup {
                MetadataFetchView(model: search, context: .detail(onReview: { reviewAfterFetch = $0 }),
                                  service: setup.service, vocabulary: setup.vocabulary, canEdit: setup.canEdit)
            }
        }
    }

    private var fetchSetup: MetadataFetchSetup? {
        app.metadataFetch.map { MetadataFetchSetup(service: $0, vocabulary: .load(from: app.store), canEdit: app.mayEditBooks) }
    }

    private func openEditor(_ detail: BookDetail, review: ReviewedProposal? = nil) {
        guard let editor = app.editor else { return }
        let model = MetadataEditorViewModel(bookID: detail.id, titleHint: detail.item.title,
                                            service: .live(editor: editor), vocabulary: .load(from: app.store))
        model.fetch = fetchSetup
        model.reviewOnLoad = review
        self.editor = model
    }

    private func openFetch(_ detail: BookDetail) {
        guard let setup = fetchSetup else { return }
        let isbn = detail.identifiers.first { $0.type.lowercased() == "isbn" }?.value
        let subject = MetadataSearchSubject(bookID: detail.id, title: detail.item.title,
                                            authors: detail.authors.map(\.name), isbn: isbn)
        fetchModel = MetadataSearchModel(subject: subject, service: setup.service, vocabulary: setup.vocabulary)
    }

    private func openCoverEditor(_ detail: BookDetail) {
        guard let editor = app.editor else { return }
        let bookID = detail.id
        let hints = [detail.item.title]
        coverEditor = CoverEditorModel(bookID: bookID, title: detail.item.title) { source in
            try await editor.replaceCover(bookID: bookID, titleHints: hints, source: source)
        }
    }
}

extension MetadataEditorViewModel: Identifiable {
    nonisolated var id: Int { bookID }
}

extension CoverEditorModel: Identifiable {
    nonisolated var id: Int { bookID }
}

/// A titled, rounded group on the detail screen.
struct DetailCard<Content: View>: View {
    let title: String?
    @ViewBuilder var content: Content

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { DetailCardTitle(title) }
            VStack(alignment: .leading, spacing: 10) {
                content
            }
            .labeledContentStyle(AdaptiveLabeledContentStyle())
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 12))
        }
    }
}

/// Label and value side by side; stacked at accessibility text sizes so neither is squeezed.
struct AdaptiveLabeledContentStyle: LabeledContentStyle {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func makeBody(configuration: Configuration) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                configuration.label
                configuration.content
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            LabeledContent(configuration)
                .labeledContentStyle(.automatic)
        }
    }
}

struct DetailCardTitle: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .padding(.horizontal, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Cover, title, authors, series, rating and state.
private struct BookDetailHeader: View {
    let detail: BookDetail
    let onCoverTap: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16)) : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        layout {
            Button(action: onCoverTap) {
                BookCoverView(book: detail.item, width: stacked ? 180 : 130, cornerRadius: 8)
                    .frame(width: stacked ? 180 : 130)
                    .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cover of \(detail.item.title)")
            .accessibilityHint("Shows the cover full screen")
            .accessibilityIdentifier("detail.cover")

            VStack(alignment: .leading, spacing: 8) {
                Text(detail.item.title)
                    .font(.title2.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("detail.title")
                if !detail.authors.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(detail.authors) { author in
                            NavigationLink(value: BrowseRoute.collection(.value(.author, author))) {
                                Text(author.name).font(.headline).foregroundStyle(.tint)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Shows books by this author")
                            .accessibilityIdentifier("detail.author")
                        }
                    }
                }
                if let series = detail.series {
                    NavigationLink(value: BrowseRoute.collection(.value(.series, series))) {
                        Text(detail.item.seriesIndex.map { "Book \(BookText.seriesPosition($0)) of \(series.name)" } ?? series.name)
                            .font(.subheadline)
                            .foregroundStyle(.tint)
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows the series")
                    .accessibilityIdentifier("detail.series")
                }
                if let rating = detail.item.rating, rating > 0 {
                    RatingView(rating: rating)
                }
                if detail.item.isRead || detail.item.isArchived {
                    HStack(spacing: 10) {
                        if detail.item.isRead {
                            Label("Read", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                        if detail.item.isArchived {
                            Label("Archived", systemImage: "archivebox.fill").foregroundStyle(.orange)
                        }
                    }
                    .font(.footnote.weight(.medium))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 0–10 rating as stars (halves allowed).
struct RatingView: View {
    let rating: Int

    var body: some View {
        let stars = Double(rating) / 2
        HStack(spacing: 2) {
            ForEach(0..<5) { index in
                let value = stars - Double(index)
                Image(systemName: value >= 1 ? "star.fill" : value >= 0.5 ? "star.leadinghalf.filled" : "star")
            }
        }
        .font(.footnote)
        .foregroundStyle(.yellow)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Rated \(stars.formatted(.number.precision(.fractionLength(0...1)))) out of 5")
        .accessibilityIdentifier("detail.rating")
    }
}

/// The action area: edit, cover, read, archive, shelves and download (Send is Phase 4, as
/// another button here). Buttons wrap onto more rows at large text sizes.
private struct BookActionBar: View {
    let model: BookDetailViewModel
    let detail: BookDetail
    let onEdit: () -> Void
    let onReplaceCover: () -> Void
    let onFetchMetadata: () -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FlowLayout(spacing: 10) {
                if app.mayEditBooks, app.editor != nil {
                    Button(action: onEdit) {
                        Label("Edit", systemImage: "pencil")
                    }
                    .accessibilityIdentifier("detail.edit")
                    Button(action: onReplaceCover) {
                        Label("Cover", systemImage: "photo")
                    }
                    .accessibilityLabel("Replace Cover")
                    .accessibilityIdentifier("detail.replaceCover")
                    if app.metadataFetch != nil {
                        Button(action: onFetchMetadata) {
                            Label("Fetch Metadata", systemImage: "sparkle.magnifyingglass")
                        }
                        .accessibilityIdentifier("detail.fetchMetadata")
                    }
                }
                if let actions = app.actions {
                    let item = detail.item
                    Button {
                        actions.setRead(!item.isRead, bookID: item.id, title: item.title)
                    } label: {
                        Label(item.isRead ? "Mark Unread" : "Mark Read", systemImage: item.isRead ? "circle" : "checkmark.circle")
                    }
                    .disabled(actions.isBusy(.read, bookID: item.id))
                    .accessibilityIdentifier("detail.toggleRead")
                    Button {
                        actions.setArchived(!item.isArchived, bookID: item.id, title: item.title)
                    } label: {
                        Label(item.isArchived ? "Unarchive" : "Archive", systemImage: item.isArchived ? "tray.and.arrow.up" : "archivebox")
                    }
                    .disabled(actions.isBusy(.archived, bookID: item.id))
                    .accessibilityIdentifier("detail.toggleArchived")
                    Button {
                        actions.shelfPickerBookID = item.id
                    } label: {
                        Label("Shelves", systemImage: "square.stack")
                    }
                    .accessibilityIdentifier("detail.shelves")
                }
                if app.serverInfo?.permissions.canDownload != false, !model.downloadFormats.isEmpty {
                    downloadControl
                }
            }
            .buttonStyle(.bordered)
            if !app.mayEditBooks {
                Text("Editing needs the edit permission on the server.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("detail.editUnavailable")
            }
            switch model.download {
            case .downloading(let format, let fraction):
                HStack {
                    if let fraction {
                        ProgressView(value: fraction) { Text("Downloading \(format)…").font(.footnote) }
                    } else {
                        ProgressView { Text("Downloading \(format)…").font(.footnote) }
                    }
                    Button("Cancel", role: .cancel) { model.cancelDownload() }
                        .font(.footnote)
                }
                .accessibilityIdentifier("detail.downloadProgress")
            case .failed(let message):
                HStack(alignment: .firstTextBaseline) {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("OK") { model.dismissDownloadError() }.font(.footnote)
                }
                .accessibilityIdentifier("detail.downloadError")
            case .idle, .ready:
                EmptyView()
            }
        }
        .sheet(isPresented: Binding(
            get: { if case .ready = model.download { true } else { false } },
            set: { if !$0 { model.finishSharing() } }
        )) {
            if case .ready(let url) = model.download {
                ShareSheet(items: [url])
                    .presentationDetents([.medium, .large])
                    .ignoresSafeArea()
            }
        }
    }

    @ViewBuilder
    private var downloadControl: some View {
        let formats = model.downloadFormats
        if formats.count == 1, let only = formats.first {
            Button {
                model.startDownload(format: only.format)
            } label: {
                Label("Download \(only.format)", systemImage: "arrow.down.circle")
            }
            .buttonStyle(.bordered)
            .disabled(model.isDownloading)
            .accessibilityIdentifier("detail.download")
        } else {
            Menu {
                ForEach(formats, id: \.format) { format in
                    Button {
                        model.startDownload(format: format.format)
                    } label: {
                        if let size = format.size {
                            Text("\(format.format) (about \(size.formatted(.byteCount(style: .file))))")
                        } else {
                            Text(format.format)
                        }
                    }
                }
            } label: {
                Label("Download", systemImage: "arrow.down.circle")
            }
            .buttonStyle(.bordered)
            .disabled(model.isDownloading)
            .accessibilityIdentifier("detail.download")
        }
    }
}

/// Publisher, dates, language.
private struct BookFactsSection: View {
    let detail: BookDetail

    var body: some View {
        DetailCard("Details") {
            if !detail.publishers.isEmpty {
                LabeledContent("Publisher", value: detail.publishers.map(\.name).joined(separator: ", "))
                    .accessibilityIdentifier("detail.publisher")
            }
            if let pubdate = detail.item.pubdate, Calendar(identifier: .gregorian).component(.year, from: pubdate) > 101 {
                LabeledContent("Published", value: pubdate.formatted(.dateTime.year().month().day()))
                    .accessibilityIdentifier("detail.published")
            }
            if !detail.languages.isEmpty {
                LabeledContent("Language", value: detail.languages.map(\.name).joined(separator: ", "))
                    .accessibilityIdentifier("detail.language")
            }
            LabeledContent("Added", value: detail.item.dateAdded.formatted(date: .abbreviated, time: .shortened))
                .accessibilityIdentifier("detail.added")
            ForEach(detail.customColumns, id: \.key) { column in
                LabeledContent(column.label ?? column.key, value: column.value)
            }
        }
    }
}

/// Formats with sizes and identifiers with links.
private struct BookFilesSection: View {
    let detail: BookDetail
    let identifiersKnown: Bool
    let canLoadIdentifiers: Bool

    var body: some View {
        DetailCard("Formats") {
            if detail.formats.isEmpty {
                Text(detail.enrichment.opdsAt == nil && detail.enrichment.detailsAt == nil ? "Formats load after the next sync." : "No files.")
                    .foregroundStyle(.secondary)
            }
            ForEach(detail.formats, id: \.format) { format in
                LabeledContent(format.format) {
                    Text(format.size.map { "about \($0.formatted(.byteCount(style: .file)))" } ?? "size unknown")
                }
                .accessibilityIdentifier("detail.format")
            }
            if !detail.formats.isEmpty {
                Text("Sizes are approximate: the server does not update them after metadata edits.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        DetailCard("Identifiers") {
            if detail.identifiers.isEmpty {
                Text(identifiersKnown ? "None" : canLoadIdentifiers ? "Not loaded yet. They load from the server when this screen opens." : "Identifiers need the edit permission on the server.")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("detail.identifiersEmpty")
            }
            ForEach(detail.identifiers, id: \.type) { identifier in
                let name = IdentifierLinks.displayName(identifier.type)
                if let url = IdentifierLinks.url(type: identifier.type, value: identifier.value) {
                    Link(destination: url) {
                        LabeledContent(name) {
                            HStack(spacing: 4) {
                                Text(identifier.value)
                                Image(systemName: "arrow.up.right.square").imageScale(.small)
                            }
                            .foregroundStyle(.tint)
                        }
                    }
                    .accessibilityHint("Opens \(url.host() ?? "the web") in Safari")
                    .accessibilityIdentifier("detail.identifier")
                } else {
                    LabeledContent(name, value: identifier.value)
                        .accessibilityIdentifier("detail.identifier")
                }
            }
        }
    }
}

/// The other books of a series, in series order, as a horizontal strip.
private struct SeriesStrip: View {
    let books: [BookListItem]
    let currentID: Int

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(books) { book in
                    NavigationLink(value: BrowseRoute.book(book.id)) {
                        VStack(alignment: .leading, spacing: 4) {
                            BookCoverView(book: book, width: 76)
                                .frame(width: 76)
                                .overlay {
                                    if book.id == currentID {
                                        RoundedRectangle(cornerRadius: 6).strokeBorder(.tint, lineWidth: 3)
                                    }
                                }
                            Text(book.seriesIndex.map { "#\(BookText.seriesPosition($0))" } ?? " ")
                                .font(.caption.weight(.semibold))
                            Text(book.title)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2, reservesSpace: true)
                        }
                        .frame(width: 76)
                    }
                    .buttonStyle(.plain)
                    .disabled(book.id == currentID)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(BookText.accessibilityLabel(book) + (book.id == currentID ? ", this book" : ""))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("detail.seriesBook")
                }
            }
            .padding(.vertical, 4)
        }
        .scrollClipDisabled()
    }
}

/// The cover filling the screen; tap or swipe down to close.
private struct FullScreenCover: View {
    let detail: BookDetail
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        GeometryReader { proxy in
            let width = min(proxy.size.width - 32, (proxy.size.height - 32) * 2 / 3)
            ZStack {
                Color.black.ignoresSafeArea()
                BookCoverView(book: detail.item, width: max(width, 1) * 3, cornerRadius: 4)
                    .frame(width: max(width, 1))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .topTrailing) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white)
            }
            .padding()
            .accessibilityLabel("Close")
            .accessibilityIdentifier("cover.close")
        }
        .contentShape(.rect)
        .onTapGesture { dismiss() }
        .gesture(DragGesture().onEnded { if $0.translation.height > 80 { dismiss() } })
        .accessibilityAction(.escape) { dismiss() }
    }
}

/// The system share sheet (Apple Books, Files, other apps).
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Lays children out in rows, wrapping when a row is full (tags).
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(width: bounds.width, subviews: subviews)
        for row in rows {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
                x += min(size.width, bounds.width) + spacing
            }
        }
    }

    private struct Row {
        var indices: [Int] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            let itemWidth = min(size.width, width)
            if !current.indices.isEmpty, current.width + spacing + itemWidth > width {
                let nextY = current.y + current.height + spacing
                rows.append(current)
                current = Row(y: nextY)
            }
            current.width += (current.indices.isEmpty ? 0 : spacing) + itemWidth
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
