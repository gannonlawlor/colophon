import CWAClient
import Foundation
import LibraryStore
import Observation
import os
import UIKit

/// The network calls reading needs. `live` wires the signed-in client; tests pass closures.
struct ReadingService: Sendable {
    /// Downloads one format to a temporary file.
    var download: @Sendable (_ bookID: Int, _ format: String, _ title: String, _ progress: @escaping DownloadProgressHandler) async throws -> DownloadedBook
    /// The account's Kobo token ("Create/View", never regenerated).
    var koboToken: @Sendable () async throws -> String
    var readState: @Sendable (_ token: String, _ uuid: String) async throws -> KoboReadingState?
    var writeState: @Sendable (_ token: String, _ update: KoboStateUpdate) async throws -> Void

    static func live(client: CWAClient) -> ReadingService {
        ReadingService(
            download: { bookID, format, title, progress in
                try await client.downloadBook(bookID: bookID, format: format, fallbackName: title, progress: progress)
            },
            koboToken: { try await client.koboAuthToken() },
            readState: { token, uuid in try await client.koboReadingState(token: token, bookUUID: uuid) },
            writeState: { token, update in try await client.updateKoboReadingState(token: token, update: update) }
        )
    }
}

/// A book the reader can open.
struct ReaderBook: Identifiable, Equatable {
    let bookID: Int
    let uuid: String
    let title: String
    let authors: String
    let format: String
    let fileURL: URL
    var id: Int { bookID }
}

/// Reading across the app: downloaded files, the reader's saved positions, the open reader, and
/// two-way position sync with the user's Kobo through CWA's Kobo reading-state API.
@MainActor
@Observable
final class ReadingCenter {
    enum DownloadActivity: Equatable {
        /// `fraction` is `nil` while the size is unknown.
        case downloading(format: String, fraction: Double?)
        /// Unpacking/preparing a downloaded comic archive off the main thread.
        case preparing(format: String)
        case failed(String)
    }

    /// Whether Kobo sync can be used, for Settings and the reader.
    enum KoboLink: Equatable {
        case unknown
        case linked
        /// Switched off in Settings.
        case off
        /// The server's Kobo sync is off (no token to use).
        case serverDisabled
        /// The server refused the token.
        case invalidToken
        case failed(String)
    }

    /// When Colophon sends this device's reading position to the server's Kobo sync state.
    enum PositionSyncMode: String, CaseIterable, Identifiable, Sendable {
        /// Throttled while reading (`pushInterval`) plus immediately on close or leaving the app.
        case whileReading
        /// Only when closing the book or leaving/backgrounding the app.
        case onClose
        /// Only when requested manually from the reader menu.
        case manual

        var id: String { rawValue }

        var title: String {
            switch self {
            case .whileReading: "While Reading"
            case .onClose: "When Closing Book or App"
            case .manual: "Manual Only"
            }
        }

        var shortTitle: String {
            switch self {
            case .whileReading: "While Reading"
            case .onClose: "On Close"
            case .manual: "Manual"
            }
        }

        var footer: String {
            switch self {
            case .whileReading:
                "Sends your position to the server periodically as you read, and immediately when you close the book or leave the app."
            case .onClose:
                "Sends your position only when you close the book or leave the app, with no updates while turning pages."
            case .manual:
                "Never sends your position automatically. Use Sync Position with Kobo in the reader’s menu when you want to update it."
            }
        }
    }

    /// Progress badges, downloaded books and Continue Reading, kept current from the store.
    private(set) var overview: ReadingOverview = .empty
    private(set) var activities: [Int: DownloadActivity] = [:]
    /// The book open in the reader (presented full screen by the root view).
    var presented: ReaderBook?
    private(set) var koboLink: KoboLink = .unknown

