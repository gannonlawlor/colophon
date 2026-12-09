import Foundation
import LibraryStore

/// Facets the filter sheet offers, in display order.
enum FilterFacet: String, CaseIterable, Identifiable, Sendable {
    case author, series, tag, language, format, publisher

    var id: String { rawValue }

    var storeKind: FacetKind {
        switch self {
        case .author: .author
        case .series: .series
        case .tag: .tag
        case .language: .language
        case .format: .format
        case .publisher: .publisher
        }
    }

    var title: String {
        switch self {
        case .author: "Authors"
        case .series: "Series"
        case .tag: "Tags"
        case .language: "Languages"
        case .format: "Formats"
        case .publisher: "Publishers"
        }
    }

    var systemImage: String {
        switch self {
        case .author: "person"
        case .series: "books.vertical"
        case .tag: "tag"
        case .language: "globe"
        case .format: "doc"
        case .publisher: "building.columns"
        }
    }

    /// How several chosen values combine (shown in the picker).
    var combinationHint: String {
        switch self {
        case .tag: "Books must have every chosen tag."
        default: "Books matching any chosen value are shown."
        }
    }
}

/// One chosen filter value. Formats have no id; they filter by name.
struct FilterValue: Hashable, Sendable, Identifiable {
    var valueID: Int64?
    var name: String

    var id: String { valueID.map { "#\($0)" } ?? name }

    init(valueID: Int64?, name: String) {
        self.valueID = valueID
        self.name = name
    }

    init(_ facet: FacetValue) {
        self.init(valueID: facet.valueID, name: facet.name)
    }

    init(_ named: NamedValue) {
        self.init(valueID: named.id, name: named.name)
    }
}

/// A removable chip for an active filter.
struct FilterChip: Hashable, Identifiable, Sendable {
    enum Kind: Hashable, Sendable {
        case value(FilterFacet, FilterValue)
        /// A custom column value (column key, stored value).
        case column(String, String)
        case read
        case archived
    }

    let kind: Kind
    let label: String
    let systemImage: String

    var id: String {
        switch kind {
        case .value(let facet, let value): "\(facet.rawValue):\(value.id)"
        case .column(let key, let value): "\(key):\(value)"
        case .read: "read"
        case .archived: "archived"
        }
    }
}

/// The filters the user chose, with the names needed for chips. Converts to the store's
/// `BookFilter` (ids only).
struct FilterSelection: Hashable, Sendable {
    private(set) var values: [FilterFacet: [FilterValue]] = [:]
    var read: ReadFilter?
    /// Archived books are hidden unless asked for.
    var archived: ArchivedFilter = .hide
    /// Chosen custom column values by column key, with the chip label for each value.
    private(set) var columns: [String: [ColumnChoice]] = [:]

    struct ColumnChoice: Hashable, Sendable {
        var value: String
        var label: String
    }

    func columnValues(_ key: String) -> [ColumnChoice] { columns[key] ?? [] }

    func containsColumn(_ key: String, _ value: String) -> Bool {
        columnValues(key).contains { $0.value == value }
    }

    mutating func toggleColumn(_ key: String, _ choice: ColumnChoice) {
        var list = columnValues(key)
        if let index = list.firstIndex(where: { $0.value == choice.value }) {
            list.remove(at: index)
        } else {
            list.append(choice)
        }
        columns[key] = list.isEmpty ? nil : list
    }

    mutating func clearColumn(_ key: String) {
        columns[key] = nil
    }

    init() {}

    /// A selection with one value (tapping an author, series or tag elsewhere in the app).
    init(_ facet: FilterFacet, _ value: FilterValue) {
        values[facet] = [value]
    }

    func values(for facet: FilterFacet) -> [FilterValue] {
        values[facet] ?? []
    }

    func contains(_ facet: FilterFacet, _ value: FilterValue) -> Bool {
        values(for: facet).contains(value)
    }

    mutating func toggle(_ facet: FilterFacet, _ value: FilterValue) {
        var list = values(for: facet)
        if let index = list.firstIndex(of: value) {
            list.remove(at: index)
        } else {
            list.append(value)
        }
        values[facet] = list.isEmpty ? nil : list
    }

    mutating func clear(_ facet: FilterFacet) {
        values[facet] = nil
    }

    /// Removes everything; archived goes back to hidden.
    mutating func clearAll() {
        self = FilterSelection()
    }

    var isEmpty: Bool { self == FilterSelection() }

    /// Number of active filters (for the toolbar badge).
    var activeCount: Int { chips.count }

    mutating func remove(_ chip: FilterChip) {
        switch chip.kind {
        case .value(let facet, let value):
            if contains(facet, value) { toggle(facet, value) }
        case .column(let key, let value):
            if let choice = columnValues(key).first(where: { $0.value == value }) { toggleColumn(key, choice) }
        case .read:
            read = nil
        case .archived:
            archived = .hide
        }
    }

    var chips: [FilterChip] {
        var chips: [FilterChip] = []
        for facet in FilterFacet.allCases {
            for value in values(for: facet) {
                chips.append(FilterChip(kind: .value(facet, value), label: value.name, systemImage: facet.systemImage))
            }
        }
        for key in columns.keys.sorted() {
            for choice in columnValues(key) {
                chips.append(FilterChip(kind: .column(key, choice.value), label: choice.label, systemImage: "tablecells"))
            }
        }
        switch read {
        case .read: chips.append(FilterChip(kind: .read, label: "Read", systemImage: "checkmark.circle"))
        case .unread: chips.append(FilterChip(kind: .read, label: "Unread", systemImage: "circle"))
        case nil: break
        }
        switch archived {
        case .include: chips.append(FilterChip(kind: .archived, label: "Including archived", systemImage: "archivebox"))
        case .only: chips.append(FilterChip(kind: .archived, label: "Archived only", systemImage: "archivebox.fill"))
        case .hide: break
        }
        return chips
    }

    /// The store filter, on top of `base` (a shelf, a magic shelf's books).
    func bookFilter(base: BookFilter = BookFilter()) -> BookFilter {
        var filter = base
        func ids(_ facet: FilterFacet) -> Set<Int64> { Set(values(for: facet).compactMap(\.valueID)) }
        filter.authorIDs.formUnion(ids(.author))
        filter.seriesIDs.formUnion(ids(.series))
        filter.tagIDs.formUnion(ids(.tag))
        filter.languageIDs.formUnion(ids(.language))
        filter.publisherIDs.formUnion(ids(.publisher))
        filter.formats.formUnion(values(for: .format).map { $0.name.uppercased() })
        for (key, choices) in columns {
            filter.customColumns[key, default: []].formUnion(choices.map(\.value))
        }
        filter.read = read ?? base.read
        filter.archived = archived
        return filter
    }
}
