import Foundation

/// A validated ISBN, normalised to ISBN-13.
///
/// Accepts ISBN-10 (last character may be `X`) and ISBN-13 / EAN-13 Bookland codes (prefix 978
/// or 979), with or without spaces and hyphens, and an `ISBN` label. The check digit must be
/// right. ISBN-10 converts to ISBN-13 with the 978 prefix; a 978 ISBN-13 also has an ISBN-10 form.
public struct ISBN: Sendable, Hashable, Codable, CustomStringConvertible {
    /// Thirteen digits, no separators.
    public let isbn13: String

    public enum Problem: Error, Sendable, Equatable, CustomStringConvertible {
        case empty
        /// Characters other than digits, separators and a final X.
        case invalidCharacters
        case wrongLength(Int)
        case badChecksum
        /// A valid EAN-13 that is not a book (prefix other than 978/979).
        case notABook

        public var description: String {
            switch self {
            case .empty: "Enter an ISBN."
            case .invalidCharacters: "An ISBN has only digits (and an X at the end of an ISBN-10)."
            case .wrongLength(let count): "An ISBN has 10 or 13 digits; this has \(count)."
            case .badChecksum: "This is not a valid ISBN: the check digit does not match. Check for a typing mistake."
            case .notABook: "This barcode is not an ISBN. Book barcodes start with 978 or 979."
            }
        }
    }

    public init(_ text: String) throws(Problem) {
        var raw = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        for label in ["ISBN-13:", "ISBN-10:", "ISBN13:", "ISBN10:", "ISBN:", "ISBN"] where raw.hasPrefix(label) {
            raw = String(raw.dropFirst(label.count))
            break
        }
        let characters = raw.filter { !" -\u{2010}\u{2011}\u{2012}\u{2013}\t".contains($0) }
        guard !characters.isEmpty else { throw .empty }
        let isDigit: (Character) -> Bool = { $0.isASCII && $0.isNumber }
        switch characters.count {
        case 10:
            let body = characters.prefix(9)
            guard body.allSatisfy(isDigit), let last = characters.last, isDigit(last) || last == "X" else {
                throw .invalidCharacters
            }
            guard Self.isbn10CheckCharacter(String(body)) == last else { throw .badChecksum }
            let twelve = "978" + body
            isbn13 = twelve + String(Self.isbn13CheckDigit(twelve))
        case 13:
            guard characters.allSatisfy(isDigit) else { throw .invalidCharacters }
            guard Self.isbn13CheckDigit(String(characters.prefix(12))) == characters.last else { throw .badChecksum }
            guard characters.hasPrefix("978") || characters.hasPrefix("979") else { throw .notABook }
            isbn13 = characters
        default:
            guard characters.allSatisfy({ isDigit($0) || $0 == "X" }) else { throw .invalidCharacters }
            throw .wrongLength(characters.count)
        }
    }

    /// `nil` when `text` is not a valid ISBN.
    public static func parse(_ text: String) -> ISBN? {
        try? ISBN(text)
    }

    /// The ISBN-10 form (978 prefix only).
    public var isbn10: String? {
        guard isbn13.hasPrefix("978") else { return nil }
        let body = String(isbn13.dropFirst(3).prefix(9))
        return body + String(Self.isbn10CheckCharacter(body))
    }

    /// Both forms, for matching stored values.
    public var forms: [String] {
        [isbn13] + (isbn10.map { [$0] } ?? [])
    }

    /// Hyphenated only between prefix and the rest ("978-0141439846"): registration-group
    /// ranges are not bundled, so finer hyphenation is not attempted.
    public var display: String {
        "\(isbn13.prefix(3))-\(isbn13.dropFirst(3))"
    }

    public var description: String { isbn13 }

    static func isbn13CheckDigit(_ twelve: String) -> Character {
        let sum = twelve.compactMap(\.wholeNumberValue).enumerated().reduce(0) { total, item in
            total + item.element * (item.offset.isMultiple(of: 2) ? 1 : 3)
        }
        return Character(String((10 - sum % 10) % 10))
    }

    static func isbn10CheckCharacter(_ nine: String) -> Character {
        let sum = nine.compactMap(\.wholeNumberValue).enumerated().reduce(0) { total, item in
            total + item.element * (10 - item.offset)
        }
        let check = (11 - sum % 11) % 11
        return check == 10 ? "X" : Character(String(check))
    }
}
