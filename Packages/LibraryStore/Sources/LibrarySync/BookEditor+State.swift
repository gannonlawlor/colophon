import CWAClient
import Foundation
import LibraryStore

/// A per-account book flag.
public enum BookFlag: String, Sendable, Hashable {
    case read, archived
}

/// What a set-to-value call did.
public enum FlagChange: Sendable, Equatable {
    /// The server held the other value; it was toggled and now holds the requested one.
    case changed
    /// The server already held the requested value; nothing was sent.
    case alreadySet
}

extension BookEditor {
    /// Sets a book's read or archived flag to `value` for this account.
    ///
    /// CWA 4.0.8 cannot be told a value: its toggle routes flip the state, and its value routes
    /// (`/ajax/editbooks/read_status`, `is_archived`) also toggle on "False". So this reads the
    /// current state first, sends a change only when it differs, and reads it again to verify.
    /// Sent only on a difference, a toggle and a value both end in the requested state, whether
    /// or not a later server fixed the value routes. The toggle routes are used unless the
    /// server lacks them (`capabilities.toggleRoutes == false`). A failed change is never retried
    /// (a retry could flip it back); the re-read decides. The verified row is written through.
    @discardableResult
    public func set(_ flag: BookFlag, to value: Bool, bookID: Int, titleHints: [String]) async throws -> FlagChange {
        guard let current = try await remote.book(id: bookID, titleHints: titleHints) else {
            throw CWAError.rejected("The book is no longer on the server.")
        }
        if current.value(of: flag) == value {
            _ = try? store.upsertBooks([BookInput(current)])
            return .alreadySet
        }
        var sendError: (any Error)?
        do {
            switch (flag, remote.capabilities.toggleRoutes != false) {
            case (.read, true): try await remote.toggleRead(bookID: bookID)
            case (.archived, true): try await remote.toggleArchived(bookID: bookID)
            case (.read, false): try await remote.editBookState(.readStatus, bookID: bookID, value: value)
            case (.archived, false): try await remote.editBookState(.isArchived, bookID: bookID, value: value)
            }
        } catch let error as CWAError {
            switch error {
            case .forbidden, .unauthorized, .rateLimited, .rejected: throw error
            default: sendError = error
            }
        } catch {
            sendError = error
        }
        guard let after = try await remote.book(id: bookID, titleHints: titleHints) else {
            throw CWAError.rejected("The book is no longer on the server.")
        }
        _ = try? store.upsertBooks([BookInput(after)])
        guard after.value(of: flag) == value else {
            if let sendError { throw sendError }
            throw CWAError.rejected("The server did not change the \(flag == .read ? "read" : "archived") state.")
        }
        if sendError != nil {
            logger.notice("Book \(bookID): toggle reported an error but the server holds the requested state")
        }
        return .changed
    }
}

extension RemoteBook {
    func value(of flag: BookFlag) -> Bool {
        switch flag {
        case .read: isRead
        case .archived: isArchived
        }
    }
}

/// Shelf changes, verified against the server and written through to the store.
public struct ShelfEditor: Sendable {
    let remote: any EditingRemote
    let store: LibraryStore

    public init(remote: any EditingRemote, store: LibraryStore) {
        self.remote = remote
        self.store = store
    }

    // MARK: - Membership

    /// Adds a book to a regular shelf. Succeeds when the book is on the shelf afterwards
    /// (including when it already was).
    @discardableResult
    public func add(bookID: Int, toShelf shelf: ShelfSummary) async throws -> ShelfMembershipResult {
        let result = try await remote.addBook(bookID, toShelf: shelf.serverID)
        try await verifyMembership(bookID: bookID, shelf: shelf, expected: true)
        return result
    }

    /// Removes a book from a regular shelf. Succeeds when the book is not on the shelf afterwards.
    @discardableResult
    public func remove(bookID: Int, fromShelf shelf: ShelfSummary) async throws -> ShelfMembershipResult {
        let result = try await remote.removeBook(bookID, fromShelf: shelf.serverID)
        try await verifyMembership(bookID: bookID, shelf: shelf, expected: false)
        return result
    }

