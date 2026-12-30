import Foundation

extension RemoteBook {
    /// CWA 5's API never tells a book's uuid; only its OPDS feeds do. Until the sync has read those,
    /// a book carries this stand-in: its id and the instant it was added, which no two libraries
    /// share, so `SameServerCheck` can still tell libraries apart. LibraryStore keeps a real uuid it
    /// already has (it knows the same prefix, `BookInput.placeholderUUIDPrefix`).
    public static let placeholderUUIDPrefix = "colophon-book-"

    static func placeholderUUID(bookID: Int, dateAdded: String) -> String {
        "\(placeholderUUIDPrefix)\(bookID)-\(dateAdded.filter(\.isNumber))"
    }

    public static func isPlaceholderUUID(_ uuid: String) -> Bool { uuid.hasPrefix(placeholderUUIDPrefix) }

    /// The book id in a stand-in uuid.
    static func bookID(ofPlaceholderUUID uuid: String) -> Int? {
        guard isPlaceholderUUID(uuid) else { return nil }
        return Int(uuid.dropFirst(placeholderUUIDPrefix.count).prefix { $0 != "-" })
    }
}

/// Reads books from the API's three shapes: the editors' table row, the list item and the book.
struct APIBookParser {
    /// Language names by code, for the table (which has codes only).
    var languageNames: [String: String] = [:]

    /// A book from `GET /api/v1/books/<id>`. Only editors get every custom column's raw value.
    func book(_ detail: JSONObject) throws -> RemoteBook {
        guard let id = detail.int("id") else { throw CWAError.decoding("a book without id") }
        let added = try dateAdded(detail, id: id)
        let title = detail.string("title") ?? ""
        let series = names(detail, "series").first ?? detail.object("series")?.string("name") ?? nonEmpty(detail.string("series"))
        return RemoteBook(
            id: id, uuid: RemoteBook.placeholderUUID(bookID: id, dateAdded: added.text), title: title,
            titleSort: nonEmpty(detail.string("title_sort")) ?? title, authors: names(detail, "authors"),
            authorSort: detail.string("author_sort") ?? "", series: series,
            seriesIndex: series == nil ? nil : detail.double("series_index"),
            tags: names(detail, "tags"), publishers: names(detail, "publishers"), languages: names(detail, "languages"),
            comments: nonEmpty(detail.string("description_html")), hasCover: nonEmpty(detail.string("cover_url")) != nil, isbn: nil,
            dateAdded: added.date, path: "", isArchived: detail.bool("archived") ?? false, isRead: detail.bool("read") ?? false,
            fileCount: detail.objects("formats")?.count ?? 0, customColumns: customColumns(of: detail)
        )
    }

    /// A book from a `GET /api/v1/table` row and what the row lacks: the exact date added, the
    /// account's own state and the number of files, from the list item or the book itself.
    /// `nil` when a language's name is not known (then the book itself has it).
    func book(row: JSONObject, columns: [JSONObject], state: JSONObject) throws -> RemoteBook? {
        guard let id = row.int("id") else { throw CWAError.decoding("a table row without id") }
        let added = try dateAdded(state, id: id)
        let title = row.string("title") ?? ""
        let series = nonEmpty(row.string("series"))
        let codes = row.strings("languages")
        let languages = codes.compactMap { languageNames[$0] }
        guard languages.count == codes.count else { return nil }
        return RemoteBook(
            id: id, uuid: RemoteBook.placeholderUUID(bookID: id, dateAdded: added.text), title: title,
            titleSort: nonEmpty(row.string("sort")) ?? title, authors: row.strings("authors"),
            authorSort: row.string("author_sort") ?? "", series: series, seriesIndex: series == nil ? nil : row.double("series_index"),
            tags: row.strings("tags"), publishers: nonEmpty(row.string("publishers")).map { [$0] } ?? [], languages: languages,
            comments: nonEmpty(row.string("comments")), hasCover: nonEmpty(row.string("cover_url")) != nil, isbn: nil,
            dateAdded: added.date, path: "", isArchived: state.bool("archived") ?? false, isRead: state.bool("read") ?? false,
            fileCount: (state.raw["formats"] as? [Any])?.count ?? 0,
            customColumns: columns.compactMap { column in
                guard let key = column.string("key"), key.hasPrefix("custom_column_"),
                      let value = Self.customValue(row.raw[key], datatype: column.string("datatype")) else { return nil }
                return CustomColumnValue(key: key, label: column.string("label"), value: value)
            }
        )
    }

