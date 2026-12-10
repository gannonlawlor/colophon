import CWAClient
import Foundation

// MARK: - Formats

/// Which file to send where. Choices are automatic unless there is a real choice.
public enum SendFormatPolicy {
    /// Apple Books and other apps: EPUB, then PDF, then the rest in a fixed order (formats
    /// Apple Books cannot open last).
    public static let sharingOrder = ["EPUB", "PDF", "KEPUB", "AZW3", "MOBI", "AZW", "CBZ", "CBR", "FB2", "DOCX", "RTF", "TXT"]

    /// The best file to share, from the book's formats (any case).
    public static func bestForSharing(_ formats: [String]) -> String? {
        formats.min { rank($0) < rank($1) }
    }

    static func rank(_ format: String) -> Int {
        sharingOrder.firstIndex(of: format.uppercased()) ?? sharingOrder.count
    }

    /// The best e-reader option: a file sent as it is before a conversion, then by the sharing
    /// order (EPUB first: every current e-mail-to-device service takes it).
    public static func bestForEReader(_ options: [EReaderSendOption]) -> EReaderSendOption? {
        options.min { lhs, rhs in
            if (lhs.convert == 0) != (rhs.convert == 0) { return lhs.convert == 0 }
            return rank(lhs.format) < rank(rhs.format)
        }
    }

    /// A real choice: the best option is not EPUB sent as it is, and there is more than one option
    /// (for example PDF or a MOBI conversion). With EPUB available, the app just sends EPUB.
    public static func eReaderNeedsChoice(_ options: [EReaderSendOption]) -> Bool {
        guard options.count > 1, let best = bestForEReader(options) else { return false }
        return !(best.format == "epub" && best.convert == 0)
    }
}

// MARK: - Availability

/// Why a send destination cannot be used right now, in the user's words.
public enum SendUnavailableReason: Sendable, Equatable, Hashable {
    case noDownloadPermission
    case noFile
    case tooManyBooks(limit: Int)
    case noEReaderAddress
    case smtpNotConfigured
    /// Both: the server cannot send e-mail and the account has no e-reader address.
    case mailAndAddressMissing
    case noEReaderFormat
    case koboWholeLibrary
    case noKoboShelf

    public var message: String {
        switch self {
        case .noDownloadPermission: "Your account doesn’t have the download permission on the server."
        case .noFile: "There’s no book file to send."
        case .tooManyBooks(let limit): "Share up to \(limit) books at a time. Select fewer books."
        case .noEReaderAddress: "Your account has no e-reader address. Add your e-reader’s e-mail address to your profile on the server (eReader Email)."
        case .smtpNotConfigured: "The server can’t send e-mail: its mail (SMTP) settings aren’t set up. Ask the server’s administrator."
        case .mailAndAddressMissing: "Two things are missing. The server can’t send e-mail: its mail (SMTP) settings aren’t set up (ask the server’s administrator). And your account has no e-reader address (add one to your profile on the server)."
        case .noEReaderFormat: "There’s no format an e-reader accepts (EPUB, PDF, …)."
        case .koboWholeLibrary: "Your whole library already syncs to your Kobo."
        case .noKoboShelf: "No shelf syncs to your Kobo. Turn on “Sync this shelf with Kobo” for a shelf on the server."
        }
    }
}

/// Recognises the server's answer that SMTP is not set up ("Please configure the SMTP mail
/// settings first..."), which applies to every book until the admin fixes it.
///
/// Fallback only: the message is in the account's language ("Bitte zunächst die
/// SMTP-Einstellungen … konfigurieren"), so the app asks `CWAClient.classifySendRefusal` first,
/// which compares answers instead of reading words. This English match is used when that probe
/// could not be made; a miss only means the app does not show its "mail is not set up" advice.
public enum SendRefusal {
    public static func isSMTPNotConfigured(_ message: String) -> Bool {
        message.localizedCaseInsensitiveContains("SMTP") || message.localizedCaseInsensitiveContains("mail settings")
    }
}

// MARK: - Recent sends