    /// Re-reads the shelf and stores its membership. The shelf feed omits archived books, so an
    /// archived book's membership is taken from the server's answer instead.
    private func verifyMembership(bookID: Int, shelf: ShelfSummary, expected: Bool) async throws {
        let entries = try await remote.fetchShelfBooks(RemoteShelf(id: shelf.serverID, kind: .regular, name: shelf.name, isPublic: shelf.isPublic))
        let idsByUUID = try store.bookIDsByUUID()
        var ids = entries.compactMap { $0.bookID ?? idsByUUID[$0.uuid] }
        let archived = (try? store.bookState(id: bookID))?.isArchived ?? false
        if archived {
            ids.removeAll { $0 == bookID }
            if expected { ids.append(bookID) }
        }
        // Archived books the feed left out stay as they were.
        let stored = try store.shelfBookIDs(shelf: shelf.serverID)
        let hiddenArchived = stored.filter { id in id != bookID && !ids.contains(id) && ((try? store.bookState(id: id))?.isArchived ?? false) }
        try store.setShelfBooks(ids + hiddenArchived, shelf: shelf.serverID)
        guard ids.contains(bookID) == expected else {
            throw CWAError.rejected(expected ? "The server did not add the book to “\(shelf.name)”." : "The server did not remove the book from “\(shelf.name)”.")
        }
    }

    // MARK: - Shelves

    /// What this account may set on a new shelf.
    public func formOptions() async throws -> ShelfFormOptions {
        try await remote.shelfFormOptions()
    }

    /// Returns the user's private Favorites shelf, creating it on the server when it does not
    /// exist yet. Checks the server's shelf list once before creating in case another device
    /// created it since the last sync.
    public func ensureFavoritesShelf() async throws -> ShelfSummary {
        if let existing = try store.favoritesShelf() { return existing }
        _ = try await refreshShelves()
        if let existing = try store.favoritesShelf() { return existing }
        _ = try await create(name: FavoritesShelf.defaultName, isPublic: false, koboSync: nil)
        guard let created = try store.favoritesShelf() else {
            throw CWAError.rejected("The server did not create the \(FavoritesShelf.defaultName) shelf.")
        }
        return created
    }

    /// Creates a shelf and returns its server id. Verified by re-reading the shelf list.
    public func create(name: String, isPublic: Bool, koboSync: Bool?) async throws -> Int {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CWAError.rejected("A shelf needs a name.") }
        let id = try await remote.createShelf(ShelfSettings(name: trimmed, isPublic: isPublic, koboSync: koboSync))
        let shelves = try await refreshShelves(newShelf: id)
        guard shelves.contains(where: { $0.kind == .regular && $0.id == id }) else {
            throw CWAError.rejected("The server did not create the shelf.")
        }
        return id
    }

    /// Renames a shelf, keeping its other settings (read from its edit form first).
    public func rename(_ shelf: ShelfSummary, to name: String) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CWAError.rejected("A shelf needs a name.") }
        var settings = try await remote.shelfSettings(shelfID: shelf.serverID)
        settings.name = trimmed
        try await remote.updateShelf(shelf.serverID, settings: settings)
        let shelves = try await refreshShelves()
        guard shelves.contains(where: { $0.kind == .regular && $0.id == shelf.serverID && $0.name == trimmed }) else {
            throw CWAError.rejected("The server did not rename the shelf.")
        }
    }

    /// Deletes a shelf (the books stay in the library).
    public func delete(_ shelf: ShelfSummary) async throws {
        var deleteError: (any Error)?
        do {
            try await remote.deleteShelf(shelf.serverID)
        } catch {
            deleteError = error
        }
        let shelves = try await refreshShelves()
        if shelves.contains(where: { $0.kind == .regular && $0.id == shelf.serverID }) {
            throw deleteError ?? CWAError.rejected("The server did not delete the shelf.")
        }
    }

    /// Re-reads the shelf list and stores it (keeping stored membership; a new shelf starts empty).
    @discardableResult
    private func refreshShelves(newShelf: Int? = nil) async throws -> [RemoteShelf] {
        let shelves = try await remote.fetchShelves()
        try store.replaceShelves(shelves.map { shelf in
            ShelfInput(serverID: shelf.id, kind: ShelfKind(shelf.kind), name: shelf.name, isPublic: shelf.isPublic,
                       icon: shelf.icon, bookIDs: shelf.kind == .regular && shelf.id == newShelf ? [] : nil)
        })
        return shelves
    }
}

extension CustomColumnSchema {
    /// The stored form of an edit-form definition.
    public init(_ definition: CustomColumnDefinition) {
        self.init(key: definition.key, label: definition.label, kind: definition.kind.name,
                  options: definition.kind.options, position: 0)
    }

    /// The definition back, `nil` for a kind this version does not know.
    public var definition: CustomColumnDefinition? {
        CustomColumnDefinition.Kind(name: kind, options: options).map { CustomColumnDefinition(key: key, label: label, kind: $0) }
    }
}