    let store: LibraryStore
    let files: BookFileStore
    private let defaults: UserDefaults
    private var service: ReadingService?
    private var loadToken: () -> String? = { nil }
    private var saveToken: (String?) -> Void = { _ in }
    /// Whether requests may go out now (the server is reachable).
    var isServerAvailable: () -> Bool = { true }
    /// Whether positions may be written to the server (its version may be written to). Positions
    /// stay saved on the device and are sent once it may.
    var mayWrite: () -> Bool = { true }

    private var downloadTasks: [Int: Task<Void, Never>] = [:]
    private var pushTasks: [Int: Task<Void, Never>] = [:]
    private var activePushes: [Int: Task<Bool, Never>] = [:]
    private var lastPush: [Int: Date] = [:]
    private var tokenTask: Task<String?, Never>?
    /// The sweep of stray files at the start of a session; a download waits for it before
    /// storing its file, or the sweep could delete a book downloaded right after sign-in.
    private var cleanupTask: Task<Void, Never>?
    private let logger = Logger(subsystem: "com.jackabee.colophon", category: "Reading")

    /// Minimum time between two position updates of one book while reading (the reader always
    /// sends the latest position when it closes or the app goes to the background).
    static let pushInterval: TimeInterval = 20

    init(store: LibraryStore, files: BookFileStore, defaults: UserDefaults) {
        self.store = store
        self.files = files
        self.defaults = defaults
        Task { [weak self] in await self?.followOverview() }
    }

    // MARK: - Preferences

    static let syncKey = "reader.koboSync"
    static let positionSyncModeKey = "reader.koboSyncMode"
    static let preferKEPUBKey = "reader.preferKEPUB"

    /// Settings → Kobo Sync: keep the reading position in step with the Kobo (default on).
    var syncsWithKobo: Bool {
        get { access(keyPath: \.syncsWithKobo); return defaults.storedBool(forKey: Self.syncKey) ?? true }
        set {
            withMutation(keyPath: \.syncsWithKobo) { defaults.set(newValue, forKey: Self.syncKey) }
            koboLink = newValue ? (loadToken() == nil ? .unknown : .linked) : .off
            if !newValue { cancelScheduledPushes() }
        }
    }

    /// Settings → Kobo Sync: when reading positions are sent automatically (default while reading).
    var positionSyncMode: PositionSyncMode {
        get {
            access(keyPath: \.positionSyncMode)
            guard let raw = defaults.string(forKey: Self.positionSyncModeKey),
                  let mode = PositionSyncMode(rawValue: raw) else { return .whileReading }
            return mode
        }
        set {
            withMutation(keyPath: \.positionSyncMode) { defaults.set(newValue.rawValue, forKey: Self.positionSyncModeKey) }
            if newValue != .whileReading { cancelScheduledPushes() }
        }
    }

    private func cancelScheduledPushes() {
        for task in pushTasks.values { task.cancel() }
        pushTasks = [:]
    }

    /// Download the Kobo edition (KEPUB, converted by the server) so positions match the Kobo to
    /// the sentence. Off unless the user turns it on: the first KEPUB download makes the server add
    /// a KEPUB format to the book in the library. A value stored by an earlier build (where the
    /// default was on) is kept.
    static let prefersKEPUBByDefault = false

    var prefersKEPUB: Bool {
        get {
            access(keyPath: \.prefersKEPUB)
            return defaults.storedBool(forKey: Self.preferKEPUBKey) ?? Self.prefersKEPUBByDefault
        }
        set { withMutation(keyPath: \.prefersKEPUB) { defaults.set(newValue, forKey: Self.preferKEPUBKey) } }
    }

    var koboToken: String? { loadToken() }

    // MARK: - Session

