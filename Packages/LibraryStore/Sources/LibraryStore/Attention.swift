import Foundation
import GRDB

/// A cheap, reliable check on the local index that flags a book as needing attention.
///
/// "Unknown" is not "missing": identifiers load on demand (`bookEnrichment.identifiersAt`) and
/// the publication date arrives with the details enrichment (`detailsAt`). Until a book's value
/// has been loaded it does not match the rule; it is counted separately as unknown.
public enum AttentionRule: String, CaseIterable, Sendable, Codable, Identifiable {
    case noCover
    case noDescription
    case noTags
    case noSeries
    case noIdentifiers
    case noLanguage
    case noPublisher
    case noPubdate
    case unknownAuthor
    case fileNameTitle

    public var id: String { rawValue }

    /// Books that match (the value is known to be missing).
    var predicate: SQL {
        switch self {
        case .noCover:
            return "book.hasCover = 0"
        case .noDescription:
            // Empty or only empty paragraphs/line breaks (what calibre stores for "nothing").
            return """
                trim(replace(replace(replace(replace(replace(replace(replace(coalesce(book.comments, ''),
                    '<p>', ''), '</p>', ''), '<br>', ''), '<br/>', ''), '<div>', ''), '</div>', ''), '&nbsp;', ''),
                    ' ' || char(9) || char(10) || char(13)) = ''
                """
        case .noTags:
            return "NOT EXISTS (SELECT 1 FROM bookTag WHERE bookTag.bookId = book.id)"
        case .noSeries:
            return "book.seriesId IS NULL"
        case .noIdentifiers:
            return """
                coalesce(book.isbn, '') = ''
                AND EXISTS (SELECT 1 FROM bookEnrichment e WHERE e.bookId = book.id AND e.identifiersAt IS NOT NULL)
                AND NOT EXISTS (SELECT 1 FROM bookIdentifier WHERE bookIdentifier.bookId = book.id)
                """
        case .noLanguage:
            return "NOT EXISTS (SELECT 1 FROM bookLanguage WHERE bookLanguage.bookId = book.id)"
        case .noPublisher:
            return "NOT EXISTS (SELECT 1 FROM bookPublisher WHERE bookPublisher.bookId = book.id)"
        case .noPubdate:
            // calibre's "no date" is 0101-01-01; anything before year 102 is a placeholder.
            return """
                EXISTS (SELECT 1 FROM bookEnrichment e WHERE e.bookId = book.id AND e.detailsAt IS NOT NULL)
                AND (book.pubdate IS NULL OR book.pubdate < '0102-01-01')
                """
        case .unknownAuthor:
            // SQLite's lower() folds ASCII only, so the list carries each placeholder both as
            // written and lower-cased (`AuthorPlaceholders.matchForms`).
            let names: SQL = AuthorPlaceholders.matchForms.map { "\($0)" as SQL }.joined(separator: ", ")
            return """
                NOT EXISTS (SELECT 1 FROM bookAuthor WHERE bookAuthor.bookId = book.id)
                OR EXISTS (SELECT 1 FROM bookAuthor JOIN author ON author.id = bookAuthor.authorId
                           WHERE bookAuthor.bookId = book.id
                             AND (lower(trim(author.name)) IN (\(names)) OR trim(author.name) IN (\(names))))
                """
        case .fileNameTitle:
            // A title that still looks like the uploaded file's name.
            let extensions = ["epub", "pdf", "mobi", "azw", "azw3", "kepub", "cbz", "cbr", "fb2", "txt", "docx", "rtf", "djvu"]
            let suffixes: SQL = extensions.map { "lower(book.title) LIKE \("%." + $0)" as SQL }.joined(separator: " OR ")
            return "(\(suffixes)) OR (instr(book.title, '_') > 0 AND instr(book.title, ' ') = 0)"
        }
    }

    /// Books whose value is not loaded yet, so the rule cannot say (`nil`: always known).
    var unknownPredicate: SQL? {
        switch self {
        case .noIdentifiers:
            return """
                coalesce(book.isbn, '') = ''
                AND NOT EXISTS (SELECT 1 FROM bookEnrichment e WHERE e.bookId = book.id AND e.identifiersAt IS NOT NULL)
                AND NOT EXISTS (SELECT 1 FROM bookIdentifier WHERE bookIdentifier.bookId = book.id)
                """
        case .noPubdate:
            return "NOT EXISTS (SELECT 1 FROM bookEnrichment e WHERE e.bookId = book.id AND e.detailsAt IS NOT NULL)"
        default:
            return nil
        }
    }
}

/// A needs-attention scope for `BookFilter`: books matching `rule`, without (or, with
/// `dismissed`, only) the books dismissed for it.
public struct AttentionScope: Sendable, Hashable, Codable {
    public var rule: AttentionRule
    public var dismissed: Bool

    public init(rule: AttentionRule, dismissed: Bool = false) {
        self.rule = rule
        self.dismissed = dismissed
    }

    var clause: SQL {
        let dismissal: SQL = "EXISTS (SELECT 1 FROM attentionDismissal d WHERE d.bookId = book.id AND d.rule = \(rule.rawValue))"
        return dismissed ? "(\(rule.predicate)) AND \(dismissal)" : "(\(rule.predicate)) AND NOT \(dismissal)"
    }
}

/// Counts for one rule.
public struct AttentionCount: Sendable, Hashable {
    /// Matching books not dismissed.
    public var matching: Int
    /// Matching books dismissed for this rule.
    public var dismissed: Int
    /// Books whose value is not loaded yet (identifiers, publication date).
    public var unknown: Int

    public init(matching: Int = 0, dismissed: Int = 0, unknown: Int = 0) {
        self.matching = matching
        self.dismissed = dismissed
        self.unknown = unknown
    }
}

