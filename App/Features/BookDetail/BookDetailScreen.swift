import LibraryStore
import SwiftUI
import UploadKit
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
    @State private var addingFormat = false
    @State private var presenter = EditingPresenter()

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
        .toolbar {
            if let detail = model.detail {
                ToolbarItem(placement: .topBarTrailing) {
                    bookMenu(detail)
                }
            }
        }
        .task { await model.follow() }
        .task { await model.refresh() }
    }

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var width: CGFloat = 0

    /// Regular width with room for both (iPad landscape, or portrait with the sidebar hidden;
    /// not at accessibility text sizes): the facts, files and shelves sit in a column beside the
    /// header and description instead of below them.
    private var sideBySide: Bool { sizeClass == .regular && !typeSize.isAccessibilitySize && width >= 860 }

    private func content(_ detail: BookDetail) -> some View {
        ScrollView {
            Group {
                if sideBySide {
                    HStack(alignment: .top, spacing: 28) {
                        VStack(alignment: .leading, spacing: 22) { mainColumn(detail) }
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .leading, spacing: 22) { sideColumn(detail) }
                            .frame(width: 360)
                    }
                    .frame(maxWidth: 1100)
                    .frame(maxWidth: .infinity)
                } else {
                    VStack(alignment: .leading, spacing: 22) {
                        mainColumn(detail)
                        sideColumn(detail)
                    }
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityIdentifier("detail.list")
        .fullScreenCover(isPresented: $showsFullCover) {
            FullScreenCover(detail: detail)
        }
        .editingSheets(presenter, currentCover: detail.item)
        .fileImporter(isPresented: $addingFormat, allowedContentTypes: BookFileTypes.all) { result in
            if case .success(let url) = result {
                app.uploads.add([url], target: .addFormat(bookID: detail.item.id))
            }
        }
    }

    /// Secondary book actions in a single native toolbar menu, matching the Library's "…" menu.
    @ViewBuilder
    private func bookMenu(_ detail: BookDetail) -> some View {
        let writesBlocked = app.writeBlockReason != nil
        let item = detail.item
        let hasActions = app.actions != nil
        let canEdit = app.mayEditBooks && app.editor != nil
        let canUpload = app.serverInfo?.permissions.canUpload == true
        if hasActions || canEdit || canUpload {
            Menu {
                if let actions = app.actions {
                    Section {
                        Button {
                            actions.sendBookID = item.id
                        } label: {
                            Label("Send To…", systemImage: "paperplane")
                        }
                        .disabled(writesBlocked)
                        .accessibilityIdentifier("detail.send")

                        Button {
                            actions.setArchived(!item.isArchived, bookID: item.id, title: item.title)
                        } label: {
                            Label(item.isArchived ? "Unarchive" : "Archive",
                                  systemImage: item.isArchived ? "tray.and.arrow.up" : "archivebox")
                        }
                        .disabled(writesBlocked || actions.isBusy(.archived, bookID: item.id))
                        .accessibilityIdentifier("detail.toggleArchived")
                    }
                }
                if canEdit {
                    Section("Edit Book") {
                        Button {
                            presenter.openEditor(editingBook(detail), app: app)
                        } label: {
                            Label("Edit Metadata…", systemImage: "pencil")
                        }
                        .disabled(writesBlocked)
                        .accessibilityIdentifier("detail.edit")

                        Button {
                            presenter.openCoverEditor(editingBook(detail), app: app)
                        } label: {
                            Label("Replace Cover…", systemImage: "photo")
                        }
                        .disabled(writesBlocked)
                        .accessibilityIdentifier("detail.replaceCover")

                        if app.metadataFetch != nil {
                            Button {
                                presenter.openFetch(editingBook(detail), app: app)
                            } label: {
                                Label("Fetch Metadata…", systemImage: "sparkle.magnifyingglass")
                            }
                            .disabled(writesBlocked)
                            .accessibilityIdentifier("detail.fetchMetadata")
                        }

                        if app.autoTag != nil {
                            Button {
                                presenter.openAutoTag(detail, app: app)
                            } label: {
                                Label("Auto-Tag…", systemImage: "sparkles")
                            }
                            .accessibilityIdentifier("detail.autoTag")
                        }
                    }
                }
                if canUpload, app.capabilities.formatUploads != false {
                    Section {
                        Button {
                            addingFormat = true
                        } label: {
                            Label("Add Format…", systemImage: "doc.badge.plus")
                        }
                        .disabled(writesBlocked)
                        .accessibilityIdentifier("detail.addFormat")
                    }
                }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .accessibilityIdentifier("detail.more")
        }
    }

    @ViewBuilder private func mainColumn(_ detail: BookDetail) -> some View {
        BookDetailHeader(detail: detail, onCoverTap: { showsFullCover = true })
        BookActionBar(model: model, detail: detail)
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

    }

    @ViewBuilder private func sideColumn(_ detail: BookDetail) -> some View {
        BookFactsSection(detail: detail)
        BookFilesSection(detail: detail, identifiersKnown: model.identifiersKnown, canLoadIdentifiers: model.canLoadIdentifiers)

        if !detail.shelves.isEmpty {
            DetailCard("On Shelves") {
                ForEach(detail.shelves) { shelf in
                    NavigationLink(value: BrowseRoute.shelf(shelf)) {
                        HStack {
                            Label(shelf.name, systemImage: FavoritesShelf.isMatch(shelf) ? "heart.fill" : (shelf.isPublic ? "person.2" : "square.stack"))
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

    private func editingBook(_ detail: BookDetail) -> EditingPresenter.Book {
        EditingPresenter.Book(id: detail.id, title: detail.item.title, authors: detail.authors.map(\.name),
                              isbn: detail.identifiers.first { $0.type.lowercased() == "isbn" }?.value)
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
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isFavorite: Bool {
        app.actions?.isFavorite(detail.id) ?? detail.shelves.contains(where: FavoritesShelf.isMatch)
    }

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
                if isFavorite || detail.item.isRead || detail.item.isArchived {
                    HStack(spacing: 10) {
                        if isFavorite {
                            Label("Favorite", systemImage: "heart.fill").foregroundStyle(.pink)
                        }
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

/// The primary action area: prominent Read/Continue button and a tidy equal-width row of native
/// `.bordered` quick actions (Favorite, Read, Shelves, Download). Editing, sending, archiving and
/// format upload live in the navigation bar's "…" menu.
private struct BookActionBar: View {
    let model: BookDetailViewModel
    let detail: BookDetail
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static func formatUploadText(_ upload: UploadItem) -> String {
        switch upload.state {
        case .waiting, .uploading: "Uploading \(upload.fileName)…"
        case .formatAdded: "Added \(upload.fileName)."
        case .failed(let reason): "\(upload.fileName) wasn’t added: \(reason)"
        case .accepted, .inLibrary: upload.fileName
        }
    }

    var body: some View {
        let writesBlocked = app.writeBlockReason != nil
        let showsDownload = app.serverInfo?.permissions.canDownload != false && !model.downloadFormats.isEmpty
        VStack(alignment: .leading, spacing: 10) {
            ReadControl(detail: detail)
            if app.actions != nil || showsDownload {
                quickActionsRow(writesBlocked: writesBlocked, showsDownload: showsDownload)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: 14))
            }
            if let reason = app.writeBlockReason {
                Label(reason, systemImage: app.writeBlockSymbol)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("detail.writeBlocked")
            }
            if let upload = app.uploads.items.first(where: { $0.target == .addFormat(bookID: detail.item.id) && !$0.seen }) {
                Label(Self.formatUploadText(upload), systemImage: "arrow.up.doc")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("detail.addFormatStatus")
                    .task(id: upload.state) {
                        if case .formatAdded = upload.state {
                            await model.refreshAfterFormatUpload()
                        }
                    }
            }
            FeatureUnavailableNote(features: [.download, .edit, .fetchMetadata, .upload], identifier: "detail.editUnavailable")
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
    private func quickActionsRow(writesBlocked: Bool, showsDownload: Bool) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                quickActionButtons(writesBlocked: writesBlocked, showsDownload: showsDownload)
            }
        } else {
            HStack(spacing: 8) {
                quickActionButtons(writesBlocked: writesBlocked, showsDownload: showsDownload)
            }
        }
    }

    @ViewBuilder
    private func quickActionButtons(writesBlocked: Bool, showsDownload: Bool) -> some View {
        if let actions = app.actions {
            let item = detail.item
            let favorited = actions.isFavorite(item.id)
            Button {
                actions.setFavorite(!favorited, bookID: item.id, title: item.title)
            } label: {
                DetailQuickButtonLabel(title: favorited ? "Favorited" : "Favorite",
                                       systemImage: favorited ? "heart.fill" : "heart")
            }
            .tint(favorited ? .pink : nil)
            .disabled(writesBlocked || actions.isFavoriteBusy(item.id))
            .accessibilityLabel(favorited ? "Remove from Favorites" : "Favorite")
            .accessibilityIdentifier("detail.toggleFavorite")

            Button {
                actions.setRead(!item.isRead, bookID: item.id, title: item.title)
            } label: {
                DetailQuickButtonLabel(title: item.isRead ? "Read" : "Mark Read",
                                       systemImage: item.isRead ? "checkmark.circle.fill" : "checkmark.circle")
            }
            .tint(item.isRead ? .green : nil)
            .disabled(writesBlocked || actions.isBusy(.read, bookID: item.id))
            .accessibilityLabel(item.isRead ? "Mark Unread" : "Mark Read")
            .accessibilityIdentifier("detail.toggleRead")

            Button {
                actions.shelfPickerBookID = item.id
            } label: {
                DetailQuickButtonLabel(title: "Shelves", systemImage: "square.stack")
            }
            .disabled(writesBlocked)
            .accessibilityIdentifier("detail.shelves")
        }
        if showsDownload {
            downloadControl
                .disabled(app.reachability.writeBlockReason != nil || model.isDownloading) // a read: only reachability matters
        }
    }

    @ViewBuilder
    private var downloadControl: some View {
        let formats = model.downloadFormats
        if formats.count == 1, let only = formats.first {
            Button {
                model.startDownload(format: only.format)
            } label: {
                DetailQuickButtonLabel(title: "Download", systemImage: "arrow.down.circle")
            }
            .accessibilityLabel("Download \(only.format)")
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
                DetailQuickButtonLabel(title: "Download", systemImage: "arrow.down.circle")
            }
            .accessibilityLabel("Download")
            .accessibilityIdentifier("detail.download")
        }
    }
}

/// Icon-over-caption label for the equal-width `.bordered` quick actions on Book Detail.
private struct DetailQuickButtonLabel: View {
    let title: String
    let systemImage: String

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.body.weight(.medium))
                .frame(height: 20)
            Text(title)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity)
    }
}

/// The reader: Read (downloading first when needed) or Continue with the progress, the
/// download's progress, and the local copy with a way to remove it.
private struct ReadControl: View {
    let detail: BookDetail
    @Environment(AppModel.self) private var app

    var body: some View {
        let reading = app.reading
        let bookID = detail.id
        let downloaded = reading.overview.downloaded[bookID]
        let progress = reading.overview.progress[bookID]
        let finished = reading.overview.finished.contains(bookID)
        let activity = reading.activities[bookID]
        let canDownload = app.serverInfo?.permissions.canDownload != false && app.reachability.isAvailable
        if downloaded != nil || ReadingCenter.canRead(formats: detail.formats.map(\.format)) {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    reading.read(bookID: bookID)
                } label: {
                    Label(title(progress: progress, finished: finished), systemImage: "book")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .disabled(isDownloading(activity) || (downloaded == nil && !canDownload))
                .accessibilityIdentifier("detail.read")
                if let progress, !finished {
                    ProgressView(value: min(100, max(0, progress)), total: 100)
                        .tint(.accentColor)
                        .accessibilityLabel("Reading progress")
                        .accessibilityValue("\(Int(progress.rounded())) percent")
                        .accessibilityIdentifier("detail.readingProgress")
                }
                switch activity {
                case .downloading(let format, let fraction):
                    HStack {
                        let label = Text("Downloading \(format == "KEPUB" ? "Kobo edition" : format)…").font(.footnote)
                        if let fraction {
                            ProgressView(value: fraction) { label }
                        } else {
                            ProgressView { label }
                        }
                        Button("Cancel", role: .cancel) { reading.cancelDownload(bookID: bookID) }
                            .font(.footnote)
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("detail.readDownloadProgress")
                case .preparing(let format):
                    HStack {
                        ProgressView {
                            Text("Preparing \(format)…").font(.footnote)
                        }
                        Button("Cancel", role: .cancel) { reading.cancelDownload(bookID: bookID) }
                            .font(.footnote)
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("detail.readDownloadProgress")
                case .failed(let message):
                    HStack(alignment: .firstTextBaseline) {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("OK") { reading.dismissFailure(bookID: bookID) }.font(.footnote)
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("detail.readDownloadError")
                case nil:
                    if let downloaded {
                        HStack(alignment: .firstTextBaseline) {
                            Label("On this device · \(downloaded.format == "KEPUB" ? "Kobo edition" : downloaded.format) · \(downloaded.fileSize.formatted(.byteCount(style: .file)))",
                                  systemImage: "iphone")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Remove", role: .destructive) { reading.removeDownload(bookID: bookID) }
                                .font(.footnote)
                                .accessibilityIdentifier("detail.removeDownload")
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("detail.downloaded")
                    } else if app.serverInfo?.permissions.canDownload == false {
                        // Explained by the note under the actions (Download permission).
                        EmptyView()
                    } else if !canDownload {
                        Text("Connect to the server to download this book for reading.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func title(progress: Double?, finished: Bool) -> String {
        if finished { return "Read Again" }
        if let progress, progress > 0 { return "Continue Reading · \(Int(progress.rounded()))%" }
        return "Read"
    }

    private func isDownloading(_ activity: ReadingCenter.DownloadActivity?) -> Bool {
        switch activity {
        case .downloading, .preparing: true
        case .failed, nil: false
        }
    }
}

/// Publisher, dates, language.
private struct BookFactsSection: View {
    let detail: BookDetail
    @Environment(AppModel.self) private var app
    @State private var definitions = LiveQuery<[CustomColumnSchema]>([])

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
                let schema = definitions.value.first { $0.key == column.key }
                let label = schema?.label ?? column.label ?? column.key
                let identifier = "detail.column.\(column.key.dropFirst("custom_column_".count))"
                switch CustomColumnDisplay.content(column.value, schema: schema) {
                case .text(let text):
                    LabeledContent(label, value: text)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier(identifier)
                case .html(let html):
                    VStack(alignment: .leading, spacing: 4) {
                        Text(label)
                        Text(DescriptionRenderer.render(html))
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier(identifier)
                }
            }
        }
        .task { await definitions.follow(app.store.observeCustomColumnDefinitions()) }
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
    /// Called when the sheet finishes: `true` when the user chose an app or action.
    var onComplete: ((Bool) -> Void)?

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let onComplete {
            controller.completionWithItemsHandler = { _, completed, _, _ in onComplete(completed) }
        }
        return controller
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