    func details(_ detail: JSONObject) throws -> RemoteBookDetails {
        guard let id = detail.int("id") else { throw CWAError.decoding("a book without id") }
        let added = try dateAdded(detail, id: id)
        return RemoteBookDetails(
            id: id, uuid: RemoteBook.placeholderUUID(bookID: id, dateAdded: added.text),
            pubdate: detail.string("pubdate").flatMap(CWADateParser.parsePublicationDate),
            rating: detail.int("rating").flatMap { $0 > 0 ? $0 : nil },
            lastModified: detail.string("last_modified").flatMap(CWADateParser.parse),
            formats: (detail.objects("formats") ?? []).compactMap { format in
                format.string("format").map { RemoteFormat(format: $0, size: format.double("size_bytes").map { Int64($0) }, modified: nil) }
            },
            languageCodes: (detail.objects("languages") ?? []).compactMap { $0.string("id") },
            tags: names(detail, "tags"), authors: names(detail, "authors"), dateAdded: added.date
        )
    }

    /// What the edit page of the other servers shows, built from the book.
    func editForm(_ detail: JSONObject, comments: String?) throws -> BookEditForm {
        guard let columns = detail.objects("editable_columns") else { throw CWAError.forbidden } // editors only
        let book = try book(detail)
        let identifiers = (detail.objects("identifiers") ?? []).compactMap { item -> BookIdentifier? in
            guard let type = item.string("type"), let value = item.string("val") else { return nil }
            return BookIdentifier(type: type, value: value)
        }
        var fields = [
            FormField("title", book.title), FormField("authors", book.authors.joined(separator: " & ")),
            FormField("comments", comments ?? ""), FormField("tags", book.tags.joined(separator: ", ")),
            FormField("series", book.series ?? ""), FormField("series_index", detail.double("series_index").map(SeriesIndexValue.text) ?? "1"),
            FormField("rating", RatingValue.stars(detail.int("rating"))), FormField("cover_url", ""),
            FormField("pubdate", detail.string("pubdate") ?? ""), FormField("publisher", book.publishers.joined(separator: ", ")),
            FormField("languages", book.languages.joined(separator: ", ")),
        ]
        for identifier in identifiers {
            fields.append(FormField("identifier-type-\(identifier.type)", identifier.type))
            fields.append(FormField("identifier-val-\(identifier.type)", identifier.value))
        }
        var form = BookEditForm(bookID: book.id, fields: fields, identifiers: identifiers, customColumns: columns.compactMap(Self.definition))
        form.rewritesEveryField = false
        return form
    }

    static func definition(_ column: JSONObject) -> CustomColumnDefinition? {
        guard let key = column.string("key") else { return nil }
        let kind: CustomColumnDefinition.Kind
        switch column.string("datatype") {
        case "enumeration": kind = .enumeration(options: column.strings("enum_values"))
        case "int": kind = .integer
        case "float": kind = .decimal
        case "bool": kind = .bool
        case "rating": kind = .rating
        case "datetime": kind = .date
        case "comments": kind = .comments
        case "text": kind = .text
        default: return nil // series and composite columns cannot be edited
        }
        return CustomColumnDefinition(key: key, label: column.string("label") ?? key, kind: kind)
    }

