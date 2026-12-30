import Foundation

/// A parsed OPDS (Atom) feed.
public struct OPDSFeed: Sendable, Equatable {
    public var entries: [OPDSEntry]
    /// Feed-level links (`self`, `next`, `start`, …).
    public var links: [OPDSLink]

    /// The `rel="next"` link, when the server paginates.
    public var nextHref: String? {
        links.first { $0.rel == "next" }?.href
    }
}

/// An Atom `<link>`.
public struct OPDSLink: Sendable, Equatable {
    public var rel: String?
    public var href: String
    public var type: String?
    /// `length` attribute (file size in bytes) on acquisition links.
    public var length: Int64?
    /// `mtime` attribute on acquisition links.
    public var mtime: String?

    public init(rel: String?, href: String, type: String?, length: Int64?, mtime: String?) {
        self.rel = rel
        self.href = href
        self.type = type
        self.length = length
        self.mtime = mtime
    }
}

/// An Atom `<category>`. CWA emits one per tag (BISAC scheme) and one per custom-column value
/// (scheme `custom_column:<label>`).
public struct OPDSCategory: Sendable, Equatable {
    public var scheme: String?
    public var term: String
    public var label: String?

    public init(scheme: String?, term: String, label: String?) {
        self.scheme = scheme
        self.term = term
        self.label = label
    }
}

/// A raw Atom `<entry>`.
public struct OPDSEntry: Sendable, Equatable {
    public var id: String
    public var title: String
    public var authors: [String]
    public var published: String?
    public var updated: String?
    public var languages: [String]
    public var categories: [OPDSCategory]
    public var summary: String?
    public var links: [OPDSLink]

    public init(
        id: String, title: String, authors: [String], published: String?, updated: String?,
        languages: [String], categories: [OPDSCategory], summary: String?, links: [OPDSLink]
    ) {
        self.id = id
        self.title = title
        self.authors = authors
        self.published = published
        self.updated = updated
        self.languages = languages
        self.categories = categories
        self.summary = summary
        self.links = links
    }
}

/// Parses OPDS feeds with Foundation's `XMLParser`.
public struct OPDSParser: Sendable {
    public init() {}

    /// Throws `CWAError.unsupportedServer` when the body is not an Atom feed.
    public func parse(_ data: Data) throws -> OPDSFeed {
        let delegate = OPDSParserDelegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), delegate.sawFeed else {
            let reason = parser.parserError.map { "\($0.localizedDescription)" } ?? "no <feed> element"
            throw CWAError.unsupportedServer("OPDS feed could not be parsed: \(reason)")
        }
        return OPDSFeed(entries: delegate.entries, links: delegate.feedLinks)
    }
}

private final class OPDSParserDelegate: NSObject, XMLParserDelegate {
    var sawFeed = false
    var entries: [OPDSEntry] = []
    var feedLinks: [OPDSLink] = []

    private var current: OPDSEntry?
    private var text = ""
    private var inAuthor = false

    /// The Atom element's name, or `nil` for an extension element. Atom is the feeds' default
    /// namespace, so its elements have no prefix. An extension can reuse a name: NextGen's
    /// `<calibre:id>6</calibre:id>` follows the entry's own `<id>` and must not replace it. Only the
    /// Dublin Core language (`dcterms:language`) is read from an extension.
    private static func fieldName(_ qualified: String) -> String? {
        guard let colon = qualified.firstIndex(of: ":") else { return qualified }
        let local = String(qualified[qualified.index(after: colon)...])
        return local == "language" ? local : nil
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes: [String: String] = [:]
    ) {
        text = ""
        guard let name = Self.fieldName(elementName) else { return }
        switch name {
        case "feed":
            sawFeed = true
        case "entry":
            current = OPDSEntry(id: "", title: "", authors: [], published: nil, updated: nil,
                                languages: [], categories: [], summary: nil, links: [])
        case "author":
            inAuthor = true
        case "link":
            guard let href = attributes["href"] else { return }
            let link = OPDSLink(
                rel: attributes["rel"], href: href, type: attributes["type"],
                length: attributes["length"].flatMap { Int64($0) }, mtime: attributes["mtime"]
            )
            if current != nil { current?.links.append(link) } else { feedLinks.append(link) }
        case "category":
            guard current != nil, let term = attributes["term"] else { return }
            current?.categories.append(OPDSCategory(scheme: attributes["scheme"], term: term, label: attributes["label"]))
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        text += String(decoding: CDATABlock, as: UTF8.self)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { text = "" }
        guard current != nil, let name = Self.fieldName(elementName) else { return }
        switch name {
        case "entry":
            if let entry = current { entries.append(entry) }
            current = nil
        case "author":
            inAuthor = false
        case "name" where inAuthor:
            if !value.isEmpty { current?.authors.append(ListSplitting.authorName(value)) }
        case "id":
            current?.id = value
        case "title":
            current?.title = value
        case "published":
            current?.published = value
        case "updated":
            current?.updated = value
        case "language":
            if !value.isEmpty { current?.languages.append(value) }
        case "summary", "content":
            if !value.isEmpty, current?.summary == nil { current?.summary = value }
        default:
            break
        }
    }
}
