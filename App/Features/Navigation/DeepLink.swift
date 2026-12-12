import Foundation
import LibraryStore

/// `colophon://` links (widgets, Spotlight, App Intents, Shortcuts, other apps):
///
/// - `colophon://book/<calibre book id>`
/// - `colophon://shelf/<server shelf id>` (a regular shelf; magic shelves: `colophon://shelf/magic/<id>`)
/// - `colophon://home`, `colophon://library`, `colophon://search`, `colophon://recently-added`,
///   `colophon://needs-attention`, `colophon://wishlist`, `colophon://shelves`,
///   `colophon://uploads`, `colophon://settings`
///
/// Links only navigate; none changes anything.
enum DeepLink: Equatable {
    case book(Int)
    case shelf(serverID: Int, magic: Bool)
    case place(AppNavigator.Destination)

    static let scheme = "colophon"

    init?(_ url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, let host = url.host()?.lowercased() else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        switch (host, parts.count) {
        case ("book", 1):
            guard let id = Int(parts[0]), id > 0 else { return nil }
            self = .book(id)
        case ("shelf", 1):
            guard let id = Int(parts[0]), id > 0 else { return nil }
            self = .shelf(serverID: id, magic: false)
        case ("shelf", 2) where parts[0].lowercased() == "magic":
            guard let id = Int(parts[1]), id > 0 else { return nil }
            self = .shelf(serverID: id, magic: true)
        case ("home", 0): self = .place(.home)
        case ("library", 0): self = .place(.library)
        case ("search", 0): self = .place(.search)
        case ("recently-added", 0): self = .place(.recentlyAdded)
        case ("needs-attention", 0): self = .place(.attention)
        case ("wishlist", 0): self = .place(.wishlist)
        case ("shelves", 0): self = .place(.shelves)
        case ("uploads", 0): self = .place(.uploads)
        case ("settings", 0): self = .place(.settings)
        default: return nil
        }
    }

    var url: URL {
        let path = switch self {
        case .book(let id): "book/\(id)"
        case .shelf(let id, let magic): magic ? "shelf/magic/\(id)" : "shelf/\(id)"
        case .place(let destination): Self.host(for: destination)
        }
        return URL(string: "\(Self.scheme)://\(path)")!
    }

    private static func host(for destination: AppNavigator.Destination) -> String {
        switch destination {
        case .home: "home"
        case .library, .admin: "library"
        case .search: "search"
        case .recentlyAdded: "recently-added"
        case .attention: "needs-attention"
        case .wishlist: "wishlist"
        case .shelves, .shelf: "shelves"
        case .uploads: "uploads"
        case .settings: "settings"
        }
    }

    /// Navigates. Shelves are looked up by server id in the local index; an unknown shelf opens
    /// the shelf list.
    @MainActor
    func open(in navigator: AppNavigator, store: LibraryStore) {
        switch self {
        case .book(let id):
            navigator.openBook(id)
        case .shelf(let serverID, let magic):
            let kind: ShelfKind = magic ? .magic : .regular
            if let shelf = try? store.shelves().first(where: { $0.serverID == serverID && $0.kind == kind }) {
                navigator.open(.shelf(shelf.id))
            } else {
                navigator.open(.shelves)
            }
        case .place(let destination):
            navigator.open(destination)
        }
    }
}