    /// A custom value the way listings write it (`CustomColumnRules`): `True`, `4.99`, `a,b`.
    static func customValue(_ value: Any?, datatype: String?) -> String? {
        switch value {
        case let list as [Any]:
            let items = list.compactMap { $0 as? String }
            return items.isEmpty ? nil : items.joined(separator: ",")
        case let text as String:
            return text.isEmpty ? nil : text
        case let number as NSNumber:
            return datatype == "bool" ? (number.boolValue ? "True" : "False") : number.stringValue
        default:
            return nil
        }
    }

    private func customColumns(of detail: JSONObject) -> [CustomColumnValue] {
        if let editable = detail.objects("editable_columns") {
            return editable.compactMap { column in
                guard let key = column.string("key"),
                      let value = Self.customValue(column.raw["value"], datatype: column.string("datatype")) else { return nil }
                return CustomColumnValue(key: key, label: column.string("label"), value: value)
            }
        }
        return (detail.objects("custom_columns") ?? []).compactMap { column in
            guard let id = column.int("id") else { return nil }
            let datatype = column.string("datatype")
            let values = (column.objects("values") ?? []).compactMap { item in
                Self.customValue(item.raw["value"], datatype: datatype) ?? nonEmpty(item.string("value_html"))
            }
            guard !values.isEmpty else { return nil }
            return CustomColumnValue(key: "custom_column_\(id)", label: column.string("name"), value: values.joined(separator: ","))
        }
    }

    /// The exact date (it makes the stand-in uuid) and, to the second like the other servers, the date.
    private func dateAdded(_ object: JSONObject, id: Int) throws -> (text: String, date: Date) {
        guard let text = object.string("date_added"), let date = CWADateParser.parse(text) else {
            throw CWAError.decoding("book \(id) without a date added")
        }
        return (text, Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down)))
    }

    private func names(_ object: JSONObject, _ key: String) -> [String] {
        (object.objects(key) ?? []).compactMap { $0.string("name") }
    }

    private func nonEmpty(_ text: String?) -> String? { text.flatMap { $0.isEmpty ? nil : $0 } }
}

extension CWAClient {
    // MARK: - Listing

    /// The listing. Editors have it in bulk from the metadata table, archived books included.
    /// Other accounts have no such route: their books come from the plain list, archived ones last,
    /// and each book's tags, description and columns from the book itself.
    func apiListBooks(offset: Int, limit: Int, search: String?) async throws -> BookListPage {
        let account = try await apiAccount()
        if Self.apiPermissions(account).canEdit {
            return try await apiTablePage(offset: offset, limit: limit, search: search)
        }
        if let search {
            // Only `book(id:titleHints:)` searches, and it reads the book itself here.
            let everything = try await apiPlainPage(offset: 0, limit: .max)
            let found = everything.books.filter { $0.title.localizedCaseInsensitiveContains(search) }
            return BookListPage(total: found.count, totalNotFiltered: everything.total, books: Array(found.dropFirst(offset).prefix(limit)))
        }
        return try await apiPlainPage(offset: offset, limit: limit)
    }

