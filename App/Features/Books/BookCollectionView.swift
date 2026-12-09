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
    /// Destinations for `BrowseRoute`; attach once inside each tab's `NavigationStack`.
    func browseDestinations() -> some View {
        navigationDestination(for: BrowseRoute.self) { route in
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
            }
        }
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
    @ViewBuilder var header: () -> Header

    @ScaledMetric(relativeTo: .body) private var minimumCellWidth: CGFloat = 104
    @State private var containerWidth: CGFloat = 0

    private static var topID: String { "collection.top" }
    private let spacing: CGFloat = 14
    private let padding: CGFloat = 16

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
            ForEach(collection.ids, id: \.self) { id in
                NavigationLink(value: BrowseRoute.book(id)) {
                    BookListRow(item: collection.item(for: id))
                }
                .onAppear { collection.willShow(id) }
                .accessibilityIdentifier("library.book")
                .bookRowActions(collection.item(for: id))
            }
        }
        .listStyle(.plain)
        .accessibilityIdentifier("library.list")
    }

    private var grid: some View {
        let columns = columnCount
        let cellWidth = columns > 0 ? (containerWidth - padding * 2 - spacing * CGFloat(columns - 1)) / CGFloat(columns) : 0
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header()
                    .id(Self.topID)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top), count: max(columns, 1)),
                          alignment: .leading, spacing: 18) {
                    ForEach(collection.ids, id: \.self) { id in
                        NavigationLink(value: BrowseRoute.book(id)) {
                            BookGridCell(item: collection.item(for: id), width: max(cellWidth, 1))
                        }
                        .buttonStyle(.plain)
                        .onAppear { collection.willShow(id) }
                        .accessibilityIdentifier("library.book")
                        .bookRowActions(collection.item(for: id))
                    }
                }
            }
            .padding(.horizontal, padding)
            .padding(.bottom, 24)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
        .accessibilityIdentifier("library.grid")
    }

    private var columnCount: Int {
        guard containerWidth > 0 else { return 0 }
        let usable = containerWidth - padding * 2 + spacing
        return max(1, Int(usable / (minimumCellWidth + spacing)))
    }
}
