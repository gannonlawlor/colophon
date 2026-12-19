import LibraryStore
import SwiftUI

/// The Home tab: what is being read, what arrived lately, and a few ways into the library
/// (recent series, the shelves, the most used tags). Each section is a row that scrolls
/// sideways; its title opens the whole of it. A tab root on iPhone, a sidebar place on iPad;
/// both provide the navigation stack.
struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(RecentlyAddedVisits.self) private var visits: RecentlyAddedVisits?
    @State private var overview = LiveQuery(HomeOverview.empty)
    @State private var shelves = LiveQuery<[ShelfSummary]>([])
    @State private var newBooks = LiveQuery(0)
    /// Changes once a day: the day's pick of each tag's books.
    @State private var day = HomeView.dayNumber(Date())
    @ScaledMetric(relativeTo: .body) private var minimumCellWidth: CGFloat = BookGridMetrics.minimumCellWidth
    @State private var containerWidth: CGFloat = 0
    @State private var headerHidden = false

    private var coverWidth: CGFloat {
        BookGridMetrics.cellWidth(containerWidth: containerWidth, minimumCellWidth: minimumCellWidth)
    }

    /// A number for the local day (it changes at midnight here, not in Greenwich).
    static func dayNumber(_ date: Date, calendar: Calendar = .current) -> Int {
        let year = calendar.component(.year, from: date)
        return year * 366 + (calendar.ordinality(of: .day, in: .year, for: date) ?? 0)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                if case .failed = app.syncActivity, app.reachability.availability == .available {
                    SyncFailureLine()
                        .padding(.horizontal, HomeMetrics.margin)
                        .padding(.bottom, -12)
                }
                ContinueReadingSection(coverWidth: coverWidth)
                if let favoritesShelf = overview.value.favoritesShelf, !overview.value.favorites.isEmpty {
                    favorites(favoritesShelf)
                }
                if !overview.value.recentlyAdded.isEmpty {
                    recentlyAdded
                }
                if !overview.value.series.isEmpty {
                    series
                }
                // Shown without shelves too: this is the way to the screen that creates one.
                if overview.value.totalBooks > 0 || !shelves.value.isEmpty {
                    shelfSection
                }
                ForEach(overview.value.tags) { shelf in
                    tag(shelf)
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
        .trackRootTabHeaderScroll(isHidden: $headerHidden, enabled: app.navigator.usesTabs)
        .overlay {
            if overview.hasReceived, overview.value.totalBooks == 0 {
                ContentUnavailableView {
                    Label("No Books", systemImage: "books.vertical")
                } description: {
                    Text(app.isSyncing ? "The library is syncing." : "Books on the server appear here after a sync. Pull down to sync now.")
                }
                .accessibilityIdentifier("home.empty")
            }
        }
        // Before the banner: an identifier on the stack it makes would replace the banner's own.
        .accessibilityIdentifier("home.screen")
        .refreshable { await app.syncNow() }
        .serverStatusBanner()
        .rootTabHeaderStyle(title: "Home", isHidden: headerHidden, enabled: app.navigator.usesTabs)
        .onAppear {
            let today = Self.dayNumber(Date())
            if day != today { day = today }
        }
        .task(id: day) { await overview.follow(app.store.observeHomeOverview(seed: day)) }
        .task { await shelves.follow(app.store.observeShelves()) }
        // Books added since Recently Added was last opened; restarts when a visit begins.
        .task(id: visits?.lastVisit) {
            guard let since = visits?.lastVisit else { return }
            await newBooks.follow(app.store.observeBookCount(addedAfter: since))
        }
    }

    private func favorites(_ shelf: ShelfSummary) -> some View {
        HomeSection {
            NavigationLink(value: BrowseRoute.shelf(shelf)) {
                HomeSectionTitle(title: "Favorites")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Favorites, \(shelf.bookCount) \(shelf.bookCount == 1 ? "book" : "books")")
            .accessibilityHint("Shows every favorited book")
            .accessibilityIdentifier("home.favorites")
        } content: {
            ForEach(overview.value.favorites) { book in
                HomeBookLink(book: book, width: coverWidth)
                    .accessibilityIdentifier("home.favorites.book")
            }
        }
    }

    private var recentlyAdded: some View {
        HomeSection {
            Button {
                app.navigator.open(.recentlyAdded)
            } label: {
                HomeSectionTitle(title: "Recently Added", badge: newBooks.value > 0 ? "\(newBooks.value.formatted()) new" : nil)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(newBooks.value > 0 ? "Recently Added, \(newBooks.value) new" : "Recently Added")
            .accessibilityHint("Shows every recently added book")
            .accessibilityIdentifier("home.recentlyAdded")
        } content: {
            ForEach(overview.value.recentlyAdded) { book in
                HomeBookLink(book: book, width: coverWidth)
                    .accessibilityIdentifier("home.recent.book")
            }
        }
    }

    private var series: some View {
        HomeSection {
            HomeSectionTitle(title: "Recent Series", showsChevron: false)
                .accessibilityAddTraits(.isHeader)
        } content: {
            ForEach(overview.value.series) { item in
                NavigationLink(value: BrowseRoute.collection(.value(.series, item.series))) {
                    HomeSeriesCard(item: item, width: coverWidth)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home.series")
            }
        }
    }

    private func tag(_ shelf: HomeTagShelf) -> some View {
        HomeSection {
            NavigationLink(value: BrowseRoute.collection(.value(.tag, shelf.tag))) {
                HomeSectionTitle(title: shelf.tag.name)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(shelf.tag.name), \(shelf.bookCount) books")
            .accessibilityHint("Shows every book with this tag")
            .accessibilityIdentifier("home.tag")
        } content: {
            ForEach(shelf.books) { book in
                HomeBookLink(book: book, width: coverWidth)
                    .accessibilityIdentifier("home.tag.book")
            }
        }
    }

    @ViewBuilder
    private var shelfSection: some View {
        let title = Button {
            app.navigator.open(.shelves)
        } label: {
            HomeSectionTitle(title: "Shelves")
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows every shelf")
        .accessibilityIdentifier("home.shelves")
        if shelves.value.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                title
                Text("No shelves yet. Collect books on a shelf, or let a magic shelf collect them by rule.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, HomeMetrics.margin)
        } else {
            HomeSection {
                title
            } content: {
                ForEach(shelves.value) { shelf in
                    NavigationLink(value: BrowseRoute.shelf(shelf)) {
                        HomeShelfCard(shelf: shelf)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.shelf")
                }
            }
        }
    }
}

enum HomeMetrics {
    static let margin = BookGridMetrics.padding
    static let spacing = BookGridMetrics.spacing
}

/// A titled row that scrolls sideways.
private struct HomeSection<Header: View, Content: View>: View {
    @ViewBuilder var header: () -> Header
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header()
                .padding(.horizontal, HomeMetrics.margin)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: HomeMetrics.spacing) {
                    content()
                }
                .padding(.horizontal, HomeMetrics.margin)
                .padding(.vertical, 2)
            }
        }
    }
}

/// A section's title; with a chevron when it opens the whole section.
private struct HomeSectionTitle: View {
    let title: String
    var badge: String?
    var showsChevron = true

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title)
                .font(.title2.weight(.bold))
                .lineLimit(1)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            if let badge {
                Text(badge)
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.tint, in: .capsule)
                    .accessibilityIdentifier("home.badge")
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
    }
}

