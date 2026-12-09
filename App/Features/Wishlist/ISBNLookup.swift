import CWAClient
import Foundation
import LibraryStore
import Observation

/// What the ISBN screen needs: the local library and wishlist, and a provider lookup through
/// the server. Closures so the model is tested without either.
struct ISBNLookupService: Sendable {
    /// Library books with this ISBN.
    var libraryMatches: @Sendable (ISBN) throws -> [BookListItem]
    /// Library books with this title by one of these authors.
    var titleMatches: @Sendable (_ title: String, _ authors: String) throws -> [BookListItem]
    var wishlistItem: @Sendable (ISBN) throws -> WishlistItem?
    /// Provider records for the ISBN (may be empty).
    var lookup: @Sendable (ISBN) async throws -> [ProviderRecord]
    var add: @Sendable (WishlistInput) throws -> WishlistAddResult

    /// `fetch` is `nil` when signed out; the lookup then fails and the user can type the title.
    static func live(store: LibraryStore, fetch: MetadataFetchService?, providers: MetadataProviderPreferences? = nil) -> ISBNLookupService {
        ISBNLookupService(
            libraryMatches: { isbn in try store.books(ids: store.libraryBooks(isbn: isbn)) },
            titleMatches: { title, authors in try store.books(ids: store.libraryBooks(title: title, authors: authors)) },
            wishlistItem: { isbn in try store.wishlistItem(isbn: isbn) },
            lookup: { isbn in
                guard let fetch else { throw CWAError.rejected("Sign in to look books up.") }
                return try await searchProviders(isbn: isbn, fetch: fetch, choice: providers?.choice ?? ProviderChoice())
            },
            add: { input in try store.addToWishlist(input) }
        )
    }

    /// Asks every provider the account has switched on (and the user has not skipped for Fetch
    /// Metadata), at once; stops as soon as one answers with a record carrying this ISBN. Fails
    /// only when every provider failed.
    static func searchProviders(isbn: ISBN, fetch: MetadataFetchService, choice: ProviderChoice = ProviderChoice()) async throws -> [ProviderRecord] {
        let switchedOn = try await fetch.providers().filter { $0.isActive && $0.isGloballyEnabled }
        guard !switchedOn.isEmpty else { throw CWAError.rejected("No metadata providers are switched on for this account.") }
        let providers = choice.asked(switchedOn)
        guard !providers.isEmpty else {
            throw CWAError.rejected("Every metadata provider is switched off in Colophon (Settings, Metadata Providers).")
        }
        if choice.hasOrder {
            var records: [ProviderRecord] = []
            var firstError: (any Error)?
            var answered = false
            for provider in providers {
                try Task.checkCancellation()
                do {
                    let found = try await fetch.search(isbn.isbn13, provider.id)
                    answered = true
                    records += found
                    if found.contains(where: { ISBNLookupModel.carries($0, isbn) }) { break }
                } catch {
                    if firstError == nil { firstError = error }
                }
            }
            if !answered, let firstError { throw firstError }
            return records
        }
        return try await withThrowingTaskGroup(of: Result<[ProviderRecord], any Error>.self) { group in
            for provider in providers {
                group.addTask {
                    do { return .success(try await fetch.search(isbn.isbn13, provider.id)) } catch { return .failure(error) }
                }
            }
            var records: [ProviderRecord] = []
            var firstError: (any Error)?
            var answered = 0
            for try await result in group {
                switch result {
                case .success(let found):
                    answered += 1
                    records += found
                    if found.contains(where: { ISBNLookupModel.carries($0, isbn) }) {
                        group.cancelAll()
                        return records
                    }
                case .failure(let error):
                    if firstError == nil { firstError = error }
                }
            }
            if answered == 0, let firstError { throw firstError }
            return records
        }
    }
}

/// One ISBN from a scan or typed in: is it in the library, is it on the wishlist, what do the
/// providers know about it; then add it to the wishlist (with editable title and author).
@MainActor
@Observable
final class ISBNLookupModel {
    private let service: ISBNLookupService

    /// What the user typed (manual entry).
    var entry = ""
    private(set) var entryProblem: String?
    private(set) var isbn: ISBN?

    private(set) var libraryBooks: [BookListItem] = []
    /// "Find in …" actions (Shelfmark) only for a book the library does not have.
    var offersFinders: Bool { libraryBooks.isEmpty }
    private(set) var existing: WishlistItem?
    private(set) var isSearching = false
    private(set) var lookupError: String?
    private(set) var candidates: [ProviderRecord] = []
    private(set) var selectedID: ProviderRecord.ID?
    /// Library books with the chosen record's title (the ISBN did not match, but an edition may).
    private(set) var possibleMatches: [BookListItem] = []
    private(set) var added: WishlistAddResult?
    private(set) var addError: String?

