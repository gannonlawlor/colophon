import CWAClient
import Foundation
import LibraryStore

/// How a stored custom column value reads on screen. Without a definition (accounts that cannot
/// open the edit form never learn the column types) the value is shown as the server sent it.
enum CustomColumnDisplay {
    enum Content: Equatable {
        case text(String)
        /// HTML for `DescriptionRenderer`.
        case html(String)
    }

    static func content(_ value: String, schema: CustomColumnSchema?) -> Content {
        guard let schema, let kind = CustomColumnDefinition.Kind(name: schema.kind, options: schema.options) else {
            return .text(value)
        }
        switch kind {
        case .bool:
            return .text(CustomColumnRules.boolValue(value).map { $0 ? "Yes" : "No" } ?? value)
        case .rating:
            guard let halves = Int(value), halves > 0 else { return .text(value) }
            return .text(stars(halves))
        case .date:
            guard let date = PublicationDate(formValue: String(value.prefix(10))) else { return .text(value) }
            return .text(date.date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: TimeZone(secondsFromGMT: 0) ?? .gmt)))
        case .decimal:
            return .text(Double(value).map { $0.formatted(.number.precision(.fractionLength(0...2))) } ?? value)
        case .comments:
            return .html(value)
        case .text where schema.isMultiple:
            return .text(CustomColumnRules.items(value).joined(separator: ", "))
        case .integer, .enumeration, .text:
            return .text(value)
        }
    }

    /// `9` → "★★★★½".
    static func stars(_ halves: Int) -> String {
        String(repeating: "★", count: halves / 2) + (halves % 2 == 1 ? "½" : "")
    }

    /// A filter value's label (Yes/No for booleans, stars for ratings).
    static func valueLabel(_ value: String, schema: CustomColumnSchema) -> String {
        if case .text(let text) = content(value, schema: schema) { return text }
        return value
    }
}
