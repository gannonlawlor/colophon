import LibraryStore
import SwiftUI

/// Navigation targets shared by every tab's stack.
enum BrowseRoute: Hashable {
    /// A book's detail screen.
    case book(Int)
    /// The library narrowed to a value (an author, series or tag tapped somewhere).
    case collection(CollectionPreset)
    /// A shelf's books (regular shelves from the index, magic shelves fetched live).
    case shelf(ShelfSummary)
    /// The needs-attention rules.
    case attention
    /// One needs-attention rule's books.
    case attentionRule(AttentionRule)
    /// Books dismissed from a rule.
    case attentionDismissed(AttentionRule)
    /// Recently Added and the shelf list: on iPhone they are pushed on the Home tab when
    /// they have no tab of their own.
    case recentlyAdded
    case shelves
    /// The Wishlist, an individual wishlist item, Uploads, and Server Administration.
    case wishlist
    case wishlistItem(Int64)
    case uploads
    case admin
}

/// A filtered collection opened from elsewhere in the app.
struct CollectionPreset: Hashable {
    var title: String
    var filters: FilterSelection

    static func value(_ facet: FilterFacet, _ value: NamedValue) -> CollectionPreset {
        var preset = CollectionPreset(title: value.name, filters: FilterSelection(facet, FilterValue(value)))
        // A series opened from a book reads best in series order, archived books included.
        if facet == .series { preset.filters.archived = .include }
        return preset
    }
}

extension View {
    /// Destinations for `BrowseRoute`; attach once inside each `NavigationStack`.
    func browseDestinations() -> some View {
        modifier(BrowseDestinationsModifier())
    }
}

private struct BrowseDestinationsModifier: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.navigationDestination(for: BrowseRoute.self) { route in
            switch route {
            case .book(let id):
                BookDetailScreen(bookID: id)
            case .collection(let preset):
                PresetCollectionScreen(preset: preset)
            case .shelf(let shelf):
                ShelfBooksScreen(shelf: shelf)
            case .attention:
                NeedsAttentionView()
            case .attentionRule(let rule):
                AttentionRuleScreen(rule: rule)
            case .attentionDismissed(let rule):
                AttentionDismissedScreen(rule: rule)
            case .recentlyAdded:
                RecentlyAddedView()
            case .shelves:
                ShelvesView()
            case .wishlist:
                WishlistList()
            case .wishlistItem(let id):
                WishlistItemDetail(itemID: id)
            case .uploads:
                UploadsScreen()
            case .admin:
                if let admin = app.makeAdminModel() {
                    AdminView(model: admin)
                }
            }
        }
    }
}

/// Shared cover-card sizing for the Library grid and Home's horizontal rows, so book covers
/// render at the same size on both screens at every window width and Dynamic Type setting.
enum BookGridMetrics {
    static let padding: CGFloat = 16
    static let spacing: CGFloat = 14
    static let minimumCellWidth: CGFloat = 104

    static func columnCount(containerWidth: CGFloat, minimumCellWidth: CGFloat) -> Int {
        guard containerWidth > 0 else { return 0 }
        let usable = containerWidth - padding * 2 + spacing
        return max(1, Int(usable / (minimumCellWidth + spacing)))
    }

    static func cellWidth(containerWidth: CGFloat, minimumCellWidth: CGFloat) -> CGFloat {
        let columns = columnCount(containerWidth: containerWidth, minimumCellWidth: minimumCellWidth)
        guard columns > 0 else { return max(minimumCellWidth, 1) }
        return max((containerWidth - padding * 2 - spacing * CGFloat(columns - 1)) / CGFloat(columns), 1)
    }
}

/// The reusable grid/list of a `BookCollectionModel`. Every cell links to the book's detail.
///
/// Rows load lazily through `BookCollectionModel.willShow`; cells keep their final size while
/// loading. The `header` scrolls with the content (chips, counts, status).
///
/// Bulk selection (Phase 4) fits here: pass a `Binding<Set<Int>>` and an editing flag, put the
/// list in `EditMode` (List supports multi-selection natively) and overlay a checkmark on grid
/// cells, toggling ids instead of navigating. The ids are already the cells' identities.
struct BookCollectionView<Header: View>: View {
    let collection: BookCollectionModel
    let layout: BookLayout
    /// Scrolls back to the top when this changes (a new sort or filter).
    let scrollResetKey: Int
    /// Multi-selection for bulk actions (`nil`: the list cannot select).
    var selection: BookSelection?
    /// Optional root-tab header scroll tracking (`nil` on pushed collections and iPad).
    var headerHidden: Binding<Bool>?
    var hidesHeaderOnScroll = false
    var headerPinnedVisible = false
    var hasSearchBar = false
    @ViewBuilder var header: () -> Header

    @ScaledMetric(relativeTo: .body) private var minimumCellWidth: CGFloat = BookGridMetrics.minimumCellWidth
    @State private var containerWidth: CGFloat = 0

    private static var topID: String { "collection.top" }

    var body: some View {
        ScrollViewReader { proxy in
            Group {
                switch layout {
                case .list: list
                case .grid: grid
                }
            }
            .onChange(of: scrollResetKey) {
                proxy.scrollTo(Self.topID, anchor: .top)
            }
        }
    }

