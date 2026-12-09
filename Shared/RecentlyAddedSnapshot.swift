import Foundation

/// What the Recently Added widget shows, written by the app into the App Group container after
/// a sync and read by the widget extension (which never talks to the server or opens the
/// database). Compiled into both targets.
struct RecentlyAddedSnapshot: Codable, Equatable, Sendable {
    struct Book: Codable, Equatable, Sendable, Identifiable {
        var id: Int
        var title: String
        var authors: String
        var dateAdded: Date
        /// File name of a small JPEG cover in the snapshot folder; `nil` uses a generated cover.
        var coverFile: String?
    }

    /// Bumped when the format changes; older files are ignored.
    static let currentVersion = 1
    static let widgetKind = "RecentlyAdded"

    var version = RecentlyAddedSnapshot.currentVersion
    var generatedAt: Date
    var books: [Book]
    /// Books in the library (archived included).
    var libraryCount: Int
    /// False after sign-out: the widget asks the user to open the app.
    var isSignedIn: Bool

    static let signedOut = RecentlyAddedSnapshot(generatedAt: .distantPast, books: [], libraryCount: 0, isSignedIn: false)

    /// The folder in the App Group container (`nil` without the group, e.g. in unit tests).
    static func folder(appGroup: String?) -> URL? {
        guard let appGroup,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else { return nil }
        return container.appendingPathComponent("Library/Application Support/Colophon/Widget", isDirectory: true)
    }

    static let fileName = "recently-added.json"

    static func load(from folder: URL) -> RecentlyAddedSnapshot? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(fileName)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let snapshot = try? decoder.decode(RecentlyAddedSnapshot.self, from: data),
              snapshot.version == currentVersion else { return nil }
        return snapshot
    }

    func write(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try encoder.encode(self).write(to: folder.appendingPathComponent(Self.fileName), options: .atomic)
    }

    /// `colophon://book/<id>`; the app's `DeepLink` parses it.
    static func bookURL(_ id: Int) -> URL { URL(string: "colophon://book/\(id)")! }
    static let recentlyAddedURL = URL(string: "colophon://recently-added")!
}