    private func apiTablePage(offset: Int, limit: Int, search: String?) async throws -> BookListPage {
        var query = [("sort", "timestamp"), ("order", "desc")]
        if let search { query.append(("q", search)) }
        let perPage = limit < Self.apiPageSize && offset % limit == 0 ? limit : Self.apiPageSize
        var rows: [JSONObject] = []
        var columns: [JSONObject] = []
        var total = 0
        var unfiltered = 0
        var number = offset / perPage + 1
        repeat {
            let answer = try await apiGet("/table", query: query + [("page", String(number)), ("per_page", String(perPage))])
            let items = try Self.apiItems(answer, "/table")
            guard let count = answer.int("total") else { throw CWAError.unsupportedServer("/table has no total") }
            total = count
            unfiltered = answer.int("total_unfiltered") ?? count
            columns = answer.objects("columns") ?? []
            rows += items.dropFirst(max(0, offset - (number - 1) * perPage))
            if items.count < perPage { break }
            number += 1
        } while rows.count < limit && (number - 1) * perPage < total
        rows = Array(rows.prefix(limit))
        guard !rows.isEmpty else { return BookListPage(total: total, totalNotFiltered: unfiltered, books: []) }

        let states = try await apiStates(of: rows.compactMap { $0.int("id") }, upTo: search == nil ? offset + rows.count : nil)
        let parser = APIBookParser(languageNames: try await apiLanguageNames())
        var books: [RemoteBook] = []
        for row in rows {
            guard let id = row.int("id") else { throw CWAError.decoding("a table row without id") }
            if let state = states[id], let book = try parser.book(row: row, columns: columns, state: state) {
                books.append(book)
            } else if let detail = try await apiBook(id) {
                var book = try parser.book(detail)
                book.comments = row.string("comments").flatMap { $0.isEmpty ? nil : $0 }
                books.append(book)
            } // else deleted since the table was read: the count then says the page is incomplete
        }
        return BookListPage(total: total, totalNotFiltered: unfiltered, books: books)
    }

    /// The list items (date added, read, archived, files) of the given books, by id. The plain list
    /// leaves archived books out, so a book stands there where it stands in the table or earlier:
    /// start with the page that holds the last book and walk back. Books not found are left out.
    private func apiStates(of ids: [Int], upTo end: Int?) async throws -> [Int: JSONObject] {
        guard let end else { return [:] }
        var wanted = Set(ids)
        var states: [Int: JSONObject] = [:]
        for item in try await apiAllItems("/lists/archived") {
            if let id = item.int("id"), wanted.remove(id) != nil { states[id] = item }
        }
        var number = (end - 1) / Self.apiPageSize + 1
        var found = false
        while !wanted.isEmpty, number >= 1 {
            let answer = try await apiGet("/books", query: [("sort", "new"), ("page", String(number)), ("per_page", String(Self.apiPageSize))])
            let before = wanted.count
            for item in try Self.apiItems(answer, "/books") {
                if let id = item.int("id"), wanted.remove(id) != nil { states[id] = item }
            }
            if wanted.count == before, found { break }
            found = found || wanted.count < before
            number -= 1
        }
        return states
    }

    /// The listing of an account without the edit role.
    private func apiPlainPage(offset: Int, limit: Int) async throws -> BookListPage {
        let archived = try await apiAllItems("/lists/archived")
        var found: [JSONObject] = []
        var visible = 0
        var number = offset / Self.apiPageSize + 1
        while true {
            let answer = try await apiGet("/books", query: [("sort", "new"), ("page", String(number)), ("per_page", String(Self.apiPageSize))])
            guard let total = answer.int("total") else { throw CWAError.unsupportedServer("/books has no total") }
            visible = total
            let items = try Self.apiItems(answer, "/books")
            found += items.dropFirst(max(0, offset - (number - 1) * Self.apiPageSize))
            if items.count < Self.apiPageSize || found.count >= limit { break }
            number += 1
        }
        if found.count < limit { found += archived.dropFirst(max(0, offset - visible)) }
        let books = try await apiBooks(Array(found.prefix(limit)))
        let total = visible + archived.count
        return BookListPage(total: total, totalNotFiltered: total, books: books)
    }

    /// The books themselves, a few at a time, in order. A book deleted meanwhile is left out.
    /// One read before and not modified since is not read again.
    private func apiBooks(_ items: [JSONObject]) async throws -> [RemoteBook] {
        let cache = session.apiBooks
        var found: [Int: RemoteBook] = [:]
        var missing: [(index: Int, id: Int, lastModified: String?)] = []
        for (index, item) in items.enumerated() {
            guard let id = item.int("id") else { throw CWAError.decoding("/books: a book without id") }
            if var book = cache.book(id, lastModified: item.string("last_modified")) {
                book.isRead = item.bool("read") ?? false // the account's own, not a change of the book
                book.isArchived = item.bool("archived") ?? false
                found[index] = book
            } else {
                missing.append((index, id, item.string("last_modified")))
            }
        }
        for start in stride(from: 0, to: missing.count, by: 4) {
            try await withThrowingTaskGroup(of: (Int, RemoteBook?).self) { group in
                for (index, id, lastModified) in missing[start..<min(start + 4, missing.count)] {
                    group.addTask {
                        guard let detail = try await self.apiBook(id) else { return (index, nil) }
                        let book = try APIBookParser().book(detail)
                        cache.note(book, lastModified: lastModified)
                        return (index, book)
                    }
                }
                for try await (index, book) in group { found[index] = book }
            }
        }
        return items.indices.compactMap { found[$0] }
    }

