import Foundation
import GRDB

/// A book the user wants (scanned or typed ISBN). Local only: never sent to the server.
public struct WishlistItem: Sendable, Hashable, Identifiable {
    public var id: Int64
    public var isbn: ISBN?
    public var title: String
    /// Display form ("Bram Stoker & Someone Else").
    public var authors: String
    public var publisher: String?
    public var year: Int?
    /// The provider's cover (a public URL), if the lookup found one.
    public var coverURL: String?
    public var note: String?
    public var addedAt: Date
    /// The library book that matched it; `nil` once acquired items lose their book (sign-out,
    /// the book deleted) or before acquisition.
    public var acquiredBookID: Int?
    public var acquiredAt: Date?

    public var isAcquired: Bool { acquiredAt != nil }

    public init(id: Int64, isbn: ISBN?, title: String, authors: String, publisher: String? = nil, year: Int? = nil,
                coverURL: String? = nil, note: String? = nil, addedAt: Date, acquiredBookID: Int? = nil, acquiredAt: Date? = nil) {
        self.id = id
        self.isbn = isbn
        self.title = title
        self.authors = authors
        self.publisher = publisher
        self.year = year
        self.coverURL = coverURL
        self.note = note
        self.addedAt = addedAt
        self.acquiredBookID = acquiredBookID
        self.acquiredAt = acquiredAt
    }

    init(row: Row) {
        self.init(
            id: row["id"], isbn: (row["isbn"] as String?).flatMap(ISBN.parse), title: row["title"], authors: row["authors"],
            publisher: row["publisher"], year: row["year"], coverURL: row["coverURL"], note: row["note"],
            addedAt: row["addedAt"], acquiredBookID: row["acquiredBookId"], acquiredAt: row["acquiredAt"]
        )
    }

    /// The whole wishlist as plain text for the share sheet: wanted books first, one per line.
    public static func shareText(_ items: [WishlistItem]) -> String {
        func line(_ item: WishlistItem) -> String {
            var text = "• \(item.title)"
            if !item.authors.isEmpty { text += " by \(item.authors)" }
            var details: [String] = []
            if let year = item.year { details.append(String(year)) }
            if let isbn = item.isbn { details.append("ISBN \(isbn.isbn13)") }
            if !details.isEmpty { text += " (\(details.joined(separator: ", ")))" }
            if let note = item.note, !note.isEmpty { text += ": \(note)" }
            return text
        }
        let wanted = items.filter { !$0.isAcquired }
        let acquired = items.filter(\.isAcquired)
        var sections: [String] = []
        if !wanted.isEmpty { sections.append((["My wishlist"] + wanted.map(line)).joined(separator: "\n")) }
        if !acquired.isEmpty { sections.append((["Already have"] + acquired.map(line)).joined(separator: "\n")) }
        return sections.joined(separator: "\n\n")
    }
}

/// What to add to the wishlist.
public struct WishlistInput: Sendable, Hashable {
    public var isbn: ISBN?
    public var title: String
    public var authors: String
    public var publisher: String?
    public var year: Int?
    public var coverURL: String?
    public var note: String?

    public init(isbn: ISBN?, title: String, authors: String, publisher: String? = nil, year: Int? = nil,
                coverURL: String? = nil, note: String? = nil) {
        self.isbn = isbn
        self.title = title
        self.authors = authors
        self.publisher = publisher
        self.year = year
        self.coverURL = coverURL
        self.note = note
    }
}

public enum WishlistAddResult: Sendable, Equatable {
    case added(WishlistItem)
    /// An item with the same ISBN was already on the list; nothing changed.
    case alreadyListed(WishlistItem)

    public var item: WishlistItem {
        switch self {
        case .added(let item), .alreadyListed(let item): item
        }
    }
}

public enum WishlistError: Error, Equatable, CustomStringConvertible {
    case missingTitle

    public var description: String { "A wishlist entry needs a title." }
}

extension LibraryStore {
    // MARK: - Reading

    /// Wanted items (newest first), then acquired ones (most recently acquired first).
    /// `search` matches title, authors, publisher, note and ISBN, case-insensitively.
    public func wishlistItems(search: String = "") throws -> [WishlistItem] {
        try writer.read { db in try Self.wishlistItems(db, search: search) }
    }

    public func observeWishlist(search: String = "") -> AsyncThrowingStream<[WishlistItem], any Error> {
        observe { db in try Self.wishlistItems(db, search: search) }
    }

    /// Number of wanted (not yet acquired) items.
    public func observeWantedCount() -> AsyncThrowingStream<Int, any Error> {
        observe { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM wishlistItem WHERE acquiredAt IS NULL") ?? 0 }
    }

    public func wishlistItem(isbn: ISBN) throws -> WishlistItem? {
        try writer.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM wishlistItem WHERE isbn = ?", arguments: [isbn.isbn13]).map(WishlistItem.init(row:))
        }
    }

