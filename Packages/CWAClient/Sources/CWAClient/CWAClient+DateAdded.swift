import Foundation

/// The date a book was added, on Calibre-Web-NextGen and Calibre-Web.
///
/// CWA's `/ajax/listbooks` gives it as `atom_timestamp`. NextGen fills that field with the last
/// modification (docs/API_NOTES.md §16), which would move every edited book to the top of
/// "Recently Added". Its JSON API has the real date (`date_added`), in the same newest-first order.
/// Calibre-Web fills the field the same way (§17) and has the real date only book by book.
extension CWAClient {
    /// `page` with every book's real date added.
    func withDatesAdded(_ page: BookListPage, offset: Int, limit: Int) async throws -> BookListPage {
        guard !page.books.isEmpty else { return page }
        if session.capabilityBox.product == .calibreWeb { return try await withDatesAddedInOrder(page) }
        var dates: [Int: Date] = [:]
        do {
            // The API leaves archived books out, so a book stands there at the same place as in the
            // listing or earlier: start with the page that holds the last book and walk back.
            var wanted = Set(page.books.lazy.filter { !$0.isArchived }.map(\.id))
            var number = (offset + page.books.count - 1) / limit + 1
            while !wanted.isEmpty, number >= 1 {
                let found = try await datesAdded(page: number, perPage: limit).filter { wanted.contains($0.key) }
                // Past the first book of this page: the rest is not in the API's list.
                if found.isEmpty, !dates.isEmpty { break }
                dates.merge(found) { $1 }
                wanted.subtract(found.keys)
                number -= 1
            }
            var archived = Set(page.books.lazy.filter(\.isArchived).map(\.id))
            number = 1
            while !archived.isEmpty {
                let all = try await datesAdded(page: number, perPage: limit, filter: "archived")
                if all.isEmpty { break }
                dates.merge(all) { $1 }
                archived.subtract(all.keys)
                if all.count < limit { break }
                number += 1
            }
            for book in page.books where dates[book.id] == nil {
                dates[book.id] = try await dateAdded(bookID: book.id)
            }
        } catch CWAError.server(let status, _) where status == 404 {
            return page // a NextGen without this API
        }
        var result = page
        for index in result.books.indices {
            if let date = dates[result.books[index].id] { result.books[index].dateAdded = date }
        }
        result.dateAddedIsLastModified = false
        return result
    }

    /// Calibre-Web: dates that keep the server's order, without a request for every book.
    ///
    /// The listing is ordered by date added, newest first, and a book is never modified before it
    /// was added. So a book was added no later than the earliest modification among the books
    /// listed up to and including it. For a book that was not edited since, that is its date;
    /// for an edited one it is the date of a newer neighbour. The first book of the page is looked up,
    /// so that an edit there does not reach the rest and the pages join in order.
    private func withDatesAddedInOrder(_ page: BookListPage) async throws -> BookListPage {
        var result = page
        var latest = try await calibreWebDateAdded(uuid: page.books[0].uuid) ?? page.books[0].dateAdded
        for index in result.books.indices {
            latest = min(latest, result.books[index].dateAdded)
            result.books[index].dateAdded = latest
        }
        result.dateAddedIsLastModified = false
        return result
    }

    /// The real date, to the second as in the listing; `nil` when the details route does not
    /// serve this account (a profile without a password).
    private func calibreWebDateAdded(uuid: String) async throws -> Date? {
        do {
            return try await bookDetails(uuid: uuid)?.dateAdded.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded(.down)) }
        } catch CWAError.unauthorized, CWAError.forbidden {
            return nil
        } catch CWAError.server(status: 404, message: _) {
            return nil
        }
    }

    /// One book with its real date added.
    func withDateAdded(_ book: RemoteBook) async throws -> RemoteBook {
        let date = session.capabilityBox.product == .calibreWeb
            ? try await calibreWebDateAdded(uuid: book.uuid) : try await dateAdded(bookID: book.id)
        guard let date else { return book }
        var result = book
        result.dateAdded = date
        return result
    }

    /// `nil` when the API does not show the book.
    private func dateAdded(bookID: Int) async throws -> Date? {
        do {
            let response = try await session.send(HTTPRequest(path: "/api/v1/books/\(bookID)", expects: .json))
            return try JSONObject.decode(response.body, context: "NextGen book").string("date_added").flatMap(CWADateParser.parse)
        } catch CWAError.server(let status, _) where status == 404 {
            return nil
        }
    }

    private func datesAdded(page: Int, perPage: Int, filter: String? = nil) async throws -> [Int: Date] {
        var query = [
            URLQueryItem(name: "sort", value: "new"),
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "per_page", value: String(perPage)),
        ]
        if let filter { query.append(URLQueryItem(name: "filter", value: filter)) }
        let response = try await session.send(HTTPRequest(path: "/api/v1/books", query: query, expects: .json))
        guard let items = try JSONObject.decode(response.body, context: "NextGen books").objects("items") else {
            throw CWAError.unsupportedServer("/api/v1/books has no items")
        }
        return items.reduce(into: [:]) { result, item in
            guard let id = item.int("id"), let date = item.string("date_added").flatMap(CWADateParser.parse) else { return }
            result[id] = date
        }
    }
}
