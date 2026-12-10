import CWAClient
import Foundation

/// The server calls the editing pipeline needs. `CWAClient` conforms; tests substitute a fake
/// server that behaves like CWA (including its quirks).
public protocol EditingRemote: Sendable {
    /// Listing row, details and (optionally) edit form of one book.
    func snapshot(bookID: Int, titleHints: [String], includeForm: Bool) async throws -> BookSnapshot
    /// One listing row (current read/archived state for this account).
    func book(id: Int, titleHints: [String]) async throws -> RemoteBook?
    func editField(_ field: BookField, bookID: Int, value: String, recomputeSort: Bool) async throws -> FieldEditResult
    func editCustomColumn(key: String, bookID: Int, value: String) async throws -> FieldEditResult
    func submitEditForm(_ submission: EditFormSubmission) async throws -> EditFormResponse
    func toggleRead(bookID: Int) async throws
    func toggleArchived(bookID: Int) async throws
    /// `/ajax/editbooks/read_status` / `is_archived` with a value, for a server without the
    /// toggle routes. Toggles on CWA 4.0.8; send only a value that differs from the current state.
    func editBookState(_ field: BookStateField, bookID: Int, value: Bool) async throws
    /// What the server offers (`ServerCapabilities.unknown` keeps the behaviour verified on 4.0.8).
    var capabilities: ServerCapabilities { get }

    func addBook(_ bookID: Int, toShelf shelfID: Int) async throws -> ShelfMembershipResult
    func removeBook(_ bookID: Int, fromShelf shelfID: Int) async throws -> ShelfMembershipResult
    func shelfFormOptions() async throws -> ShelfFormOptions
    func shelfSettings(shelfID: Int) async throws -> ShelfSettings
    func createShelf(_ settings: ShelfSettings) async throws -> Int
    func updateShelf(_ shelfID: Int, settings: ShelfSettings) async throws
    func deleteShelf(_ shelfID: Int) async throws
    func fetchShelves() async throws -> [RemoteShelf]
    func fetchShelfBooks(_ shelf: RemoteShelf) async throws -> [OPDSBookEntry]
    /// Language names in the account's locale containing `query` (at most five). A languages
    /// write accepts only such names: CWA commits the names it knows and drops the rest, and
    /// clears the languages when it knows none (API_NOTES §15).
    func languageNames(matching query: String) async throws -> [String]
}

extension CWAClient: EditingRemote {}