    /// A new account session (or `nil` when signed out).
    func reset(service: ReadingService?, loadToken: @escaping () -> String?, saveToken: @escaping (String?) -> Void) {
        for task in downloadTasks.values { task.cancel() }
        for task in pushTasks.values { task.cancel() }
        for task in activePushes.values { task.cancel() }
        downloadTasks = [:]
        pushTasks = [:]
        activePushes = [:]
        lastPush = [:]
        activities = [:]
        tokenTask = nil
        presented = nil
        self.service = service
        self.loadToken = loadToken
        self.saveToken = saveToken
        koboLink = !syncsWithKobo ? .off : (loadToken() == nil ? .unknown : .linked)
        if service == nil {
            files.removeAll()
        } else {
            cleanUpFiles()
        }
    }

    private func followOverview() async {
        do {
            for try await value in store.observeReadingOverview() {
                overview = value
            }
        } catch {}
    }

    /// Removes files whose book left the library and records whose file is gone.
    private func cleanUpFiles() {
        let store = self.store
        let files = self.files
        cleanupTask = Task.detached {
            guard let records = try? store.downloadedBooks() else { return }
            for missing in files.sweep(keeping: records) {
                try? store.removeDownloadedBook(id: missing)
            }
        }
    }

    // MARK: - Downloads

    func isDownloaded(_ bookID: Int) -> Bool { overview.downloaded[bookID] != nil }

    /// The formats to try, best first: the Kobo edition (KEPUB) for exact Kobo positions, then
    /// EPUB, then comic archives (CBZ before CBR so ZIP avoids RAR unpacking), then PDF. CWA
    /// converts EPUB to KEPUB on request (and keeps the result in the library, as it does for
    /// the Kobo itself).
    nonisolated static func formatsToTry(available: [String], prefersKEPUB: Bool) -> [String] {
        let formats = Set(available.map { $0.uppercased() })
        let hasEPUB = formats.contains("EPUB"), hasKEPUB = formats.contains("KEPUB")
        var order: [String] = []
        if prefersKEPUB, hasEPUB || hasKEPUB { order.append("KEPUB") }
        if hasEPUB { order.append("EPUB") }
        if !prefersKEPUB, hasKEPUB { order.append("KEPUB") }
        if formats.contains("CBZ") { order.append("CBZ") }
        if formats.contains("CBR") { order.append("CBR") }
        if formats.contains("PDF") { order.append("PDF") }
        return order
    }

    /// Whether a book with these formats can be read (unknown formats: assume so).
    nonisolated static func canRead(formats: [String]) -> Bool {
        formats.isEmpty || !formatsToTry(available: formats, prefersKEPUB: true).isEmpty
    }

    /// Downloads a book for reading (no-op while one is running).
    func download(bookID: Int, thenOpen: Bool = false) {
        guard downloadTasks[bookID] == nil, let service else { return }
        guard let detail = try? store.bookDetail(id: bookID) else { return }
        // Formats come from enrichment; before it ran, ask the server for each in turn.
        let known = detail.formats.map(\.format)
        let formats = Self.formatsToTry(available: known.isEmpty ? ["EPUB", "CBZ", "CBR", "PDF"] : known, prefersKEPUB: prefersKEPUB)
        guard let first = formats.first else {
            activities[bookID] = .failed("This book has no readable format (EPUB, PDF, CBZ, or CBR).")
            return
        }
        activities[bookID] = .downloading(format: first, fraction: nil)
        let title = detail.item.title
        let lastModified = detail.item.lastModified
        let report: @Sendable (String, Double) -> Void = { [weak self] format, fraction in
            Task { @MainActor in self?.reportProgress(bookID: bookID, format: format, fraction: fraction) }
        }
        downloadTasks[bookID] = Task { [weak self] in
            defer { self?.downloadTasks[bookID] = nil }
            var lastError: (any Error)?
            for format in formats {
                self?.activities[bookID] = .downloading(format: format, fraction: nil)
                do {
                    let file = try await service.download(bookID, format, title) { received, expected in
                        guard let expected, expected > 0 else { return }
                        report(format, min(1, Double(received) / Double(expected)))
                    }
                    await self?.cleanupTask?.value
                    guard let self else { return }
                    if ComicArchive.isComicFormat(format) {
                        self.activities[bookID] = .preparing(format: format)
                    }
                    let files = self.files
                    let fileURL = file.fileURL
                    let stored = try await Task.detached(priority: .userInitiated) {
                        try files.adopt(fileURL, bookID: bookID, format: format)
                    }.value
                    try Task.checkCancellation()
                    try self.store.saveDownloadedBook(DownloadedBookRecord(
                        bookID: bookID, format: format, fileName: stored.fileName, fileSize: stored.size,
                        downloadedAt: Date(), bookLastModified: lastModified
                    ))
                    self.activities[bookID] = nil
                    self.logger.info("Downloaded book \(bookID) as \(format, privacy: .public)")
                    if thenOpen { self.open(bookID: bookID) }
                    return
                } catch is CancellationError {
                    self?.activities[bookID] = nil
                    return
                } catch CWAError.server(let status, _) where status == 404 {
                    // No such format (a PDF-only book has no KEPUB): try the next one.
                    lastError = CWAError.server(status: status, message: nil)
                    continue
                } catch {
                    lastError = error
                    break
                }
            }
            if let comicError = lastError as? ComicArchiveError {
                self?.activities[bookID] = .failed(comicError.localizedDescription)
            } else {
                self?.activities[bookID] = .failed("Download failed. \(AppModel.message(for: lastError ?? CWAError.decoding("no format")))")
            }
        }
    }

