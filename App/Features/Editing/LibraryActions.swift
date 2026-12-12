import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import Observation
import os

/// The server calls behind read/archive, favorites and shelf membership. `live` wires the verified
/// pipeline in LibrarySync; tests pass closures.
struct LibraryActionPerformer: Sendable {
    var setFlag: @Sendable (_ flag: BookFlag, _ value: Bool, _ bookID: Int, _ titleHints: [String]) async throws -> FlagChange
    var addToShelf: @Sendable (_ bookID: Int, _ shelf: ShelfSummary) async throws -> Void
    var removeFromShelf: @Sendable (_ bookID: Int, _ shelf: ShelfSummary) async throws -> Void
    var ensureFavoritesShelf: @Sendable () async throws -> ShelfSummary

    static func live(editor: BookEditor, shelves: ShelfEditor) -> LibraryActionPerformer {
        LibraryActionPerformer(
            setFlag: { flag, value, bookID, hints in try await editor.set(flag, to: value, bookID: bookID, titleHints: hints) },
            addToShelf: { bookID, shelf in try await shelves.add(bookID: bookID, toShelf: shelf) },
            removeFromShelf: { bookID, shelf in try await shelves.remove(bookID: bookID, fromShelf: shelf) },
            ensureFavoritesShelf: { try await shelves.ensureFavoritesShelf() }
        )
    }
}

/// A short message at the bottom of the screen, optionally with Undo.
struct Toast: Identifiable, Equatable {
    let id = UUID()
    var message: String
    var isError = false
    var canUndo = false
}

/// Read/archive and shelf membership from anywhere in the app (detail buttons, swipes, context
/// menus): the change shows at once (optimistic store update, so every list and filter updates
/// live), is sent and verified by the pipeline, and is rolled back with a clear message when the
/// server refuses it. A successful change offers Undo, which applies the opposite change the
/// same way.
@MainActor
@Observable
final class LibraryActions {
    private(set) var toast: Toast?
    /// Changes in flight, by key (`read-12`, `shelf-3-12`), so a second tap waits.
    private(set) var inFlight: Set<String> = []
    /// The book whose shelf picker is open (presented by the main tab view).
    var shelfPickerBookID: Int?
    /// The book whose Send To sheet is open (presented by the main tab view).
    var sendBookID: Int?

    private let store: LibraryStore
    private let performer: LibraryActionPerformer
    private let toastDuration: Duration
    private var undo: (() -> Void)?
    private var dismissTask: Task<Void, Never>?
    private var storedFavoriteBookIDs: Set<Int>
    private var optimisticFavorites: [Int: Bool] = [:]
    @ObservationIgnored private var favoritesShelfTask: Task<ShelfSummary, any Error>?
    @ObservationIgnored private var favoritesObservation: Task<Void, Never>?
    private let logger = Logger(subsystem: "com.jackabee.colophon", category: "LibraryActions")

    init(store: LibraryStore, performer: LibraryActionPerformer, toastDuration: Duration = .seconds(6)) {
        self.store = store
        self.performer = performer
        self.toastDuration = toastDuration
        self.storedFavoriteBookIDs = (try? store.favoriteBookIDs()) ?? []
        self.favoritesObservation = Task { [weak self] in
            do {
                for try await ids in store.observeFavoriteBookIDs() {
                    guard let self else { break }
                    self.storedFavoriteBookIDs = ids
                }
            } catch {}
        }
    }

    isolated deinit {
        favoritesObservation?.cancel()
    }

    // MARK: - Read and archived

    /// Marks a book read or unread.
    @discardableResult
    func setRead(_ value: Bool, bookID: Int, title: String, offerUndo: Bool = true) -> Task<Void, Never>? {
        setFlag(.read, value, bookID: bookID, title: title, offerUndo: offerUndo)
    }

    /// Archives or unarchives a book.
    @discardableResult
    func setArchived(_ value: Bool, bookID: Int, title: String, offerUndo: Bool = true) -> Task<Void, Never>? {
        setFlag(.archived, value, bookID: bookID, title: title, offerUndo: offerUndo)
    }