    static func wishlistItems(_ db: Database, search: String) throws -> [WishlistItem] {
        var sql = "SELECT * FROM wishlistItem"
        var arguments = StatementArguments()
        let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let pattern = "%" + trimmed.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%"
            var clauses = ["title", "authors", "publisher", "note", "isbn"].map { "coalesce(\($0), '') LIKE ? ESCAPE '\\'" }
            arguments += [pattern, pattern, pattern, pattern, pattern]
            // A typed ISBN in either form finds its item.
            if let isbn = ISBN.parse(trimmed) {
                clauses.append("isbn = ?")
                arguments += [isbn.isbn13]
            }
            sql += " WHERE " + clauses.joined(separator: " OR ")
        }
        sql += " ORDER BY acquiredAt IS NOT NULL, coalesce(acquiredAt, addedAt) DESC, id DESC"
        return try Row.fetchAll(db, sql: sql, arguments: arguments).map(WishlistItem.init(row:))
    }

    // MARK: - Writing

    /// Adds an item; an item with the same ISBN already listed is returned unchanged. The new
    /// item is marked acquired at once when the library already has it (see `libraryMatch`).
    @discardableResult
    public func addToWishlist(_ input: WishlistInput, now: Date = Date()) throws -> WishlistAddResult {
        let title = input.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw WishlistError.missingTitle }
        return try writer.write { db in
            if let isbn = input.isbn,
               let existing = try Row.fetchOne(db, sql: "SELECT * FROM wishlistItem WHERE isbn = ?", arguments: [isbn.isbn13]) {
                return .alreadyListed(WishlistItem(row: existing))
            }
            func clean(_ text: String?) -> String? {
                let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return trimmed.isEmpty ? nil : trimmed
            }
            var item = WishlistItem(
                id: 0, isbn: input.isbn, title: title, authors: clean(input.authors) ?? "", publisher: clean(input.publisher),
                year: input.year, coverURL: clean(input.coverURL), note: clean(input.note), addedAt: now
            )
            item.id = try Self.insert(db, item: item, acquiredBookID: nil)
            if let bookID = try Self.libraryMatch(db, for: item) {
                try Self.markAcquired(db, itemID: item.id, bookID: bookID, at: now)
                item.acquiredBookID = bookID
                item.acquiredAt = now
            }
            return .added(item)
        }
    }

    @discardableResult
    static func insert(_ db: Database, item: WishlistItem, acquiredBookID: Int?) throws -> Int64 {
        try db.execute(sql: """
            INSERT INTO wishlistItem (isbn, title, authors, publisher, year, coverURL, note, addedAt, acquiredBookId, acquiredAt)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [item.isbn?.isbn13, item.title, item.authors, item.publisher, item.year, item.coverURL,
                             item.note, item.addedAt, acquiredBookID, item.acquiredAt])
        return db.lastInsertedRowID
    }

    public func updateWishlistNote(id: Int64, note: String?) throws {
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        try writer.write { db in
            try db.execute(sql: "UPDATE wishlistItem SET note = ? WHERE id = ?", arguments: [trimmed.isEmpty ? nil : trimmed, id])
        }
    }

    public func deleteWishlistItems(ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        try writer.write { db in
            try db.execute(sql: "DELETE FROM wishlistItem WHERE id IN (\(ids.map { _ in "?" }.joined(separator: ",")))",
                           arguments: StatementArguments(ids))
        }
    }

    /// Marks wanted items whose book is now in the library (after a sync). Returns the items it
    /// marked, so the app can tell the user.
    @discardableResult
    public func updateWishlistAcquisitions(now: Date = Date()) throws -> [WishlistItem] {
        try writer.write { db in
            let wanted = try Row.fetchAll(db, sql: "SELECT * FROM wishlistItem WHERE acquiredAt IS NULL").map(WishlistItem.init(row:))
            var marked: [WishlistItem] = []
            for var item in wanted {
                guard let bookID = try Self.libraryMatch(db, for: item) else { continue }
                try Self.markAcquired(db, itemID: item.id, bookID: bookID, at: now)
                item.acquiredBookID = bookID
                item.acquiredAt = now
                marked.append(item)
            }
            return marked
        }
    }

    static func markAcquired(_ db: Database, itemID: Int64, bookID: Int, at date: Date) throws {
        try db.execute(sql: "UPDATE wishlistItem SET acquiredBookId = ?, acquiredAt = ? WHERE id = ?", arguments: [bookID, date, itemID])
    }

    // MARK: - Matching the library

    /// Library books carrying this ISBN (in either form) as an `isbn` identifier or in calibre's
    /// ISBN column. Identifiers are stored only for books whose detail an editor has opened, so a
    /// miss is not proof the book is absent; see `libraryBooks(title:authors:)`.
    public func libraryBooks(isbn: ISBN) throws -> [Int] {
        try writer.read { db in try Self.libraryBooks(db, isbn: isbn) }
    }

    /// Library books with this title (ignoring case, a leading article and a subtitle) by one of
    /// these authors (surname match; any author when `authors` is empty). Archived books count.
    public func libraryBooks(title: String, authors: String) throws -> [Int] {
        try writer.read { db in try Self.libraryBooks(db, title: title, authors: authors) }
    }

    static func libraryBooks(_ db: Database, isbn: ISBN) throws -> [Int] {
        let forms = isbn.forms
        let marks = forms.map { _ in "?" }.joined(separator: ",")
        let normalised = "upper(replace(replace(%@, '-', ''), ' ', ''))"
        return try Int.fetchAll(db, sql: """
            SELECT DISTINCT id FROM (
                SELECT bookId AS id FROM bookIdentifier WHERE type = 'isbn' AND \(String(format: normalised, "value")) IN (\(marks))
                UNION SELECT id FROM book WHERE \(String(format: normalised, "coalesce(isbn, '')")) IN (\(marks))
            ) ORDER BY id
            """, arguments: StatementArguments(forms + forms))
    }

    static func libraryBooks(_ db: Database, title: String, authors: String) throws -> [Int] {
        let key = TitleKey.make(title)
        guard !key.isEmpty else { return [] }
        // Narrow in SQL by the longest plain-ASCII word (SQLite's LIKE folds ASCII case only),
        // then compare normalised titles here.
        let words: [String] = key.components(separatedBy: " ").filter { $0.allSatisfy(\.isASCII) }
        let probe: String = words.max { $0.count < $1.count } ?? ""
        let rows = try Row.fetchAll(db, sql: "SELECT id, title, authorsDisplay FROM book WHERE title LIKE ? ORDER BY id",
                                    arguments: ["%" + probe + "%"])
        let wantedSurnames = TitleKey.surnames(authors)
        return rows.compactMap { row in
            let id: Int = row["id"]
            guard TitleKey.make(row["title"]) == key else { return nil }
            if wantedSurnames.isEmpty { return id }
            return wantedSurnames.isDisjoint(with: TitleKey.surnames(row["authorsDisplay"])) ? nil : id
        }
    }

    /// The library book that fulfils a wish. An ISBN match always counts. A title-and-author
    /// match counts for an item without an ISBN; for an item with one, it counts only when the
    /// book entered the library after the wish was made (a new arrival whose ISBN the library
    /// does not record), because an older same-title book is likely the other edition the user
    /// was warned about when adding it.
    static func libraryMatch(_ db: Database, for item: WishlistItem) throws -> Int? {
        if let isbn = item.isbn, let id = try libraryBooks(db, isbn: isbn).first { return id }
        let byTitle = try libraryBooks(db, title: item.title, authors: item.authors)
        guard item.isbn != nil, !byTitle.isEmpty else { return byTitle.first }
        let marks = byTitle.map { _ in "?" }.joined(separator: ",")
        return try Int.fetchOne(db, sql: "SELECT id FROM book WHERE id IN (\(marks)) AND dateAdded >= ? ORDER BY id LIMIT 1",
                                arguments: StatementArguments(byTitle) + [item.addedAt])
    }
}

/// Loose title and author keys for matching a wishlist entry to a library book.
enum TitleKey {
    /// Lower-cased, diacritics folded, subtitle (after `:` or `;`) and a leading article dropped,
    /// punctuation removed, spaces collapsed.
    static func make(_ title: String) -> String {
        var text = title.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        // A subtitle follows a colon, or a semicolon in older titles ("Frankenstein; or, The
        // Modern Prometheus").
        if let colon = text.firstIndex(where: { $0 == ":" || $0 == ";" }), colon != text.startIndex { text = String(text[..<colon]) }
        text = String(text.map { $0.isLetter || $0.isNumber ? $0 : " " })
        var words = text.split(separator: " ").map(String.init)
        if words.count > 1, ["the", "a", "an"].contains(words[0]) { words.removeFirst() }
        return words.joined(separator: " ")
    }

    /// The last word of each author's surname ("Bram Stoker & H. G. Wells" → stoker, wells),
    /// handling "Surname, Given" ("Du Bois, W. E. B." → bois, as "W. E. B. Du Bois") and a
    /// generational suffix ("Martin Luther King, Jr." and "Martin Luther King Jr." → king).
    static func surnames(_ authors: String) -> Set<String> {
        let suffixes: Set<String> = ["jr", "sr", "ii", "iii", "iv"]
        func fold(_ word: Substring) -> String {
            word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).filter { $0.isLetter }
        }
        let names = authors.components(separatedBy: CharacterSet(charactersIn: "&;|"))
            .flatMap { $0.components(separatedBy: " and ") }
        return Set(names.compactMap { name in
            var parts = name.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if parts.count > 1, suffixes.contains(fold(Substring(parts[parts.count - 1]))) { parts.removeLast() }
            guard let surnamePart = parts.first else { return nil }
            // "Surname, Given": the surname comes first. Otherwise the last word that is not a suffix.
            let words = surnamePart.split(separator: " ").map(fold).filter { !$0.isEmpty && !suffixes.contains($0) }
            return words.last
        })
    }
}