    private func reportProgress(bookID: Int, format: String, fraction: Double) {
        guard case .downloading(let current, _) = activities[bookID], current == format else { return }
        activities[bookID] = .downloading(format: format, fraction: fraction)
    }

    func cancelDownload(bookID: Int) {
        downloadTasks[bookID]?.cancel()
        downloadTasks[bookID] = nil
        activities[bookID] = nil
    }

    func dismissFailure(bookID: Int) {
        if case .failed = activities[bookID] { activities[bookID] = nil }
    }

    /// Deletes the local file (the reading position is kept).
    func removeDownload(bookID: Int) {
        if presented?.bookID == bookID { return }
        files.remove(bookID: bookID)
        try? store.removeDownloadedBook(id: bookID)
    }

    func removeAllDownloads() {
        let keep = presented?.bookID
        for record in (try? store.downloadedBooks()) ?? [] where record.bookID != keep {
            files.remove(bookID: record.bookID)
            try? store.removeDownloadedBook(id: record.bookID)
        }
    }

    var downloadedSize: Int64 { overview.downloaded.values.reduce(0) { $0 + $1.fileSize } }

    // MARK: - Opening

    /// Opens the reader, downloading the book first when needed.
    func read(bookID: Int) {
        if let record = overview.downloaded[bookID] ?? (try? store.downloadedBook(id: bookID)), files.exists(record) {
            open(bookID: bookID)
        } else {
            if let record = try? store.downloadedBook(id: bookID), !files.exists(record) {
                try? store.removeDownloadedBook(id: bookID)
            }
            download(bookID: bookID, thenOpen: true)
        }
    }

    private func open(bookID: Int) {
        guard let record = try? store.downloadedBook(id: bookID), files.exists(record),
              let detail = try? store.bookDetail(id: bookID) else { return }
        presented = ReaderBook(bookID: bookID, uuid: detail.item.uuid, title: detail.item.title,
                               authors: detail.item.authors, format: record.format, fileURL: files.fileURL(for: record))
    }

    // MARK: - Kobo sync

    /// The Kobo token: the stored one, or read once from the server's "Create/View" page.
    func token() async -> String? {
        guard syncsWithKobo, let service else { return nil }
        if let token = loadToken() { return token }
        if let tokenTask { return await tokenTask.value }
        let task = Task<String?, Never> { [weak self] in
            do {
                let token = try await service.koboToken()
                self?.saveToken(token)
                self?.koboLink = .linked
                return token
            } catch KoboSyncError.syncDisabled {
                self?.koboLink = .serverDisabled
            } catch {
                self?.koboLink = .failed(AppModel.message(for: error))
            }
            return nil
        }
        tokenTask = task
        let value = await task.value
        if value == nil { tokenTask = nil }
        return value
    }

