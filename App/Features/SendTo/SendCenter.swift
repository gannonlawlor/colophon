import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import Observation
import os

/// The server calls Send To uses. `live` wires the signed-in client; tests pass closures.
struct SendService: Sendable {
    var accountSettings: @Sendable () async throws -> AccountSendSettings
    var sendPage: @Sendable (_ bookID: Int) async throws -> EReaderSendPage
    var send: @Sendable (_ bookID: Int, _ option: EReaderSendOption) async throws -> EReaderSendResponse
    var tasks: @Sendable () async throws -> [ServerTask]
    /// Whether a shelf syncs to Kobo (`nil` when its form has no Kobo setting).
    var shelfSyncsToKobo: @Sendable (_ shelfServerID: Int) async throws -> Bool?
    /// What the login page says about the server's mail settings (no cookies; Phase 7).
    var mailServer: @Sendable () async throws -> LoginPageInfo.MailServer = { .unknown }
    /// Why the server refused a send, told without reading its localized words; `nil` when the
    /// probe failed (then the English wording is the only clue).
    var classifyRefusal: @Sendable (_ bookID: Int, _ message: String) async -> EReaderRefusalReason? = { _, _ in nil }

    static func live(client: CWAClient) -> SendService {
        SendService(
            accountSettings: { try await client.accountSendSettings() },
            sendPage: { try await client.ereaderSendPage(bookID: $0) },
            send: { try await client.sendToEReader(bookID: $0, format: $1.format, convert: $1.convert) },
            tasks: { try await client.serverTasks() },
            shelfSyncsToKobo: { try await client.shelfSettings(shelfID: $0).koboSync },
            mailServer: { try await client.loginPageInfo()?.mailServer ?? .unknown },
            classifyRefusal: { await client.classifySendRefusal(bookID: $0, message: $1) }
        )
    }
}

/// Send To, app-wide: the account's send settings, what the server said about sending (SMTP),
/// the Kobo-sync shelves, the local "Recent Sends" history, and following queued e-mails on the
/// server's task list until they finish or fail.
@MainActor
@Observable
final class SendCenter {
    /// Newest first.
    private(set) var history: [SendRecord] = []
    private(set) var settings: AccountSendSettings?
    private(set) var settingsError: String?
    /// Set when the server refused a send because SMTP is not set up; cleared by "Check Again".
    private(set) var smtpNotConfigured = false
    /// What the login page says about the server's mail settings (read with the settings).
    private(set) var mailServer: LoginPageInfo.MailServer = .unknown
    /// Regular shelves that sync to Kobo (only loaded when the account syncs selected shelves).
    private(set) var koboShelves: [ShelfSummary]?

    var service: SendService?
    var user: String = ""
    var store: LibraryStore?

    private let historyStore: SendHistoryStore
    private var followTask: Task<Void, Never>?
    /// Task ids on the server's list before each pending send (so an old task is never matched).
    private var knownTasks = Set<String>()
    private let logger = Logger(subsystem: "com.jackabee.colophon", category: "SendTo")
    /// How often and how long queued e-mails are followed.
    var pollInterval: Duration = .seconds(3)
    var followLimit: Duration = .seconds(180)

    init(historyURL: URL) {
        historyStore = SendHistoryStore(fileURL: historyURL)
        history = historyStore.load()
    }

    nonisolated static func defaultHistoryURL() -> URL {
        BulkJobCenter.defaultJournalDirectory().deletingLastPathComponent().appendingPathComponent("RecentSends.json")
    }

    /// A new session (sign-in) or sign-out: forget what was learned about the account.
    func reset(service: SendService?, user: String, store: LibraryStore?) {
        followTask?.cancel()
        followTask = nil
        self.service = service
        self.user = user
        self.store = store
        settings = nil
        settingsError = nil
        smtpNotConfigured = false
        mailServer = .unknown
        koboShelves = nil
        if service == nil {
            historyStore.clear()
            history = []
        }
    }

    // MARK: - Settings

