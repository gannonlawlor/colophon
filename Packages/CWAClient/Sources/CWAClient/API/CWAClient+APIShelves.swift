import Foundation

extension CWAClient {
    /// Regular shelves, then magic shelves (the ones the account has not hidden).
    func apiShelves() async throws -> [RemoteShelf] {
        async let regularAnswer = session.send(try Self.apiRequest(.get, "/shelves"))
        async let magicAnswer = session.send(try Self.apiRequest(.get, "/magic-shelves"))
        func shelves(_ response: HTTPResponse, _ path: String, _ kind: RemoteShelf.Kind) throws -> [RemoteShelf] {
            // Every item must be read: the sync replaces the local shelves with this list.
            try Self.apiItems(try JSONObject.decode(response.body, context: path), path).map { item in
                guard let id = item.int("id"), let name = item.string("name") else { throw CWAError.decoding("\(path): a shelf without id or name") }
                // An icon is an emoji, or the name of one of the web app's line drawings.
                let icon = item.string("icon").flatMap { text in
                    text.unicodeScalars.first.map { !$0.isASCII } == true ? text : nil
                }
                return RemoteShelf(id: id, kind: kind, name: name, isPublic: kind == .regular && item.bool("is_public") ?? false, icon: icon)
            }
        }
        return try shelves(try await regularAnswer, "/shelves", .regular) + shelves(try await magicAnswer, "/magic-shelves", .magic)
    }

    /// Every visible book on a shelf, in shelf order.
    func apiShelfBooks(_ shelf: RemoteShelf) async throws -> [OPDSBookEntry] {
        var entries: [OPDSBookEntry] = []
        var page = 1
        while true {
            let answer: JSONObject
            let path = shelf.kind == .regular ? "/shelves/\(shelf.id)" : "/magic-shelves/\(shelf.id)/books"
            let query = [("page", String(page)), ("per_page", String(Self.apiPageSize)), ("sort", shelf.kind == .regular ? "stored" : "new")]
            answer = try await apiGet(path, query: query)
            let list = answer.object("books") ?? answer
            let items = try Self.apiItems(list, path)
            guard let total = list.int("total") else { throw CWAError.unsupportedServer("\(path) has no total") }
            entries += try items.map { item in
                guard let id = item.int("id") else { throw CWAError.decoding("\(path): a book without id") }
                var entry = OPDSBookEntry(bookID: id)
                entry.title = item.string("title") ?? ""
                if let added = item.string("date_added") { entry.uuid = RemoteBook.placeholderUUID(bookID: id, dateAdded: added) }
                return entry
            }
            if items.isEmpty || entries.count >= total { break }
            page += 1
        }
        var seen = Set<Int>()
        return entries.filter { $0.bookID.map { seen.insert($0).inserted } ?? false }
    }

    func apiAddBook(_ bookID: Int, toShelf shelfID: Int) async throws -> ShelfMembershipResult {
        let answer = try await api(try Self.apiRequest(.post, "/shelves/\(shelfID)/books", json: ["book_ids": [bookID]]))
        switch answer.objects("results")?.first?.string("status") {
        case "added": return .changed
        case "already_present": return .alreadyInState
        case "not_found": throw CWAError.rejected("The book is no longer on the server.")
        case let other: throw CWAError.unsupportedServer("adding to a shelf answered \(other ?? "nothing")")
        }
    }

    func apiRemoveBook(_ bookID: Int, fromShelf shelfID: Int) async throws -> ShelfMembershipResult {
        do {
            _ = try await api(try Self.apiRequest(.delete, "/shelves/\(shelfID)/books/\(bookID)"))
            return .changed
        } catch CWAError.server(status: 404, message: let message) {
            // The same status for "not on the shelf" and "no such shelf".
            guard try await apiShelfItem(shelfID) != nil else { throw CWAError.rejected(message ?? "The shelf is no longer on the server.") }
            return .alreadyInState
        }
    }

    private func apiShelfItem(_ shelfID: Int) async throws -> JSONObject? {
        try Self.apiItems(try await apiGet("/shelves"), "/shelves").first { $0.int("id") == shelfID }
    }

    func apiShelfFormOptions() async throws -> ShelfFormOptions {
        let account = try await apiAccount()
        let selectedShelves = try await apiKoboMode(account) == .selectedShelves
        return ShelfFormOptions(canEditPublicShelves: account.object("role")?.bool("edit_shelfs") ?? false, offersKoboSync: selectedShelves)
    }

    func apiShelfSettings(shelfID: Int) async throws -> ShelfSettings {
        guard let shelf = try await apiShelfItem(shelfID) else { throw CWAError.forbidden }
        let options = try await apiShelfFormOptions()
        let isPublic = shelf.bool("is_public") ?? false
        guard shelf.bool("is_owner") == true && !isPublic || isPublic && options.canEditPublicShelves else { throw CWAError.forbidden }
        return ShelfSettings(name: shelf.string("name") ?? "", isPublic: isPublic,
                             koboSync: options.offersKoboSync ? shelf.bool("kobo_sync") ?? false : nil,
                             offersPublic: options.canEditPublicShelves)
    }

    private static func apiShelf(_ settings: ShelfSettings) -> [String: Any] {
        var body: [String: Any] = ["name": settings.name, "is_public": settings.isPublic]
        if let kobo = settings.koboSync { body["kobo_sync"] = kobo }
        return body
    }

    func apiCreateShelf(_ settings: ShelfSettings) async throws -> Int {
        try await apiSaveShelf(try Self.apiRequest(.post, "/shelves", json: Self.apiShelf(settings)))
    }

    func apiUpdateShelf(_ shelfID: Int, settings: ShelfSettings) async throws {
        _ = try await apiSaveShelf(try Self.apiRequest(.patch, "/shelves/\(shelfID)", json: Self.apiShelf(settings)))
    }

    private func apiSaveShelf(_ request: HTTPRequest) async throws -> Int {
        do {
            guard let id = try await api(request).int("id") else { throw CWAError.unsupportedServer("a saved shelf without id") }
            return id
        } catch CWAError.server(status: 409, message: let message) {
            throw CWAError.rejected(message ?? "A shelf with this name exists.")
        }
    }

    func apiDeleteShelf(_ shelfID: Int) async throws {
        do {
            _ = try await api(try Self.apiRequest(.delete, "/shelves/\(shelfID)"))
        } catch CWAError.server(status: 404, message: _) {
            throw CWAError.forbidden // as the other servers answer for a shelf that is not there
        }
    }
}
