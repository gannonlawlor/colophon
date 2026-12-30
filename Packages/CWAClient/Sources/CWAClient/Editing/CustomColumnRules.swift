import Foundation

/// How custom column values travel between the listing, the editor and the server (CWA 4.0.8,
/// read in `cps/editbooks.py` and verified by the contract tests).
///
/// Values are kept in the form `/ajax/listbooks` serialises them (`BookMetadata.customColumns`):
///
/// | Kind | Listing | Route (`/ajax/editbooks/custom_column_N`) |
/// |---|---|---|
/// | bool | `True` / `False` | `True` / `False` |
/// | integer, decimal | `2`, `4.99` | the number |
/// | rating | `0`–`10` (two per star) | stars, halves allowed: `4.5` (the server doubles it) |
/// | date | `2024-10-31` | `2024-10-31` (anything else becomes calibre's 0101-01-01) |
/// | comments | HTML | HTML (unescaped once, then cleaned like the description) |
/// | enumeration, text | the value | the value (whitespace trimmed) |
/// | multiple text | `a,b` | `a, b` (split on every `,`) |
///
/// An empty value clears the column. The route reports success for anything (API_NOTES §4.6), so
/// every value is validated here first and every save is verified by reading the book again.
public enum CustomColumnRules {
    // MARK: - Multiple values

    /// CWA does not say which text columns take several values. In the listing it joins a
    /// multi-value column's items with a bare `,`; a single value typed with a comma almost
    /// always has a space after it. So a column is treated as multi-value when any book's value
    /// contains a comma not followed by a space.
    public static func looksMultiple(listingValues: some Sequence<String>) -> Bool {
        listingValues.contains { value in
            let characters = Array(value)
            return characters.indices.contains { index in
                characters[index] == "," && (index + 1 == characters.count || characters[index + 1] != " ")
            }
        }
    }

    /// The items of a multi-value listing value.
    public static func items(_ value: String) -> [String] {
        value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// The listing form of multi-value items.
    public static func listingValue(items: [String]) -> String {
        items.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ",")
    }

    // MARK: - Comparing

    /// Whether two listing values mean the same thing for a column of `kind`.
    public static func isEqual(_ kind: CustomColumnDefinition.Kind, multiple: Bool, _ a: String, _ b: String) -> Bool {
        let x = a.trimmingCharacters(in: .whitespacesAndNewlines)
        let y = b.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .text where multiple:
            return items(x).sorted() == items(y).sorted()
        case .integer:
            if let i = Int(x), let j = Int(y) { return i == j }
        case .decimal:
            if let i = Double(x), let j = Double(y) { return abs(i - j) < 0.000_001 }
        case .bool:
            return boolValue(x) == boolValue(y)
        case .rating:
            return (Int(x) ?? 0) == (Int(y) ?? 0)
        case .date:
            return String(x.prefix(10)) == String(y.prefix(10))
        case .comments:
            return ServerValueRules.normalisedDescription(x) == ServerValueRules.normalisedDescription(y)
        case .text, .enumeration:
            break
        }
        return x == y
    }

    /// `true`/`false` for a stored boolean, `nil` when unset.
    public static func boolValue(_ value: String) -> Bool? {
        switch value.trimmingCharacters(in: .whitespaces).lowercased() {
        case "true", "1", "yes": true
        case "false", "0", "no": false
        default: nil
        }
    }

    // MARK: - Writing

    /// What to send to the single-field route for a listing value (empty clears).
    public static func routeValue(_ kind: CustomColumnDefinition.Kind, multiple: Bool, _ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        switch kind {
        case .text where multiple:
            return items(trimmed).joined(separator: ", ")
        case .rating:
            guard let halves = Int(trimmed), halves > 0 else { return "" }
            return RatingValue.stars(halves)
        case .bool:
            return boolValue(trimmed).map { $0 ? "True" : "False" } ?? ""
        case .date:
            return String(trimmed.prefix(10))
        case .comments:
            return value
        default:
            return trimmed
        }
    }

    /// Why a value cannot be saved to a column, or `nil`. `existing` lists the column's values
    /// elsewhere in the library (a multi-value column renames a case-insensitive match on every
    /// book, like tags).
    public static func validate(_ kind: CustomColumnDefinition.Kind, multiple: Bool, _ value: String, existing: [String] = []) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        switch kind {
        case .enumeration(let options):
            if !options.contains(trimmed) {
                return "“\(trimmed)” is not one of the permitted values (\(options.joined(separator: ", ")))."
            }
        case .integer:
            if Int(trimmed) == nil { return "Enter a whole number." }
        case .decimal:
            guard let number = Double(trimmed), number.isFinite else { return "Enter a number such as 4.5." }
        case .bool:
            if boolValue(trimmed) == nil { return "Choose Yes, No or nothing." }
        case .rating:
            guard let halves = Int(trimmed), (0...10).contains(halves) else { return "The rating must be between 0 and 5 stars." }
        case .date:
            guard trimmed.count == 10, let date = PublicationDate(formValue: trimmed), date.formValue == trimmed,
                  DateComponents(calendar: Calendar(identifier: .gregorian), year: date.year, month: date.month, day: date.day).isValidDate
            else { return "Enter a real date as YYYY-MM-DD." }
        case .comments:
            let hazards = ServerValueRules.descriptionHazards(value)
            if !hazards.isEmpty { return "The server would change this: \(hazards.joined(separator: "; "))." }
        case .text:
            guard multiple else { return nil }
            for item in items(trimmed) {
                let victims = ServerValueRules.renameVictims(of: item, among: existing)
                if !victims.isEmpty {
                    let list = victims.map { "“\($0)”" }.joined(separator: ", ")
                    return "The server would rename the existing value \(list) to “\(item)” on every book. Use the existing spelling instead."
                }
            }
        }
        return nil
    }
}