    /// Reads the profile (e-reader addresses, Kobo mode) and, for selected-shelf Kobo sync, which
    /// shelves sync. Errors are kept for display; the share destination works without them.
    func loadSettings(force: Bool = false) async {
        guard let service, force || settings == nil else { return }
        do {
            let loaded = try await service.accountSettings()
            settings = loaded
            settingsError = nil
            mailServer = (try? await service.mailServer()) ?? .unknown
            if loaded.kobo == .selectedShelves {
                await loadKoboShelves()
            } else {
                koboShelves = nil
            }
        } catch {
            settingsError = AppModel.message(for: error)
            logger.error("Send settings: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
        }
    }

    private func loadKoboShelves() async {
        guard let service, let store else { return }
        let own = ((try? store.shelves()) ?? []).filter { $0.kind == .regular }
        var syncing: [ShelfSummary] = []
        for shelf in own {
            if (try? await service.shelfSyncsToKobo(shelf.serverID)) == true { syncing.append(shelf) }
        }
        koboShelves = syncing
    }

    /// A shelf was created with (or deleted while it had) the Kobo flag: read the Kobo shelves
    /// again when Send To next opens.
    func koboShelvesChanged() {
        settings = nil
        koboShelves = nil
    }

    /// "Check Again" after an SMTP refusal: the next send asks the server again.
    func recheckSMTP() async {
        smtpNotConfigured = false
        await loadSettings(force: true)
    }

    // MARK: - Availability

    /// Why e-mailing a book cannot work, naming exactly what is missing. The server checks its
    /// mail settings before the address, so a refusal alone never reveals both; the login page
    /// (no reset button) and the profile (no address) together do.
    func eReaderUnavailable(canDownload: Bool) -> SendUnavailableReason? {
        if !canDownload { return .noDownloadPermission }
        let noAddress = settings.map { $0.ereaderAddresses.isEmpty } ?? false
        let noMail = smtpNotConfigured || mailServer == .probablyNotConfigured
        if noAddress { return noMail ? .mailAndAddressMissing : .noEReaderAddress }
        if smtpNotConfigured { return .smtpNotConfigured }
        return nil
    }

    /// A caution shown while sending is still allowed: the login page suggests the server has no
    /// mail settings, but only the server's answer is certain (LDAP login hides the same button).
    var eReaderMailWarning: String? {
        guard !smtpNotConfigured, mailServer == .probablyNotConfigured else { return nil }
        return "The server may not be set up to send e-mail; if so, it will say so."
    }

    /// `nil` hides Kobo (the server has no Kobo sync); otherwise the shelves or the reason.
    var kobo: Result<[ShelfSummary], KoboUnavailable>? {
        guard let settings else { return nil }
        switch settings.kobo {
        case .unavailable: return nil
        case .wholeLibrary: return .failure(KoboUnavailable(reason: .koboWholeLibrary))
        case .selectedShelves:
            guard let shelves = koboShelves, !shelves.isEmpty else { return .failure(KoboUnavailable(reason: .noKoboShelf)) }
            return .success(shelves)
        }
    }

    struct KoboUnavailable: Error, Equatable {
        let reason: SendUnavailableReason
    }

    // MARK: - Sending

    /// E-mails one book: the best option unless `option` is given. Records it in the history
    /// and follows the server's task. Never retried: a second request sends a second e-mail.
    @discardableResult
    func sendToEReader(bookID: Int, title: String, option: EReaderSendOption? = nil) async -> SendRecord {
        var record = SendRecord(bookID: bookID, title: title, destination: .ereader, format: nil, state: .queued)
        guard let service else {
            record.state = .failed("Not signed in.")
            return record
        }
        do {
            let chosen: EReaderSendOption
            if let option {
                chosen = option
            } else {
                let page = try await service.sendPage(bookID)
                guard let best = SendFormatPolicy.bestForEReader(page.options) else {
                    record.state = .refused(SendUnavailableReason.noEReaderFormat.message)
                    remember(record)
                    return record
                }
                chosen = best
            }
            record.format = chosen.format.uppercased()
            if !history.contains(where: { $0.state.isPending }) {
                knownTasks = Set(((try? await service.tasks()) ?? []).map(\.id))
            }
            switch try await service.send(bookID, chosen) {
            case .queued:
                record.state = .queued
            case .refused(let message):
                record.state = .refused(message)
                switch await service.classifyRefusal(bookID, message) {
                case .mailNotConfigured: smtpNotConfigured = true
                case .other: break
                case nil: if SendRefusal.isSMTPNotConfigured(message) { smtpNotConfigured = true }
                }
            }
        } catch {
            record.state = .failed(AppModel.message(for: error))
        }
        remember(record)
        return record
    }

    /// A share or Kobo send, for the history.
    func remember(_ record: SendRecord) {
        history = historyStore.upsert([record])
        if record.state.isPending { follow() }
    }

    func clearHistory() {
        historyStore.clear()
        history = []
    }

    /// Polls the task list while e-mails are queued (and on each foreground).
    func follow() {
        guard followTask == nil, service != nil, history.contains(where: { $0.state.isPending }) else { return }
        followTask = Task { [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            while let self, !Task.isCancelled, clock.now - start < self.followLimit {
                try? await Task.sleep(for: self.pollInterval)
                guard await self.pollOnce() else { break }
            }
            self?.followTask = nil
        }
    }

    /// One look at the task list; `false` when nothing is pending any more.
    @discardableResult
    func pollOnce() async -> Bool {
        let pending = history.filter { $0.state.isPending }
        guard !pending.isEmpty, let service else { return false }
        guard let tasks = try? await service.tasks() else { return true }
        let changed = EmailTaskFollower.update(pending, tasks: tasks, user: user, knownBefore: knownTasks)
        if !changed.isEmpty {
            history = historyStore.upsert(changed)
        }
        return history.contains { $0.state.isPending }
    }
}