    // MARK: - One book

    /// `GET /api/v1/books/<id>`; `nil` when the server does not show the book.
    func apiBook(_ id: Int) async throws -> JSONObject? {
        do {
            return try await apiGet("/books/\(id)")
        } catch CWAError.server(status: 404, message: _) {
            return nil
        }
    }

    /// The description as it is stored. The book itself has a sanitised copy; the table, which only
    /// editors may read, has the text the listing and the editor compare with.
    private func apiStoredComments(of detail: JSONObject) async throws -> String? {
        let shown = detail.string("description_html").flatMap { $0.isEmpty ? nil : $0 }
        guard shown != nil, detail.raw["editable_columns"] != nil, let id = detail.int("id") else { return shown }
        let answer = try await apiGet("/table", query: [
            ("q", detail.string("title") ?? ""), ("sort", "id"), ("order", "asc"), ("per_page", String(Self.apiPageSize)),
        ])
        guard let row = try Self.apiItems(answer, "/table").first(where: { $0.int("id") == id }) else { return shown }
        return row.string("comments").flatMap { $0.isEmpty ? nil : $0 }
    }

    func apiListedBook(_ id: Int) async throws -> RemoteBook? {
        guard let detail = try await apiBook(id) else { return nil }
        var book = try APIBookParser().book(detail)
        book.comments = try await apiStoredComments(of: detail)
        return book
    }

    func apiDetails(_ id: Int) async throws -> RemoteBookDetails? {
        try await apiBook(id).map { try APIBookParser().details($0) }
    }

    func apiEditForm(_ id: Int) async throws -> BookEditForm {
        guard let detail = try await apiBook(id) else { throw CWAError.server(status: 404, message: "The book is no longer on the server.") }
        return try APIBookParser().editForm(detail, comments: try await apiStoredComments(of: detail))
    }

    func apiSnapshot(_ id: Int, includeForm: Bool) async throws -> BookSnapshot {
        guard let detail = try await apiBook(id) else { throw CWAError.rejected("The book is no longer on the server.") }
        let parser = APIBookParser()
        var listing = try parser.book(detail)
        listing.comments = try await apiStoredComments(of: detail)
        return BookSnapshot(listing: listing, details: try parser.details(detail),
                            form: includeForm ? try parser.editForm(detail, comments: listing.comments) : nil)
    }

    /// The real uuid of a book that carries a stand-in, from the newest books in the OPDS feed
    /// (the sync stores the others'). `nil` without HTTP Basic, or for a book not found there.
    func apiUUID(ofPlaceholder uuid: String) async throws -> String? {
        guard let id = RemoteBook.bookID(ofPlaceholderUUID: uuid), supportsFeeds else { return nil }
        if let known = session.apiBooks.uuid(ofBook: id) { return known }
        var offset = 0
        for _ in 0..<5 {
            let page = try await opdsBooks(offset: offset)
            for book in page.books {
                if let bookID = book.bookID { session.apiBooks.note(uuid: book.uuid, ofBook: bookID) }
            }
            if let known = session.apiBooks.uuid(ofBook: id) { return known }
            guard page.hasNextLink, page.entryCount > 0 else { return nil }
            offset += page.entryCount
        }
        return nil
    }
}