    /// Settings: use a pasted token (or the token in a pasted `api_endpoint` line); `nil` clears
    /// it so it is read from the server again.
    @discardableResult
    func setToken(_ text: String?) -> Bool {
        guard let text, !text.isEmpty else {
            saveToken(nil)
            koboLink = syncsWithKobo ? .unknown : .off
            return true
        }
        guard let token = KoboToken.parse(text) else { return false }
        saveToken(token)
        koboLink = .linked
        return true
    }

    /// Reads the server's position for a book (one request; never for books not being opened).
    func serverState(uuid: String) async -> KoboReadingState? {
        guard isServerAvailable(), let service, let token = await token() else { return nil }
        do {
            let state = try await service.readState(token, uuid)
            koboLink = .linked
            return state
        } catch KoboSyncError.invalidToken {
            await tokenRefused()
        } catch KoboSyncError.syncDisabled {
            koboLink = .serverDisabled
        } catch KoboSyncError.blockedByGateway(let host) {
            koboLink = .failed(KoboSyncError.gatewayMessage(host))
        } catch {
            logger.notice("Kobo state not read: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
        }
        return nil
    }

    /// The server refused the stored token (deleted or regenerated there): forget it so the next
    /// attempt reads the current one.
    private func tokenRefused() async {
        saveToken(nil)
        koboLink = .invalidToken
    }

    /// Saves a position here; depending on `positionSyncMode`, it is sent shortly (at most every
    /// `pushInterval` seconds per book while reading) or at once with `immediately`.
    func savePosition(_ record: ReadingProgressRecord, uuid: String, immediately: Bool = false, scheduleNetworkPush: Bool = true) {
        do { try store.saveReadingProgress(record) } catch {
            logger.error("Position not saved: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
            return
        }
        guard scheduleNetworkPush, record.needsPush else { return }
        switch positionSyncMode {
        case .whileReading:
            schedulePush(bookID: record.bookID, uuid: uuid, immediately: immediately)
        case .onClose:
            if immediately {
                schedulePush(bookID: record.bookID, uuid: uuid, immediately: true)
            }
        case .manual:
            break
        }
    }

    func schedulePush(bookID: Int, uuid: String, immediately: Bool) {
        guard syncsWithKobo, service != nil else { return }
        let wait: TimeInterval
        if immediately {
            wait = 0
        } else if let last = lastPush[bookID] {
            wait = max(0, Self.pushInterval - Date().timeIntervalSince(last))
        } else {
            wait = 1
        }
        if !immediately, pushTasks[bookID] != nil { return }
        pushTasks[bookID]?.cancel()
        pushTasks[bookID] = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled, let self else { return }
            self.pushTasks[bookID] = nil
            await self.push(bookID: bookID, uuid: uuid)
        }
    }

    /// Runs `work` while holding an iOS background task assertion so closing or leaving the app
    /// does not suspend mid-request.
    func withBackgroundTime(_ name: String, work: () async -> Void) async {
        let guardTask = BackgroundTaskGuard(name: name)
        defer { guardTask.end() }
        await work()
    }

    /// Sends a book's saved position immediately when automatic sync allows it (closing the book
    /// or leaving the app), cancelling any delayed timer.
    @discardableResult
    func pushIfAutomatic(bookID: Int, uuid: String) async -> Bool {
        guard syncsWithKobo, positionSyncMode != .manual else { return false }
        pushTasks[bookID]?.cancel()
        pushTasks[bookID] = nil
        return await push(bookID: bookID, uuid: uuid)
    }

    /// Starts an immediate background-protected push when automatic sync allows it, without
    /// blocking the caller (used when closing the reader so dismissal stays instant).
    func pushInBackgroundIfAutomatic(bookID: Int, uuid: String) {
        guard syncsWithKobo, positionSyncMode != .manual, service != nil else { return }
        pushTasks[bookID]?.cancel()
        pushTasks[bookID] = Task { [weak self] in
            guard let self else { return }
            self.pushTasks[bookID] = nil
            await self.withBackgroundTime("Sync reading position") {
                _ = await self.push(bookID: bookID, uuid: uuid)
            }
        }
    }

    /// Sends a book's saved position if it still needs sending. Returns whether it is stored.
    /// Deduplicates concurrent pushes for the same book (for example `.inactive` then `.background`).
    @discardableResult
    func push(bookID: Int, uuid: String) async -> Bool {
        if let existing = activePushes[bookID] {
            let result = await existing.value
            // Re-check in case a newer position was saved while the first push was in flight.
            guard (try? store.readingProgress(bookID: bookID))?.needsPush == true else { return result }
        }
        guard syncsWithKobo, isServerAvailable(), mayWrite(), let service,
              let record = try? store.readingProgress(bookID: bookID), record.needsPush else { return false }
        let task = Task<Bool, Never> { [weak self] in
            guard let self else { return false }
            guard let token = await self.token() else { return false }
            self.lastPush[bookID] = Date()
            do {
                try await service.writeState(token, record.koboUpdate(bookUUID: uuid))
                try self.store.markReadingProgressPushed(bookID: bookID, localUpdatedAt: record.localUpdatedAt, serverTimestamp: nil)
                self.koboLink = .linked
                return true
            } catch KoboSyncError.invalidToken {
                await self.tokenRefused()
            } catch KoboSyncError.blockedByGateway(let host) {
                self.koboLink = .failed(KoboSyncError.gatewayMessage(host))
            } catch {
                self.logger.notice("Position not sent: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
            }
            return false
        }
        activePushes[bookID] = task
        let result = await task.value
        if activePushes[bookID] == task { activePushes[bookID] = nil }
        return result
    }

    /// Sends every position still waiting (foreground, server back, reader closed).
    func flushPending() async {
        guard syncsWithKobo, positionSyncMode != .manual, service != nil, isServerAvailable(), mayWrite() else { return }
        guard let pending = try? store.readingProgressNeedingPush(), !pending.isEmpty else { return }
        let skipOpenBookID = positionSyncMode == .onClose ? presented?.bookID : nil
        let uuids = (try? store.bookIDsByUUID()).map { Dictionary($0.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a }) } ?? [:]
        await withBackgroundTime("Sync reading positions") {
            for record in pending where record.bookID != skipOpenBookID {
                guard let uuid = uuids[record.bookID] else { continue }
                pushTasks[record.bookID]?.cancel()
                pushTasks[record.bookID] = nil
                await push(bookID: record.bookID, uuid: uuid)
            }
        }
    }

    /// Records that a pulled server position is now this device's position.
    func adoptServerPosition(_ record: ReadingProgressRecord) {
        try? store.saveReadingProgress(record)
    }
}

/// Holds an iOS background task assertion until `end()` is called or iOS expires it.
@MainActor
private final class BackgroundTaskGuard {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            Task { @MainActor in self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        let current = id
        id = .invalid
        UIApplication.shared.endBackgroundTask(current)
    }
}

extension UserDefaults {
    /// A stored switch, or `nil` when none is stored. Unlike `object(forKey:) as? Bool`, this also
    /// reads a value given as a launch argument (`-reader.preferKEPUB YES` arrives as the string
    /// "YES"), as `bool(forKey:)` does.
    func storedBool(forKey key: String) -> Bool? {
        object(forKey: key) == nil ? nil : bool(forKey: key)
    }
}