/// A book in a Home row: opens its detail; the usual actions are in its context menu.
private struct HomeBookLink: View {
    let book: BookListItem
    let width: CGFloat

    var body: some View {
        NavigationLink(value: BrowseRoute.book(book.id)) {
            HomeBookCard(book: book, width: width)
        }
        .buttonStyle(.plain)
        .hoverEffect(.lift)
        .bookCellActions(book)
        .bookDrag(id: book.id, title: book.title)
    }
}

/// Cover, title and authors, with reserved text lines so a row keeps one height.
private struct HomeBookCard: View {
    let book: BookListItem
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            BookCoverView(book: book, width: width)
                .overlay(alignment: .bottomTrailing) {
                    if book.isRead {
                        BookStatusIcons(isRead: true, isArchived: false, axis: .horizontal)
                            .padding(4)
                            .background(.ultraThinMaterial, in: .capsule)
                            .padding(4)
                    }
                }
                .overlay(alignment: .bottom) {
                    ReadingProgressBar(bookID: book.id)
                        .padding(.horizontal, 6)
                        .padding(.bottom, book.isRead ? 30 : 6)
                }
                .shadow(color: .black.opacity(0.14), radius: 3, y: 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1, reservesSpace: true)
                Text(book.authors.isEmpty ? " " : book.authors)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1, reservesSpace: true)
            }
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(BookText.accessibilityLabel(book))
    }
}