    private var list: some View {
        List {
            header()
                .id(Self.topID)
                .listRowSeparator(.hidden)
            BookListRows(collection: collection, selection: selection)
        }
        .listStyle(.plain)
        .trackRootTabHeaderScroll(
            isHidden: headerHidden ?? .constant(false),
            enabled: hidesHeaderOnScroll && headerHidden != nil,
            isPinnedVisible: headerPinnedVisible,
            hasSearchBar: hasSearchBar
        )
        .environment(\.startSelection, selection.map { selection in { id in selection.begin(with: id) } })
        .accessibilityIdentifier("library.list")
    }

    private var grid: some View {
        let columns = BookGridMetrics.columnCount(containerWidth: containerWidth, minimumCellWidth: minimumCellWidth)
        let cellWidth = BookGridMetrics.cellWidth(containerWidth: containerWidth, minimumCellWidth: minimumCellWidth)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header()
                    .id(Self.topID)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: BookGridMetrics.spacing, alignment: .top), count: max(columns, 1)),
                          alignment: .leading, spacing: 18) {
                    ForEach(collection.ids, id: \.self) { id in
                        if let selection, selection.isActive {
                            SelectableCell(id: id, selection: selection, order: collection.ids, overlay: true) {
                                BookGridCell(item: collection.item(for: id), width: cellWidth)
                            }
                            .onAppear { collection.willShow(id) }
                        } else {
                            NavigationLink(value: BrowseRoute.book(id)) {
                                BookGridCell(item: collection.item(for: id), width: cellWidth)
                            }
                            .buttonStyle(.plain)
                            .hoverEffect(.lift)
                            .onAppear { collection.willShow(id) }
                            .accessibilityIdentifier("library.book")
                            .bookCellActions(collection.item(for: id))
                            .bookDrag(id: id, title: collection.item(for: id)?.title)
                        }
                    }
                }
            }
            .padding(.horizontal, BookGridMetrics.padding)
            .padding(.bottom, 24)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
        .trackRootTabHeaderScroll(
            isHidden: headerHidden ?? .constant(false),
            enabled: hidesHeaderOnScroll && headerHidden != nil,
            isPinnedVisible: headerPinnedVisible,
            hasSearchBar: hasSearchBar
        )
        .environment(\.startSelection, selection.map { selection in { id in selection.begin(with: id) } })
        .accessibilityIdentifier("library.grid")
    }
}

/// The rows of the list layout.
///
/// A `List` counts a `ForEach`'s rows without building them only when every element has a
/// fixed structure. So the choice between selecting and browsing is made once for the whole
/// list here, not per row, and the row's modifiers keep one structure whatever its state
/// (`bookRowActions`). With a branch per row the list built every row of the library each
/// time it was invalidated: a stall of seconds at 20,000 books (docs/PERFORMANCE.md).
///
/// A view of its own, so that the screen above re-evaluating its body (a toolbar or header
/// change) does not reach the `ForEach`: its inputs are two references that stay the same.
private struct BookListRows: View {
    let collection: BookCollectionModel
    let selection: BookSelection?

    var body: some View {
        if let selection, selection.isActive {
            ForEach(collection.ids, id: \.self) { id in
                SelectableCell(id: id, selection: selection, order: collection.ids) {
                    BookListRow(item: collection.item(for: id))
                }
                .onAppear { collection.willShow(id) }
            }
        } else {
            ForEach(collection.ids, id: \.self) { id in
                NavigationLink(value: BrowseRoute.book(id)) {
                    BookListRow(item: collection.item(for: id))
                }
                .onAppear { collection.willShow(id) }
                .accessibilityIdentifier("library.book")
                .bookRowActions(collection.item(for: id))
                .bookDrag(id: id, title: collection.item(for: id)?.title)
            }
        }
    }
}

/// A book cell in selection mode: tap toggles, the context menu selects a range. A checkmark
/// sits at the leading edge (list) or over the cover (grid).
struct SelectableCell<Content: View>: View {
    let id: Int
    let selection: BookSelection
    let order: [Int]
    var overlay = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        let selected = selection.contains(id)
        Button {
            selection.toggle(id)
        } label: {
            if overlay {
                content()
                    .overlay(alignment: .topTrailing) { checkmark(selected).padding(6) }
                    .opacity(selected ? 1 : 0.75)
            } else {
                HStack(spacing: 12) {
                    checkmark(selected)
                    content()
                }
            }
        }
        .buttonStyle(.plain)
        .contentShape(.rect)
        .contextMenu {
            Button {
                selection.selectRange(to: id, in: order)
            } label: {
                Label("Select Through Here", systemImage: "arrow.up.and.down.text.horizontal")
            }
        }
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction(named: "Select Through Here") { selection.selectRange(to: id, in: order) }
        .accessibilityIdentifier("library.book")
    }

    private func checkmark(_ selected: Bool) -> some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .symbolRenderingMode(.palette)
            .foregroundStyle(selected ? Color.white : Color.secondary, selected ? Color.accentColor : Color.clear)
            .background(Circle().fill(overlay ? Color(.systemBackground).opacity(0.8) : .clear))
            .accessibilityHidden(true)
    }
}

extension View {
    /// Lets a book be dragged (onto a sidebar shelf on iPad, or as its title elsewhere). Always
    /// attached, keyed by id: switching the modifier on when the row loads would replace the
    /// cell's view mid-touch, and a scroll starting then could land as a tap.
    func bookDrag(id: Int, title: String?) -> some View {
        draggable(BookDragItem(id: id, title: title ?? "")) {
            Label(title ?? "Book", systemImage: "book.closed")
                .padding(8)
                .background(.regularMaterial, in: .rect(cornerRadius: 8))
        }
    }
}