/// One send, kept in the local "Recent Sends" history.
public struct SendRecord: Sendable, Hashable, Codable, Identifiable {
    public enum Destination: String, Sendable, Codable {
        case share, ereader, kobo
    }

    public enum State: Sendable, Hashable, Codable {
        /// Handed to the share sheet.
        case shared
        /// The server accepted the e-mail and queued it; following its task.
        case queued
        /// The server's mail task finished (handed to the mail server).
        case sent
        /// The server refused before queuing (reason), or its mail task failed (error).
        case refused(String)
        case failed(String)
        /// Added to a Kobo-sync shelf (syncs at the Kobo's next sync).
        case addedToKoboShelf(String)

        public var isPending: Bool { self == .queued }
    }

    public var id: UUID
    public var date: Date
    public var bookID: Int
    public var title: String
    public var destination: Destination
    /// Upper-case format, when one was sent.
    public var format: String?
    public var state: State
    /// The server task followed for an e-mail.
    public var taskID: String?

    public init(id: UUID = UUID(), date: Date = .now, bookID: Int, title: String, destination: Destination,
                format: String?, state: State, taskID: String? = nil) {
        self.id = id
        self.date = date
        self.bookID = bookID
        self.title = title
        self.destination = destination
        self.format = format
        self.state = state
        self.taskID = taskID
    }
}

/// The local history of sends (newest first, at most `limit`), as a JSON file.
public final class SendHistoryStore: @unchecked Sendable {
    private let fileURL: URL
    private let limit: Int
    private let lock = NSLock()

    public init(fileURL: URL, limit: Int = 50) {
        self.fileURL = fileURL
        self.limit = limit
    }

    public func load() -> [SendRecord] {
        lock.withLock { read() }
    }

    /// Adds or replaces records (by id) and returns the new history.
    @discardableResult
    public func upsert(_ records: [SendRecord]) -> [SendRecord] {
        lock.withLock {
            var all = read()
            for record in records {
                if let index = all.firstIndex(where: { $0.id == record.id }) {
                    all[index] = record
                } else {
                    all.append(record)
                }
            }
            all.sort { $0.date > $1.date }
            all = Array(all.prefix(limit))
            write(all)
            return all
        }
    }

    public func clear() {
        lock.withLock { try? FileManager.default.removeItem(at: fileURL) }
    }

    private func read() -> [SendRecord] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return (try? JSONDecoder().decode([SendRecord].self, from: data)) ?? []
    }

    private func write(_ records: [SendRecord]) {
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

// MARK: - Following e-mail tasks

/// Matches queued sends to the server's e-mail tasks (`/ajax/emailstat`) and updates their state.
public enum EmailTaskFollower {
    /// The records whose state changed. A record is matched to an e-mail task for its book, by
    /// this user, that no other record claims and that was not on the list before the send
    /// (`knownBefore`, task ids). Matching takes the oldest unclaimed task, so two sends of one
    /// book pair up in order.
    public static func update(_ records: [SendRecord], tasks: [ServerTask], user: String,
                              knownBefore: Set<String> = []) -> [SendRecord] {
        var claimed = Set(records.compactMap(\.taskID))
        var changed: [SendRecord] = []
        let emails = tasks.filter { $0.isEmail && $0.user.caseInsensitiveCompare(user) == .orderedSame }
        for var record in records.sorted(by: { $0.date < $1.date }) where record.state.isPending {
            let before = record
            let task: ServerTask?
            if let id = record.taskID {
                task = emails.first { $0.id == id }
            } else {
                task = emails.first { $0.bookID == record.bookID && !claimed.contains($0.id) && !knownBefore.contains($0.id) }
                if let task {
                    claimed.insert(task.id)
                    record.taskID = task.id
                }
            }
            guard let task else { continue }
            switch task.state {
            case .finished: record.state = .sent
            case .failed: record.state = .failed(task.error ?? "The server couldn’t send the e-mail.")
            case .cancelled: record.state = .failed("The server’s task was cancelled.")
            case .waiting, .running: break
            }
            if record != before { changed.append(record) }
        }
        return changed
    }
}
