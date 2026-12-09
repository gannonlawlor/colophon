import Foundation
import LibraryStore

/// A row offered while typing a name.
struct NameSuggestion: Hashable, Identifiable {
    enum Kind: Hashable {
        /// A value already in the library, with its book count.
        case existing(count: Int)
        /// Add the typed text as a new value.
        case create
    }

    var name: String
    var kind: Kind
    var id: String { (kind == .create ? "new:" : "old:") + name }
}

/// Autocomplete and duplicate detection for authors, tags, series and publishers, against the
/// values in the local index.
///
/// The server matches names case-insensitively and renames the existing value to the typed
/// spelling everywhere (API_NOTES §5.4), so the editor always canonicalises a typed name to an
/// existing value that differs only in case, and warns about near-duplicates (differences in
/// case, spacing, punctuation or accents) before a second value is created.
enum NameMatching {
    /// Folds case and diacritics.
    static func folded(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// The comparison key for near-duplicates: folded, letters and digits only.
    static func key(_ text: String) -> String {
        String(folded(text).unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// Suggestions for `query`: values starting with it first, then values with a word starting
    /// with it, then values containing it, each
    /// group by book count (most used first) then name; values in `excluding` are left out. A
    /// "Create new" row is added when no value matches the query exactly (ignoring case).
    static func suggestions(for query: String, in values: [FacetValue], excluding: [String] = [], limit: Int = 8) -> [NameSuggestion] {
        let needle = folded(query)
        guard !needle.isEmpty else { return [] }
        let excluded = Set(excluding.map(folded))
        var prefix: [FacetValue] = []
        var wordPrefix: [FacetValue] = []
        var contains: [FacetValue] = []
        for value in values {
            let name = folded(value.name)
            guard !excluded.contains(name) else { continue }
            if name.hasPrefix(needle) {
                prefix.append(value)
            } else if name.split(whereSeparator: { $0 == " " || $0 == "-" }).contains(where: { $0.hasPrefix(needle) }) {
                wordPrefix.append(value)
            } else if name.contains(needle) {
                contains.append(value)
            }
        }
        let order: (FacetValue, FacetValue) -> Bool = { lhs, rhs in
            if lhs.bookCount != rhs.bookCount { return lhs.bookCount > rhs.bookCount }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        var rows = (prefix.sorted(by: order) + wordPrefix.sorted(by: order) + contains.sorted(by: order))
            .prefix(limit)
            .map { NameSuggestion(name: $0.name, kind: .existing(count: $0.bookCount)) }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if exactMatch(trimmed, in: values) == nil, !excluded.contains(needle), !trimmed.isEmpty {
            rows.append(NameSuggestion(name: trimmed, kind: .create))
        }
        return rows
    }

    /// The existing value equal to `text` ignoring case (what the server would match and rename).
    static func exactMatch(_ text: String, in values: [FacetValue]) -> FacetValue? {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return nil }
        return values.first { $0.name.lowercased() == needle }
    }

    /// The spelling to send: the existing value's when one matches ignoring case, else the text.
    static func canonical(_ text: String, in values: [FacetValue]) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return exactMatch(trimmed, in: values)?.name ?? trimmed
    }

    /// Existing values that look like the same name written differently (spacing, punctuation,
    /// accents), excluding case-only matches (those are canonicalised instead).
    static func nearDuplicates(of text: String, in values: [FacetValue]) -> [FacetValue] {
        let target = key(text)
        guard !target.isEmpty else { return [] }
        let lowered = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return values.filter { key($0.name) == target && $0.name.lowercased() != lowered }
    }
}
