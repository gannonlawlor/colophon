import SwiftUI
import CWAClient
import Foundation

/// Which metadata providers Fetch Metadata asks, and in which order. One choice for every
/// book, kept on this device; it never changes the account's provider switches on the server.
struct ProviderChoice: Codable, Equatable, Sendable {
    /// Provider ids, preferred first. Empty until the user ranks them.
    var order: [String] = []
    /// Providers that are not asked.
    var skipped: Set<String> = []

    /// Whether the user has ranked the providers. Results then follow that order.
    var hasOrder: Bool { !order.isEmpty }

    /// The providers in the user's order; ones the order does not name follow, as the server lists them.
    func arranged(_ providers: [MetadataProvider]) -> [MetadataProvider] {
        let place = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        return providers.enumerated()
            .sorted { a, b in
                let (pa, pb) = (place[a.element.id] ?? Int.max, place[b.element.id] ?? Int.max)
                return pa != pb ? pa < pb : a.offset < b.offset
            }
            .map(\.element)
    }

    /// The providers a search asks, in order: on for the server and not skipped here.
    func asked(_ providers: [MetadataProvider]) -> [MetadataProvider] {
        arranged(providers.filter(\.isSearchable)).filter { !skipped.contains($0.id) }
    }

    /// Moves rows of `arranged(providers)` (as a list's `onMove` reports them) and stores the result as the order.
    mutating func move(_ providers: [MetadataProvider], from source: IndexSet, to destination: Int) {
        var ids = arranged(providers).map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        // Ids the server no longer lists keep their relative place after the visible ones.
        order = ids + order.filter { !ids.contains($0) }
    }

    mutating func setAsked(_ id: String, _ asked: Bool) {
        if asked { skipped.remove(id) } else { skipped.insert(id) }
    }
}

/// A provider as the server last listed it, so the choice can be edited without a connection.
struct KnownProvider: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var isSearchable: Bool

    var provider: MetadataProvider {
        MetadataProvider(id: id, name: name, isActive: isSearchable, isGloballyEnabled: true)
    }
}

/// The provider choice in `UserDefaults` (per device, like the browsing preferences).
struct MetadataProviderPreferences: Sendable {
    // UserDefaults supports concurrent access.
    nonisolated(unsafe) let defaults: UserDefaults

    private enum Key {
        static let choice = "metadataProviders.choice"
        static let known = "metadataProviders.known"
    }

    var choice: ProviderChoice {
        get { defaults.data(forKey: Key.choice).flatMap { try? JSONDecoder().decode(ProviderChoice.self, from: $0) } ?? ProviderChoice(order: ["ibdb"]) }
        nonmutating set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Key.choice) }
    }

    /// The server's providers when they were last loaded (empty before the first search).
    var known: [MetadataProvider] {
        get {
            (defaults.data(forKey: Key.known).flatMap { try? JSONDecoder().decode([KnownProvider].self, from: $0) } ?? []).map(\.provider)
        }
        nonmutating set {
            let list = newValue.map { KnownProvider(id: $0.id, name: $0.name, isSearchable: $0.isSearchable) }
            defaults.set(try? JSONEncoder().encode(list), forKey: Key.known)
        }
    }
}
