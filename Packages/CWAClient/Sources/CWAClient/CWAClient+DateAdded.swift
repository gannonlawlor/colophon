import Foundation

/// The date a book was added, on Calibre-Web-NextGen.
///
/// CWA's `/ajax/listbooks` gives it as `atom_timestamp`. NextGen fills that field with the last
/// modification (docs/API_NOTES.md §16), which would move every edited book to the top of
/// "Recently Added". Its JSON API has the real date (`date_added`), in the same newest-first order.
extension CWAClient {
    /// `page` with every book's real date added.
    func withDatesAdded(_ page: BookListPage, offset: Int, limit: Int) async throws -> BookListPage {
        guard !page.books.isEmpty else { return page }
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

    /// One book with its real date added.
    func withDateAdded(_ book: RemoteBook) async throws -> RemoteBook {
        guard let date = try await dateAdded(bookID: book.id) else { return book }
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
