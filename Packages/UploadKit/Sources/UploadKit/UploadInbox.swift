import CWAClient
import Foundation

/// One file sent to the server, from the app or the share extension.
public struct UploadItem: Sendable, Hashable, Codable, Identifiable {
    public enum State: Sendable, Hashable, Codable {
        /// Staged in the inbox; the upload has not started.
        case waiting
        /// Handed to the background session.
        case uploading
        /// The server accepted a new book and is ingesting it.
        case accepted
        /// The new book is in the local library (found by the app's sync).
        case inLibrary(bookID: Int, title: String)
        /// The format was added to the book.
        case formatAdded(bookID: Int)
        /// The server refused the file or the upload failed; the reason.
        case failed(String)

        /// The case name only, for logs: the title and the server's refusal text stay out.
        public var logName: String {
            switch self {
            case .waiting: "waiting"
            case .uploading: "uploading"
            case .accepted: "accepted"
            case .inLibrary: "inLibrary"
            case .formatAdded: "formatAdded"
            case .failed: "failed"
            }
        }

        public var isFinished: Bool {
            switch self {
            case .waiting, .uploading, .accepted: false
            case .inLibrary, .formatAdded, .failed: true
            }
        }
    }

    /// Where the upload started.
    public enum Origin: String, Sendable, Codable {
        case app, shareExtension
    }

    public var id: UUID
    public var fileName: String
    public var byteCount: Int64
    public var target: UploadTarget
    public var origin: Origin
    public var createdAt: Date
    public var updatedAt: Date
    public var state: State
    /// The highest book id the app knew when the upload started, to find the new book.
    public var knownMaxBookID: Int?
    /// The app has shown this result (finished items stay in the list until cleared).
    public var seen: Bool

    public init(id: UUID = UUID(), fileName: String, byteCount: Int64, target: UploadTarget, origin: Origin,
                createdAt: Date = .now, state: State = .waiting, knownMaxBookID: Int? = nil) {
        self.id = id
        self.fileName = fileName
        self.byteCount = byteCount
        self.target = target
        self.origin = origin
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.state = state
        self.knownMaxBookID = knownMaxBookID
        self.seen = false
    }
}

/// The App Group inbox both processes share: one JSON file per upload (atomic writes, so the app
/// and the extension never see half a record), plus each upload's staged files.
///
///     <root>/items/<id>.json
///     <root>/files/<id>/<file name>      the staged copy of the file
///     <root>/files/<id>/body.multipart   the request body the background session streams
public struct UploadInbox: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// `<App Group>/Library/Application Support/Colophon/Uploads`, or the app's own Application
    /// Support folder when there is no App Group (tests, unsigned builds).
    public static func shared(appGroup: String?) -> UploadInbox {
        var base = URL.applicationSupportDirectory
        if let appGroup, let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) {
            base = container.appendingPathComponent("Library/Application Support", isDirectory: true)
        }
        return UploadInbox(root: base.appendingPathComponent("Colophon/Uploads", isDirectory: true))
    }

    private var itemsDirectory: URL { root.appendingPathComponent("items", isDirectory: true) }

    public func filesDirectory(for id: UUID) -> URL {
        root.appendingPathComponent("files", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
    }

    public func bodyURL(for id: UUID) -> URL {
        filesDirectory(for: id).appendingPathComponent("body.multipart")
    }

    private func itemURL(_ id: UUID) -> URL {
        itemsDirectory.appendingPathComponent("\(id.uuidString).json")
    }

    /// Copies `source` into the inbox and records a waiting upload.
    public func stage(_ source: URL, fileName: String? = nil, target: UploadTarget, origin: UploadItem.Origin,
                      knownMaxBookID: Int? = nil) throws -> UploadItem {
        let name = Self.safeFileName(fileName ?? source.lastPathComponent)
        let size = (try? FileManager.default.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.int64Value ?? 0
        let item = UploadItem(fileName: name, byteCount: size, target: target, origin: origin, knownMaxBookID: knownMaxBookID)
        let directory = filesDirectory(for: item.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: directory.appendingPathComponent(name))
        try save(item)
        return item
    }

    public func stagedFile(_ item: UploadItem) -> URL {
        filesDirectory(for: item.id).appendingPathComponent(item.fileName)
    }

    public func save(_ item: UploadItem) throws {
        try FileManager.default.createDirectory(at: itemsDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(item).write(to: itemURL(item.id), options: .atomic)
    }

    public func item(_ id: UUID) -> UploadItem? {
        guard let data = try? Data(contentsOf: itemURL(id)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(UploadItem.self, from: data)
    }

    /// Every upload, newest first.
    public func all() -> [UploadItem] {
        let files = (try? FileManager.default.contentsOfDirectory(at: itemsDirectory, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url in
            UUID(uuidString: url.deletingPathExtension().lastPathComponent).flatMap(item)
        }
        .sorted { $0.createdAt > $1.createdAt }
    }

    /// Changes a stored upload; returns the new value (`nil` when it no longer exists).
    @discardableResult
    public func update(_ id: UUID, _ change: (inout UploadItem) -> Void) -> UploadItem? {
        guard var item = item(id) else { return nil }
        change(&item)
        item.updatedAt = .now
        try? save(item)
        return item
    }

    /// Removes the staged files of a finished upload (the record stays for the list).
    public func removeFiles(_ id: UUID) {
        try? FileManager.default.removeItem(at: filesDirectory(for: id))
    }

    /// After a failed attempt: removes the request body but keeps the staged file, so the upload
    /// can be retried (it stays until the user removes the upload or clears finished ones).
    public func removeBody(_ id: UUID) {
        try? FileManager.default.removeItem(at: bodyURL(for: id))
    }

    /// Removes an upload and its files.
    public func remove(_ id: UUID) {
        removeFiles(id)
        try? FileManager.default.removeItem(at: itemURL(id))
    }

    /// Everything (sign-out).
    public func removeAll() {
        try? FileManager.default.removeItem(at: root)
    }

    /// A file name without path separators or control characters.
    public static func safeFileName(_ name: String) -> String {
        let cleaned = name.unicodeScalars
            .map { CharacterSet.controlCharacters.contains($0) || $0 == "/" || $0 == "\\" || $0 == ":" ? "-" : Character($0) }
        let result = String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty || result.hasPrefix(".") ? "book\(result)" : String(result.prefix(200))
    }
}
