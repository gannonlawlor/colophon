import Foundation
import SwiftSoup

/// Shelves and their books read from CWA's HTML pages (session auth), for profiles without a
/// password: the OPDS feeds need HTTP Basic, which a browser sign-in cannot provide.
public enum ShelfPageParser {
    /// The shelves in the layout's sidebar: `a[href=/shelf/<id>]` ("Name (Public) (6)") and
    /// `a[href=/magicshelf/<id>]` ("📖 Name (0)"). A path prefix in front of the links is allowed.
    public static func sidebarShelves(_ html: String) throws -> [RemoteShelf] {
        let document = try SwiftSoup.parse(html)
        var shelves: [RemoteShelf] = []
        var seen = Set<String>()
        for link in try document.select("a[href]") {
            let href = try link.attr("href")
            guard let (kind, id) = shelfLink(href), seen.insert("\(kind.rawValue)/\(id)").inserted else { continue }
            var name = try link.text().trimmingCharacters(in: .whitespacesAndNewlines)
            // Trailing "(6)" count.
            if let range = name.range(of: #"\s*\(\d+\)$"#, options: .regularExpression) { name.removeSubrange(range) }
            var isPublic = false
            if kind == .regular, name.hasSuffix(" (Public)") {
                isPublic = true
                name = String(name.dropLast(" (Public)".count))
            }
            var icon: String?
            if kind == .magic, let first = name.first, first.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) {
                icon = String(first)
                name = String(name.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            shelves.append(RemoteShelf(id: id, kind: kind, name: name, isPublic: isPublic, icon: icon))
        }
        return shelves.sorted { ($0.kind == .regular ? 0 : 1, $0.id) < ($1.kind == .regular ? 0 : 1, $1.id) }
    }

    /// Book ids linked from a shelf page (`/shelf/<id>`), in page order, without repeats.
    public static func bookIDs(_ html: String) throws -> [Int] {
        let document = try SwiftSoup.parse(html)
        var ids: [Int] = []
        var seen = Set<Int>()
        for link in try document.select("a[href*=/book/]") {
            let href = try link.attr("href")
            guard let range = href.range(of: #"/book/(\d+)$"#, options: .regularExpression),
                  let id = Int(href[range].dropFirst("/book/".count)), seen.insert(id).inserted
            else { continue }
            ids.append(id)
        }
        return ids
    }

    static func shelfLink(_ href: String) -> (RemoteShelf.Kind, Int)? {
        let path = href.split(separator: "?").first.map(String.init) ?? href
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 2, let id = Int(parts[parts.count - 1]) else { return nil }
        switch parts[parts.count - 2] {
        case "shelf": return (.regular, id)
        case "magicshelf": return (.magic, id)
        default: return nil
        }
    }
}

extension OPDSBookEntry {
    /// A shelf member known only by its book id (from an HTML shelf page).
    public init(bookID: Int) {
        self.uuid = ""
        self.bookID = bookID
        self.title = ""
        self.authors = []
        self.pubdate = nil
        self.formats = []
        self.tags = []
        self.languageCodes = []
    }
}

extension ParsedPage {
    /// The signed-in account's name from the layout's account link (`#top_user`).
    public var accountName: String? {
        guard let link = try? document.getElementById("top_user") else { return nil }
        let name = ((try? link.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}

/// One book's details read from its HTML page (`/book/<id>`, session auth), for profiles without a
/// password (`/ajax/book` needs HTTP Basic). Read from CWA v4.0.8's `detail.html`:
///
/// - `.formats a[href*=/download/<id>/<format>/]` with the text "EPUB (1.4 KiB)" (only shown to an
///   account with the download role; the size is rounded by the page).
/// - `#detail-rating` `value` in stars (0–5); `button.uuid-copy[data-uuid]`; tags as
///   `[data-tag]`; authors as `a[href*=/author/]`.
///
/// The page gives no machine-readable publication date or last-modified time; both stay `nil`.
public enum BookPageParser {
    public static func details(_ html: String, bookID: Int) throws -> RemoteBookDetails? {
        let document = try SwiftSoup.parse(html)
        guard let uuid = try document.select("[data-uuid]").first().map({ try $0.attr("data-uuid") }), !uuid.isEmpty else {
            return nil
        }
        var formats: [RemoteFormat] = []
        var seen = Set<String>()
        for link in try document.select(".formats a[href*=/download/]") {
            let href = try link.attr("href")
            let parts = href.split(separator: "/").map(String.init)
            guard let index = parts.firstIndex(of: "download"), parts.count > index + 2,
                  Int(parts[index + 1]) == bookID else { continue }
            let format = parts[index + 2].uppercased()
            guard seen.insert(format).inserted else { continue }
            formats.append(RemoteFormat(format: format, size: size(in: try link.text()), modified: nil))
        }
        var rating: Int?
        if let stars = try document.select("#detail-rating").first().flatMap({ Double(try $0.attr("value")) }), stars > 0 {
            rating = Int((stars * 2).rounded())
        }
        let tags = try document.select("[data-tag]").array().map { try $0.attr("data-tag") }.filter { !$0.isEmpty }
        var authors: [String] = []
        for link in try document.select("a[href*=/author/]") {
            let name = try link.text().trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, !authors.contains(name) { authors.append(name) }
        }
        return RemoteBookDetails(id: bookID, uuid: uuid, pubdate: nil, rating: rating, lastModified: nil,
                                 formats: formats, languageCodes: [], tags: tags, authors: authors)
    }

    /// "EPUB (1.4 KiB)" → 1434. Units as Jinja's `filesizeformat` writes them (binary or decimal).
    static func size(in text: String) -> Int64? {
        guard let range = text.range(of: #"\(([\d.]+)\s*([A-Za-z]+)\)"#, options: .regularExpression) else { return nil }
        let inner = text[range].dropFirst().dropLast().split(separator: " ", omittingEmptySubsequences: true)
        guard inner.count == 2, let value = Double(inner[0]) else { return nil }
        let factor: Double = switch inner[1].lowercased() {
        case "bytes", "byte", "b": 1
        case "kib": 1024
        case "kb": 1000
        case "mib": 1024 * 1024
        case "mb": 1_000_000
        case "gib": 1024 * 1024 * 1024
        case "gb": 1_000_000_000
        default: 0
        }
        return factor == 0 ? nil : Int64((value * factor).rounded())
    }
}
