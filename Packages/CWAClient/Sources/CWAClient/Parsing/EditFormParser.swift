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
public struct CustomColumnDefinition: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case enumeration(options: [String])
        case number
        case text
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

    static func customColumns(in form: Element) throws -> [CustomColumnDefinition] {
        var result: [CustomColumnDefinition] = []
        for control in try form.select("[name^=custom_column_]") {
            let key = try control.attr("name")
            let id = try control.attr("id")
            let label = (try? form.select("label[for=\(id.isEmpty ? key : id)]").first()?.text()) ?? key
            let kind: CustomColumnDefinition.Kind
            if control.tagName() == "select" {
                let options = try control.select("option").map { option in
                    option.hasAttr("value") ? try option.attr("value") : try option.text()
                }.filter { !$0.isEmpty }
                kind = .enumeration(options: options)
            } else if try control.attr("type") == "number" {
                kind = .number
            } else {
                kind = .text
            }
            result.append(CustomColumnDefinition(key: key, label: label, kind: kind))
        }
        return result
    }
}