/// A series, shown by its first book's cover with the number of books on it.
private struct HomeSeriesCard: View {
    let item: HomeSeries
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            BookCoverView(book: item.firstBook, width: width)
                .overlay(alignment: .topTrailing) {
                    Label(item.bookCount.formatted(), systemImage: "book.closed")
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: .capsule)
                        .padding(5)
                        .accessibilityHidden(true)
                }
                .shadow(color: .black.opacity(0.14), radius: 3, y: 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.series.name)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1, reservesSpace: true)
                Text(item.bookCount == 1 ? "1 book" : "\(item.bookCount.formatted()) books")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1, reservesSpace: true)
            }
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.series.name), series, \(item.bookCount == 1 ? "1 book" : "\(item.bookCount) books")")
    }
}

/// A shelf as a compact card: its kind, name and number of books.
private struct HomeShelfCard: View {
    let shelf: ShelfSummary
    @ScaledMetric(relativeTo: .body) private var cardWidth: CGFloat = 156

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Group {
                if shelf.kind == .magic {
                    Text(shelf.icon ?? "✨")
                } else if FavoritesShelf.isMatch(shelf) {
                    Image(systemName: "heart.fill")
                        .foregroundStyle(.pink)
                } else {
                    Image(systemName: shelf.isPublic ? "person.2.fill" : "square.stack.fill")
                        .foregroundStyle(.tint)
                }
            }
            .font(.title3)
            .frame(height: 26)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(shelf.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(12)
        .frame(width: min(cardWidth, 220), alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.quaternary) }
        .contentShape(.rect(cornerRadius: 14))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(shelf.name), \(subtitle)")
    }

    private var subtitle: String {
        if shelf.kind == .magic { return "Magic shelf" }
        return shelf.bookCount == 1 ? "1 book" : "\(shelf.bookCount.formatted()) books"
    }
}

/// Books being read, most recently opened first. A tap opens the reader (downloading the book
/// first when it is not on this device); the context menu leads to the book's details.
struct ContinueReadingSection: View {
    let coverWidth: CGFloat
    @Environment(AppModel.self) private var app

    var body: some View {
        let reading = app.reading
        let books = Array(reading.overview.continueReading.prefix(12))
        if !books.isEmpty {
            HomeSection {
                HomeSectionTitle(title: "Continue Reading", showsChevron: false)
                    .accessibilityAddTraits(.isHeader)
            } content: {
                ForEach(books) { book in
                    Button {
                        reading.read(bookID: book.id)
                    } label: {
                        ContinueReadingCard(book: book, width: coverWidth,
                                            percent: ReadingProgressBar.percent(bookID: book.id, in: reading.overview),
                                            activity: reading.activities[book.id])
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.lift)
                    .accessibilityIdentifier("home.continueReading.book")
                    .contextMenu {
                        NavigationLink(value: BrowseRoute.book(book.id)) {
                            Label("Show Details", systemImage: "info.circle")
                        }
                        if app.writeBlockReason == nil, let actions = app.actions {
                            let favorited = actions.isFavorite(book.id)
                            Button {
                                actions.setFavorite(!favorited, bookID: book.id, title: book.title)
                            } label: {
                                Label(favorited ? "Remove from Favorites" : "Favorite", systemImage: favorited ? "heart.slash" : "heart")
                            }
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("home.continueReading")
        }
    }
}

private struct ContinueReadingCard: View {
    let book: BookListItem
    let width: CGFloat
    let percent: Double?
    let activity: ReadingCenter.DownloadActivity?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            BookCoverView(book: book, width: width)
                .overlay(alignment: .topLeading) {
                    if let percent {
                        Text("\(Int(percent.rounded()))%")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.ultraThinMaterial, in: .capsule)
                            .padding(5)
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .bottom) {
                    ReadingProgressBar(bookID: book.id)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 6)
                        .accessibilityHidden(true)
                }
                .overlay {
                    switch activity {
                    case .downloading(_, let fraction):
                        ZStack {
                            Color.black.opacity(0.35)
                            ProgressView(value: fraction ?? 0)
                                .progressViewStyle(.circular)
                                .tint(.white)
                        }
                        .clipShape(.rect(cornerRadius: 6))
                    case .preparing:
                        ZStack {
                            Color.black.opacity(0.35)
                            ProgressView()
                                .progressViewStyle(.circular)
                                .tint(.white)
                        }
                        .clipShape(.rect(cornerRadius: 6))
                    case .failed, nil:
                        EmptyView()
                    }
                }
                .shadow(color: .black.opacity(0.14), radius: 3, y: 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1, reservesSpace: true)
                Text(book.authors.isEmpty ? " " : book.authors)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1, reservesSpace: true)
            }
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(percent.map { "\(book.title), \(Int($0.rounded())) percent read" } ?? book.title)
        .accessibilityHint("Opens the book")
    }
}
