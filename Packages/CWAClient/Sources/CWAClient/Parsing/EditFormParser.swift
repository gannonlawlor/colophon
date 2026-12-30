import Foundation
import SwiftSoup

/// A book identifier (`isbn`, `goodreads`, `amazon`, `uri`, …). Types are lower-cased.
public struct BookIdentifier: Sendable, Hashable, Codable {
    public var type: String
    public var value: String

    public init(type: String, value: String) {
        self.type = type.lowercased()
        self.value = value
    }
}

/// A custom column definition read from the edit form.
///
/// CWA does not expose series and composite columns at all, and the form does not say whether a
/// text column takes several values (see `CustomColumnRules.isMultiple`).
public struct CustomColumnDefinition: Sendable, Equatable, Hashable, Codable {
    public enum Kind: Sendable, Equatable, Hashable, Codable {
        /// A fixed list of permitted values (`<select>` without explicit option values).
        case enumeration(options: [String])
        /// Whole numbers (`type=number step=1`).
        case integer
        /// Decimal numbers (`type=number` with another step).
        case decimal
        /// Yes / No / unset (`<select>` with `None`/`True`/`False`).
        case bool
        /// Stars 0.5–5 in halves (`type=number min=1 max=5 step=0.5`); stored as 0–10.
        case rating
        /// A date (`class=datepicker`), `YYYY-MM-DD`.
        case date
        /// HTML text (`<textarea>`), cleaned by the server like the description.
        case comments
        /// Free text; single or multiple values.
        case text

        /// A short, stable name for storage and logs.
        public var name: String {
            switch self {
            case .enumeration: "enumeration"
            case .integer: "integer"
            case .decimal: "decimal"
            case .bool: "bool"
            case .rating: "rating"
            case .date: "date"
            case .comments: "comments"
            case .text: "text"
            }
        }

        /// The kind for a stored `name` (enumeration options come separately).
        public init?(name: String, options: [String] = []) {
            switch name {
            case "enumeration": self = .enumeration(options: options)
            case "integer": self = .integer
            case "decimal": self = .decimal
            case "bool": self = .bool
            case "rating": self = .rating
            case "date": self = .date
            case "comments": self = .comments
            case "text": self = .text
            default: return nil
            }
        }

        public var options: [String] {
            if case .enumeration(let options) = self { return options }
            return []
        }
    }

    /// Form/route key, e.g. `custom_column_1`.
    public var key: String
    /// Display label, e.g. "Mood".
    public var label: String
    public var kind: Kind

    public init(key: String, label: String, kind: Kind) {
        self.key = key
        self.label = label
        self.kind = kind
    }

    /// The column's number (`custom_column_3` → 3).
    public var number: Int? { Int(key.dropFirst("custom_column_".count)) }
}

/// The full edit form `GET /admin/book/<id>` (`form#book_edit_frm`).
///
/// `fields` is what a browser would submit for the form as loaded (unchecked checkboxes and
/// file inputs omitted). Phase 3's full-form save must start from these and send every field
/// back (see API_NOTES §5.2).
public struct BookEditForm: Sendable, Equatable {
    public var bookID: Int
    public var fields: [FormField]
    public var identifiers: [BookIdentifier]
    public var customColumns: [CustomColumnDefinition]
    /// Whether saving the form sets every field again, with the damage `FullFormProtector` guards
    /// against. CWA 5 changes only what differs from this form.
    public var rewritesEveryField = true

    public init(bookID: Int, fields: [FormField], identifiers: [BookIdentifier], customColumns: [CustomColumnDefinition]) {
        self.bookID = bookID
        self.fields = fields
        self.identifiers = identifiers
        self.customColumns = customColumns
    }

    /// The value of the first field named `name`.
    public func value(of name: String) -> String? {
        fields.first { $0.name == name }?.value
    }
}

/// Parses `form#book_edit_frm`.
public struct EditFormParser: Sendable {
    public init() {}