    var title = ""
    var authors = ""
    var note = ""

    private var publisher: String?
    private var year: Int?
    private var coverURL: String?
    private var lookupTask: Task<Void, Never>?

    init(service: ISBNLookupService) {
        self.service = service
    }

    var selected: ProviderRecord? { candidates.first { $0.id == selectedID } }
    var canAdd: Bool {
        isbn != nil && existing == nil && added == nil && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Input

    /// Validates the typed text and starts.
    func submitEntry() {
        do {
            let isbn = try ISBN(entry)
            entryProblem = nil
            start(isbn)
        } catch {
            entryProblem = error.description
        }
    }

    /// A barcode payload from the camera (or the simulated scan). Non-ISBN barcodes are ignored
    /// with a message; returns whether it was accepted.
    @discardableResult
    func scanned(_ payload: String) -> Bool {
        do {
            let isbn = try ISBN(payload)
            entryProblem = nil
            start(isbn)
            return true
        } catch {
            entryProblem = error.description
            return false
        }
    }

    /// Back to the scanner.
    func reset() {
        lookupTask?.cancel()
        lookupTask = nil
        entry = ""
        entryProblem = nil
        isbn = nil
        libraryBooks = []
        existing = nil
        isSearching = false
        lookupError = nil
        candidates = []
        selectedID = nil
        possibleMatches = []
        added = nil
        addError = nil
        title = ""
        authors = ""
        note = ""
        publisher = nil
        year = nil
        coverURL = nil
    }

    func start(_ isbn: ISBN) {
        reset()
        self.isbn = isbn
        entry = isbn.isbn13
        libraryBooks = (try? service.libraryMatches(isbn)) ?? []
        existing = try? service.wishlistItem(isbn)
        if let existing {
            title = existing.title
            authors = existing.authors
        }
        // In the library already: nothing to look up (the user can still ask).
        if libraryBooks.isEmpty && existing == nil { lookUp() }
    }

    func lookUp() {
        guard let isbn else { return }
        lookupTask?.cancel()
        isSearching = true
        lookupError = nil
        lookupTask = Task {
            do {
                let records = try await service.lookup(isbn)
                guard !Task.isCancelled else { return }
                candidates = Self.rank(records, for: isbn)
                if let best = candidates.first { choose(best) }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                lookupError = AppModel.message(for: error)
            }
            isSearching = false
        }
    }

    func cancelLookup() {
        lookupTask?.cancel()
        lookupTask = nil
        isSearching = false
    }

    func choose(_ record: ProviderRecord) {
        selectedID = record.id
        title = record.title
        authors = record.authors.joined(separator: " & ")
        publisher = record.publisher
        year = Self.year(record.publishedDate)
        coverURL = record.coverURL
        possibleMatches = libraryBooks.isEmpty ? ((try? service.titleMatches(record.title, authors)) ?? []) : []
    }

    func addToWishlist() {
        guard canAdd else { return }
        do {
            let input = WishlistInput(isbn: isbn, title: title, authors: authors, publisher: publisher, year: year,
                                      coverURL: coverURL, note: note)
            let result = try service.add(input)
            added = result
            if case .alreadyListed(let item) = result { existing = item }
            addError = nil
        } catch {
            addError = "\(error)"
        }
    }

    // MARK: - Ranking

    /// Records carrying the ISBN first, then those with authors and a cover; empty titles dropped.
    static func rank(_ records: [ProviderRecord], for isbn: ISBN) -> [ProviderRecord] {
        func score(_ record: ProviderRecord) -> Int {
            (carries(record, isbn) ? 100 : 0) + (record.authors.isEmpty ? 0 : 10) + (record.coverURL == nil ? 0 : 5)
                + (record.publishedDate == nil ? 0 : 1)
        }
        let usable = records.filter { !$0.title.trimmingCharacters(in: .whitespaces).isEmpty }
        return usable.enumerated().sorted { lhs, rhs in
            let (a, b) = (score(lhs.element), score(rhs.element))
            return a != b ? a > b : lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// Whether any of the record's identifiers is this ISBN (either form, any separators).
    nonisolated static func carries(_ record: ProviderRecord, _ isbn: ISBN) -> Bool {
        record.identifiers.contains { key, value in
            key.lowercased().hasPrefix("isbn") && ISBN.parse(value) == isbn
        }
    }

    static func year(_ date: String?) -> Int? {
        guard let date, date.count >= 4, let year = Int(date.prefix(4)), (1000...3000).contains(year) else { return nil }
        return year
    }
}