    private func setFlag(_ flag: BookFlag, _ value: Bool, bookID: Int, title: String, offerUndo: Bool) -> Task<Void, Never>? {
        let key = "\(flag.rawValue)-\(bookID)"
        guard !inFlight.contains(key) else { return nil }
        inFlight.insert(key)
        let previous: BookState?
        do {
            previous = try store.setBookState(id: bookID, isRead: flag == .read ? value : nil, isArchived: flag == .archived ? value : nil)
        } catch {
            previous = nil
            logger.error("Optimistic update failed: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
        }
        let performer = self.performer
        return Task { [weak self] in
            do {
                _ = try await performer.setFlag(flag, value, bookID, [title])
                self?.finish(key)
                self?.show(Self.successMessage(flag, value, title: title), undo: offerUndo ? { [weak self] in
                    self?.setFlag(flag, !value, bookID: bookID, title: title, offerUndo: false)
                } : nil)
            } catch {
                if let previous {
                    try? self?.store.setBookState(id: bookID, isRead: flag == .read ? previous.isRead : nil,
                                                  isArchived: flag == .archived ? previous.isArchived : nil)
                }
                self?.finish(key)
                self?.showError("\(Self.failureMessage(flag, value, title: title)) \(AppModel.message(for: error))")
            }
        }
    }

    static func successMessage(_ flag: BookFlag, _ value: Bool, title: String) -> String {
        switch (flag, value) {
        case (.read, true): "Marked “\(title)” as read."
        case (.read, false): "Marked “\(title)” as unread."
        case (.archived, true): "Archived “\(title)”."
        case (.archived, false): "Unarchived “\(title)”."
        }
    }

    static func failureMessage(_ flag: BookFlag, _ value: Bool, title: String) -> String {
        switch (flag, value) {
        case (.read, true): "Couldn’t mark “\(title)” as read."
        case (.read, false): "Couldn’t mark “\(title)” as unread."
        case (.archived, true): "Couldn’t archive “\(title)”."
        case (.archived, false): "Couldn’t unarchive “\(title)”."
        }
    }

    // MARK: - Favorites

    /// Whether `bookID` is currently on the user's private Favorites shelf (reflecting optimistic
    /// changes immediately).
    func isFavorite(_ bookID: Int) -> Bool {
        optimisticFavorites[bookID] ?? storedFavoriteBookIDs.contains(bookID)
    }

    func isFavoriteBusy(_ bookID: Int) -> Bool {
        inFlight.contains("favorite-\(bookID)")
    }

    /// Adds or removes a book from the user's private Favorites shelf, creating the shelf on
    /// the server on the first favorite when it does not exist yet.
    @discardableResult
    func setFavorite(_ value: Bool, bookID: Int, title: String, offerUndo: Bool = true) -> Task<Void, Never>? {
        let key = "favorite-\(bookID)"
        guard !inFlight.contains(key) else { return nil }
        inFlight.insert(key)
        let existingShelf = try? store.favoritesShelf()
        let wasOnShelf = existingShelf.flatMap { try? store.shelfServerIDs(containing: bookID).contains($0.serverID) } ?? false
        optimisticFavorites[bookID] = value
        if let existingShelf {
            do {
                if value { try store.addBook(bookID, toShelf: existingShelf.serverID) }
                else { try store.removeBook(bookID, fromShelf: existingShelf.serverID) }
            } catch {
                logger.error("Optimistic favorite update failed: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
            }
        }
        let performer = self.performer
        return Task { [weak self] in
            guard let self else { return }
            var targetShelf = existingShelf
            do {
                if value {
                    let shelf = try await self.resolveFavoritesShelf()
                    if targetShelf == nil {
                        targetShelf = shelf
                        try? self.store.addBook(bookID, toShelf: shelf.serverID)
                    }
                    try await performer.addToShelf(bookID, shelf)
                } else if let shelf = existingShelf ?? (try? self.store.favoritesShelf()) {
                    targetShelf = shelf
                    try await performer.removeFromShelf(bookID, shelf)
                }
                self.storedFavoriteBookIDs = (try? self.store.favoriteBookIDs()) ?? self.storedFavoriteBookIDs
                self.optimisticFavorites.removeValue(forKey: bookID)
                self.finish(key)
                let message = value ? "Added “\(title)” to Favorites." : "Removed “\(title)” from Favorites."
                self.show(message, undo: offerUndo ? { [weak self] in
                    self?.setFavorite(!value, bookID: bookID, title: title, offerUndo: false)
                } : nil)
            } catch {
                if let shelf = targetShelf {
                    if wasOnShelf { try? self.store.addBook(bookID, toShelf: shelf.serverID) }
                    else { try? self.store.removeBook(bookID, fromShelf: shelf.serverID) }
                }
                self.storedFavoriteBookIDs = (try? self.store.favoriteBookIDs()) ?? self.storedFavoriteBookIDs
                self.optimisticFavorites.removeValue(forKey: bookID)
                self.finish(key)
                let action = value ? "Couldn’t add “\(title)” to Favorites." : "Couldn’t remove “\(title)” from Favorites."
                self.showError("\(action) \(Self.shelfMessage(for: error))")
            }
        }
    }

    private func resolveFavoritesShelf() async throws -> ShelfSummary {
        if let existing = try? store.favoritesShelf() { return existing }
        if let pending = favoritesShelfTask { return try await pending.value }
        let performer = self.performer
        let task = Task { try await performer.ensureFavoritesShelf() }
        favoritesShelfTask = task
        defer { favoritesShelfTask = nil }
        return try await task.value
    }

    // MARK: - Shelves

    /// Adds a book to a regular shelf.
    @discardableResult
    func add(bookID: Int, title: String, to shelf: ShelfSummary, offerUndo: Bool = true) -> Task<Void, Never>? {
        changeShelf(adding: true, bookID: bookID, title: title, shelf: shelf, offerUndo: offerUndo)
    }

    /// Removes a book from a regular shelf.
    @discardableResult
    func remove(bookID: Int, title: String, from shelf: ShelfSummary, offerUndo: Bool = true) -> Task<Void, Never>? {
        changeShelf(adding: false, bookID: bookID, title: title, shelf: shelf, offerUndo: offerUndo)
    }

    private func changeShelf(adding: Bool, bookID: Int, title: String, shelf: ShelfSummary, offerUndo: Bool) -> Task<Void, Never>? {
        let key = "shelf-\(shelf.serverID)-\(bookID)"
        guard shelf.kind == .regular, !inFlight.contains(key) else { return nil }
        inFlight.insert(key)
        let wasOn = (try? store.shelfServerIDs(containing: bookID).contains(shelf.serverID)) ?? !adding
        do {
            if adding { try store.addBook(bookID, toShelf: shelf.serverID) } else { try store.removeBook(bookID, fromShelf: shelf.serverID) }
        } catch {
            logger.error("Optimistic shelf update failed: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
        }
        let performer = self.performer
        return Task { [weak self] in
            do {
                if adding { try await performer.addToShelf(bookID, shelf) } else { try await performer.removeFromShelf(bookID, shelf) }
                self?.finish(key)
                let message = adding ? "Added “\(title)” to \(shelf.name)." : "Removed “\(title)” from \(shelf.name)."
                self?.show(message, undo: offerUndo ? { [weak self] in
                    self?.changeShelf(adding: !adding, bookID: bookID, title: title, shelf: shelf, offerUndo: false)
                } : nil)
            } catch {
                if wasOn { try? self?.store.addBook(bookID, toShelf: shelf.serverID) } else { try? self?.store.removeBook(bookID, fromShelf: shelf.serverID) }
                self?.finish(key)
                let action = adding ? "Couldn’t add “\(title)” to \(shelf.name)." : "Couldn’t remove “\(title)” from \(shelf.name)."
                self?.showError("\(action) \(Self.shelfMessage(for: error))")
            }
        }
    }

    static func shelfMessage(for error: any Error) -> String {
        if case CWAError.forbidden = error {
            return "Your account is not allowed to change this shelf."
        }
        return AppModel.message(for: error)
    }

    // MARK: - Toast

    /// Shows a confirmation; `undo` adds an Undo button.
    func show(_ message: String, undo: (() -> Void)? = nil) {
        self.undo = undo
        present(Toast(message: message, canUndo: undo != nil))
    }

    func showError(_ message: String) {
        undo = nil
        present(Toast(message: message, isError: true))
    }

    func performUndo() {
        let action = undo
        undo = nil
        toast = nil
        action?()
    }

    func dismissToast() {
        undo = nil
        toast = nil
        dismissTask?.cancel()
    }

    private func present(_ toast: Toast) {
        self.toast = toast
        dismissTask?.cancel()
        let duration = toast.isError ? toastDuration * 2 : toastDuration
        let id = toast.id
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, self?.toast?.id == id else { return }
            self?.toast = nil
            self?.undo = nil
        }
    }

    private func finish(_ key: String) {
        inFlight.remove(key)
    }

    func isBusy(_ flag: BookFlag, bookID: Int) -> Bool {
        inFlight.contains("\(flag.rawValue)-\(bookID)")
    }
}
