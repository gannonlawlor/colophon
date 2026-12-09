#if SHELFMARK
import Foundation

/// Sorting, grouping and filtering of release search results.
///
/// Default order: preferred formats first (EPUB, then the user's order), then releases in a
/// preferred language, then better-seeded torrents, then larger files (a larger file of the
/// same format is more often the complete, illustrated edition), then title.
public struct ShelfmarkReleaseArrangement: Sendable, Equatable {
    /// The default preferred-format order; EPUB always leads.
    public static let defaultFormatOrder = ["epub", "azw3", "mobi", "pdf", "fb2", "djvu", "cbz", "cbr"]

    public enum Sort: String, Sendable, CaseIterable, Identifiable {
        case recommended, largest, smallest, title
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .recommended: return "Recommended"
            case .largest: return "Largest"
            case .smallest: return "Smallest"
            case .title: return "Title"
            }
        }
    }

    /// A filter: an empty set means "any".
    public struct Filter: Sendable, Equatable {
        public var formats: Set<String> = []
        public var languages: Set<String> = []
        public var sources: Set<String> = []
        public var text: String = ""
        public init(formats: Set<String> = [], languages: Set<String> = [], sources: Set<String> = [], text: String = "") {
            self.formats = formats
            self.languages = languages
            self.sources = sources
            self.text = text
        }
        public var isActive: Bool { !formats.isEmpty || !languages.isEmpty || !sources.isEmpty || !text.isEmpty }
    }

    public struct Group: Sendable, Equatable, Identifiable {
        /// Lower-cased format, or "" for releases with no format.
        public var format: String
        public var releases: [ShelfmarkRelease]
        public var id: String { format }
        public var title: String { format.isEmpty ? "Other" : format.uppercased() }
    }

    /// Formats in preference order (lower-cased, EPUB first, no duplicates).
    public let formatOrder: [String]
    public var preferredLanguages: [String]

    public init(formatOrder: [String] = ShelfmarkReleaseArrangement.defaultFormatOrder, preferredLanguages: [String] = []) {
        self.formatOrder = Self.normalizedOrder(formatOrder)
        self.preferredLanguages = preferredLanguages.map { $0.lowercased() }
    }

    /// EPUB first, then the given order, without duplicates or blanks.
    public static func normalizedOrder(_ order: [String]) -> [String] {
        var seen: Set<String> = []
        return (["epub"] + order.map { $0.lowercased().trimmingCharacters(in: .whitespaces) })
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Position of a format in the preference order; unknown formats after known ones; no format last.
    public func rank(format: String?) -> Int {
        guard let format = format?.lowercased(), !format.isEmpty else { return Int.max }
        return formatOrder.firstIndex(of: format) ?? formatOrder.count
    }

    public func sorted(_ releases: [ShelfmarkRelease], by sort: Sort = .recommended) -> [ShelfmarkRelease] {
        releases.sorted { a, b in
            switch sort {
            case .recommended: return recommended(a, b)
            case .largest: return ((a.sizeBytes ?? -1), b.title) > ((b.sizeBytes ?? -1), a.title)
            case .smallest: return ((a.sizeBytes ?? Int64.max), a.title) < ((b.sizeBytes ?? Int64.max), b.title)
            case .title: return a.title.localizedStandardCompare(b.title) == .orderedAscending
            }
        }
    }

    private func recommended(_ a: ShelfmarkRelease, _ b: ShelfmarkRelease) -> Bool {
        let rankA = rank(format: a.format), rankB = rank(format: b.format)
        if rankA != rankB { return rankA < rankB }
        let langA = languageRank(a.language), langB = languageRank(b.language)
        if langA != langB { return langA < langB }
        let seedsA = a.seeders ?? -1, seedsB = b.seeders ?? -1
        if seedsA != seedsB { return seedsA > seedsB }
        let sizeA = a.sizeBytes ?? -1, sizeB = b.sizeBytes ?? -1
        if sizeA != sizeB { return sizeA > sizeB }
        if a.title != b.title { return a.title.localizedStandardCompare(b.title) == .orderedAscending }
        return a.id < b.id
    }

    private func languageRank(_ language: String?) -> Int {
        guard !preferredLanguages.isEmpty else { return 0 }
        guard let language = language?.lowercased() else { return preferredLanguages.count }
        return preferredLanguages.firstIndex(of: language) ?? preferredLanguages.count + 1
    }

    public func filtered(_ releases: [ShelfmarkRelease], by filter: Filter) -> [ShelfmarkRelease] {
        let needle = filter.text.trimmingCharacters(in: .whitespaces)
        return releases.filter { release in
            (filter.formats.isEmpty || filter.formats.contains(release.format ?? ""))
                && (filter.languages.isEmpty || filter.languages.contains(release.language?.lowercased() ?? ""))
                && (filter.sources.isEmpty || filter.sources.contains(release.source))
                && (needle.isEmpty || release.title.localizedCaseInsensitiveContains(needle)
                    || (release.indexer?.localizedCaseInsensitiveContains(needle) ?? false))
        }
    }

    /// Filtered, sorted, then grouped by format in preference order.
    public func groups(_ releases: [ShelfmarkRelease], filter: Filter = Filter(), sort: Sort = .recommended) -> [Group] {
        let ordered = sorted(filtered(releases, by: filter), by: sort)
        var buckets: [String: [ShelfmarkRelease]] = [:]
        for release in ordered { buckets[release.format ?? "", default: []].append(release) }
        return buckets.keys
            .sorted { (rank(format: $0), $0) < (rank(format: $1), $1) }
            .map { Group(format: $0, releases: buckets[$0]!) }
    }

    /// Values present in the results, for the filter menus.
    public static func facets(_ releases: [ShelfmarkRelease]) -> (formats: [String], languages: [String], sources: [String]) {
        (Array(Set(releases.compactMap(\.format))).sorted(),
         Array(Set(releases.compactMap { $0.language?.lowercased() })).sorted(),
         Array(Set(releases.map(\.source))).sorted())
    }
}
#endif