extension LibraryStore {
    /// Hides a book from a rule's queue (kept until restored; dropped with the book).
    public func dismissAttention(bookID: Int, rule: AttentionRule, at date: Date = Date()) throws {
        try writer.write { db in
            try db.execute(sql: """
                INSERT INTO attentionDismissal(bookId, rule, dismissedAt) VALUES (?, ?, ?)
                ON CONFLICT(bookId, rule) DO UPDATE SET dismissedAt = excluded.dismissedAt
                """, arguments: [bookID, rule.rawValue, date])
        }
    }

    /// Puts a dismissed book back into a rule's queue.
    public func restoreAttention(bookID: Int, rule: AttentionRule) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM attentionDismissal WHERE bookId = ? AND rule = ?", arguments: [bookID, rule.rawValue])
        }
    }

    /// Counts per rule for books passing `archived`.
    public func attentionCounts(_ rules: [AttentionRule] = AttentionRule.allCases, archived: ArchivedFilter = .hide) throws -> [AttentionRule: AttentionCount] {
        try writer.read { db in try Self.attentionCounts(db, rules: rules, archived: archived) }
    }

    public func observeAttentionCounts(_ rules: [AttentionRule] = AttentionRule.allCases,
                                       archived: ArchivedFilter = .hide) -> AsyncThrowingStream<[AttentionRule: AttentionCount], any Error> {
        observe { db in try Self.attentionCounts(db, rules: rules, archived: archived) }
    }

    /// Books that need attention under any of `rules` (each without its dismissals).
    public func observeAttentionBookCount(_ rules: [AttentionRule], archived: ArchivedFilter = .hide) -> AsyncThrowingStream<Int, any Error> {
        observe { db in try Self.attentionBookCount(db, rules: rules, archived: archived) }
    }

    /// The rules (from `rules`) that a book currently needs attention under (dismissals excluded).
    public func attentionRules(forBookID bookID: Int, among rules: [AttentionRule] = AttentionRule.allCases) throws -> [AttentionRule] {
        try writer.read { db in
            try rules.filter { rule in
                let clause = AttentionScope(rule: rule).clause
                return try SQLRequest<Int>(literal: "SELECT COUNT(*) FROM book WHERE book.id = \(bookID) AND \(clause)").fetchOne(db) ?? 0 > 0
            }
        }
    }

    static func attentionBookCount(_ db: Database, rules: [AttentionRule], archived: ArchivedFilter) throws -> Int {
        guard !rules.isEmpty else { return 0 }
        var base = BookFilter()
        base.archived = archived
        let scope = BookQuery(filter: base).whereClause() ?? "1"
        let any: SQL = rules.map { "(\(AttentionScope(rule: $0).clause))" as SQL }.joined(separator: " OR ")
        return try SQLRequest<Int>(literal: "SELECT COUNT(*) FROM book WHERE (\(scope)) AND (\(any))").fetchOne(db) ?? 0
    }

    static func attentionCounts(_ db: Database, rules: [AttentionRule], archived: ArchivedFilter) throws -> [AttentionRule: AttentionCount] {
        var base = BookFilter()
        base.archived = archived
        let scope = BookQuery(filter: base).whereClause() ?? "1"
        var counts: [AttentionRule: AttentionCount] = [:]
        for rule in rules {
            let open = AttentionScope(rule: rule).clause
            let dismissed = AttentionScope(rule: rule, dismissed: true).clause
            var count = AttentionCount()
            count.matching = try SQLRequest<Int>(literal: "SELECT COUNT(*) FROM book WHERE (\(scope)) AND \(open)").fetchOne(db) ?? 0
            count.dismissed = try SQLRequest<Int>(literal: "SELECT COUNT(*) FROM book WHERE (\(scope)) AND \(dismissed)").fetchOne(db) ?? 0
            if let unknown = rule.unknownPredicate {
                count.unknown = try SQLRequest<Int>(literal: "SELECT COUNT(*) FROM book WHERE (\(scope)) AND (\(unknown))").fetchOne(db) ?? 0
            }
            counts[rule] = count
        }
        return counts
    }
}

/// Author names that stand for "no author".
///
/// CWA writes its translated `_('Unknown')` as the author of a book that has none: on upload
/// (`cps/uploader.py`) and when an edit leaves the authors empty (`cps/editbooks.py`), in the
/// language of the account that did it; calibre's own import writes its "Unknown". So the
/// placeholder depends on who added the book, not on the reader's language, and every
/// translation CWA v4.0.8 ships (`cps/translations/*/messages.po`, msgid "Unknown") counts.
public enum AuthorPlaceholders {
    static let names: [String] = [
        "Unknown", "Unknown Author", "Anonymous Author", "N/A",
        // CWA v4.0.8 translations of "Unknown".
        "غير معروف", "Neznámý", "Unbekannt", "ʼΑγνωστο", "Άγνωστο", "Desconocido", "Tuntematon", "Inconnu",
        "Descoñecido", "Ismeretlen", "Tidak diketahui", "Sconosciuto", "不明", "មិនដឹង", "알 수 없음", "Onbekend",
        "Ukjent", "Nieznany", "Desconhecido", "Неизвестно", "Neznámy", "Neznano", "Okänd", "Bilinmeyen",
        "Невідомий", "Không rõ", "未知",
    ]

    /// Each name as written and lower-cased, plus the empty name.
    static let matchForms: [String] = {
        var forms: [String] = [""]
        for name in names {
            for form in [name, name.lowercased()] where !forms.contains(form) { forms.append(form) }
        }
        return forms
    }()

    /// Whether an author name is a placeholder (case-insensitive, trimmed).
    public static func isPlaceholder(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty || names.contains { $0.lowercased() == trimmed }
    }
}
