import Foundation

/// Display names and web links for book identifiers (calibre types, lower-cased).
enum IdentifierLinks {
    static func displayName(_ type: String) -> String {
        switch type.lowercased() {
        case "isbn": "ISBN"
        case "goodreads": "Goodreads"
        case "amazon", "mobi-asin", "asin": "Amazon"
        case "google": "Google Books"
        case "doi": "DOI"
        case "oclc": "OCLC"
        case "openlibrary", "olid": "Open Library"
        case "lccn": "LCCN"
        case "uri", "url": "Link"
        case "kobo": "Kobo"
        case "barnesnoble": "Barnes & Noble"
        default: type.isEmpty ? "Identifier" : type.prefix(1).uppercased() + type.dropFirst()
        }
    }

    /// A web page for the identifier when the scheme is known and the value is well formed.
    static func url(type: String, value: String) -> URL? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let encoded = value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/", "?", "#"])) else {
            return nil
        }
        switch type.lowercased() {
        case "isbn":
            let digits = value.filter { $0.isNumber || $0 == "X" || $0 == "x" }
            guard digits.count == 10 || digits.count == 13 else { return nil }
            return URL(string: "https://www.worldcat.org/isbn/\(digits.uppercased())")
        case "goodreads":
            return URL(string: "https://www.goodreads.com/book/show/\(encoded)")
        case "amazon", "mobi-asin", "asin":
            return URL(string: "https://www.amazon.com/dp/\(encoded)")
        case "google":
            return URL(string: "https://books.google.com/books?id=\(encoded)")
        case "doi":
            return URL(string: "https://doi.org/\(value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? encoded)")
        case "oclc":
            return URL(string: "https://www.worldcat.org/oclc/\(encoded)")
        case "openlibrary", "olid":
            return URL(string: "https://openlibrary.org/books/\(encoded)")
        case "lccn":
            return URL(string: "https://lccn.loc.gov/\(encoded)")
        case "uri", "url":
            return DescriptionRenderer.safeLink(value)
        default:
            return nil
        }
    }
}