    /// Throws `CWAError.unsupportedServer` when the page has no edit form (shape changed),
    /// `CWAError.decoding` when the HTML cannot be parsed.
    public func parse(_ html: String, bookID: Int) throws -> BookEditForm {
        let document: Document
        do {
            document = try SwiftSoup.parse(html)
        } catch {
            throw CWAError.decoding("HTML: \(error)")
        }
        guard let form = try? document.getElementById("book_edit_frm") else {
            throw CWAError.unsupportedServer("edit form book_edit_frm not found")
        }
        do {
            let fields = try Self.submittableFields(of: form)
            return BookEditForm(
                bookID: bookID,
                fields: fields,
                identifiers: Self.identifiers(from: fields),
                customColumns: try Self.customColumns(in: form)
            )
        } catch let error as CWAError {
            throw error
        } catch {
            throw CWAError.decoding("edit form: \(error)")
        }
    }

    static func submittableFields(of form: Element) throws -> [FormField] {
        var out: [FormField] = []
        for control in try form.select("input[name], textarea[name], select[name]") {
            let name = try control.attr("name")
            switch control.tagName() {
            case "textarea":
                // SwiftSoup's text() collapses whitespace; the raw text keeps the HTML description intact.
                out.append(FormField(name, control.textNodes().map { $0.getWholeText() }.joined()))
            case "select":
                let options = try control.select("option")
                let selected = options.first { $0.hasAttr("selected") } ?? options.first()
                if let selected {
                    let value = selected.hasAttr("value") ? try selected.attr("value") : try selected.text()
                    out.append(FormField(name, value))
                }
            default:
                let type = try control.attr("type").lowercased()
                if ["file", "submit", "button", "image", "reset"].contains(type) { continue }
                if type == "checkbox" || type == "radio" {
                    guard control.hasAttr("checked") else { continue }
                    let value = try control.attr("value")
                    out.append(FormField(name, value.isEmpty ? "on" : value))
                } else {
                    out.append(FormField(name, try control.attr("value")))
                }
            }
        }
        return out
    }

    static func identifiers(from fields: [FormField]) -> [BookIdentifier] {
        var result: [BookIdentifier] = []
        for field in fields where field.name.hasPrefix("identifier-type-") {
            let key = field.name.dropFirst("identifier-type-".count)
            guard let value = fields.first(where: { $0.name == "identifier-val-\(key)" })?.value,
                  !field.value.isEmpty
            else { continue }
            result.append(BookIdentifier(type: field.value, value: value))
        }
        return result
    }

    /// NextGen writes "Genre (comma separated)", translated, as the label of a column with several
    /// values. The button that opens its value picker, when there is one, has the bare name.
    private static func nextGenTextLabel(_ label: String, control: Element, form: Element) throws -> String {
        let columnID = try control.attr("name").dropFirst("custom_column_".count)
        if let name = try form.select("[data-column-id=\(columnID)][data-column-name]").first()?.attr("data-column-name"), !name.isEmpty {
            return name
        }
        guard control.tagName() == "textarea", let hint = label.range(of: " (", options: .backwards) else { return label }
        return String(label[..<hint.lowerBound])
    }

    static func customColumns(in form: Element) throws -> [CustomColumnDefinition] {
        var result: [CustomColumnDefinition] = []
        for control in try form.select("[name^=custom_column_]") {
            let key = try control.attr("name")
            let id = try control.attr("id")
            var label = (try? form.select("label[for=\(id.isEmpty ? key : id)]").first()?.text()) ?? key
            let kind: CustomColumnDefinition.Kind
            if control.tagName() == "select" {
                let values = try control.select("option").map { option in
                    option.hasAttr("value") ? try option.attr("value") : try option.text()
                }.filter { !$0.isEmpty }
                kind = Set(values) == ["None", "True", "False"] || Set(values) == ["True", "False"]
                    ? .bool : .enumeration(options: values)
            } else if control.hasAttr("data-custom-column-text") {
                // NextGen: text columns are marked, and one with several values is a textarea too.
                kind = .text
                label = try Self.nextGenTextLabel(label, control: control, form: form)
            } else if control.tagName() == "textarea" {
                kind = .comments
            } else if try control.attr("type") == "number" {
                let step = try control.attr("step")
                if try control.attr("max") == "5", step == "0.5" {
                    kind = .rating
                } else if step == "1" || step.isEmpty {
                    kind = .integer
                } else {
                    kind = .decimal
                }
            } else if control.hasClass("datepicker") {
                kind = .date
            } else {
                kind = .text
            }
            result.append(CustomColumnDefinition(key: key, label: label, kind: kind))
        }
        return result
    }
}
