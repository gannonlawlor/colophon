import CWAClient
import Foundation
import LibraryStore
import LibrarySync

/// The server side of "Fetch Metadata". `live` searches the account's providers through the
/// server and saves through the verified pipeline; UI tests replace the provider calls with a
/// recorded answer (`COLOPHON_UITEST_METADATA`) so they are deterministic.
struct MetadataFetchService: Sendable {
    var providers: @Sendable () async throws -> [MetadataProvider]
    var search: @Sendable (_ query: String, _ providerID: String) async throws -> [ProviderRecord]
    /// The book fresh from the server, with the edit form (identifiers).
    var loadBook: @Sendable (_ bookID: Int, _ titleHints: [String]) async throws -> BookSnapshot
    var save: @Sendable (_ bookID: Int, _ base: BookMetadata, _ edited: BookMetadata,
                         _ progress: @escaping @Sendable (EditableField, FieldSaveState) -> Void) async -> SaveReport
    var replaceCover: @Sendable (_ bookID: Int, _ titleHints: [String], _ url: String) async throws -> Void
    /// The book's current cover at full size (for its pixel dimensions).
    var currentCover: @Sendable (_ bookID: Int) async throws -> Data
    /// A proposed cover from a provider's public URL.
    var remoteImage: @Sendable (_ url: URL) async throws -> Data

    static func live(client: CWAClient, editor: BookEditor) -> MetadataFetchService {
        MetadataFetchService(
            providers: { try await client.metadataProviders() },
            search: { query, provider in try await client.searchMetadata(query: query, providerID: provider) },
            loadBook: { bookID, hints in try await editor.load(bookID: bookID, titleHints: hints) },
            save: { bookID, base, edited, progress in await editor.save(bookID: bookID, base: base, edited: edited, progress: progress) },
            replaceCover: { bookID, hints, url in _ = try await editor.replaceCover(bookID: bookID, titleHints: hints, source: .url(url)) },
            currentCover: { bookID in try await client.coverData(bookID: bookID, resolution: .original) },
            remoteImage: { url in
                var request = URLRequest(url: url, timeoutInterval: 30)
                request.setValue("image/*", forHTTPHeaderField: "Accept")
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    throw CWAError.server(status: (response as? HTTPURLResponse)?.statusCode ?? 0, message: "The cover could not be loaded.")
                }
                return data
            }
        )
    }

    /// The live service with provider calls answered from `json` (the server's result format),
    /// after a short delay so progress is visible. Providers are the result's sources.
    func stubbingProviders(json: String) -> MetadataFetchService {
        var service = self
        let records = (try? ProviderRecordParser().parse(Data(json.utf8))) ?? []
        var seen: [String] = []
        for record in records where !seen.contains(record.providerID) { seen.append(record.providerID) }
        let names = Dictionary(records.map { ($0.providerID, $0.providerName) }, uniquingKeysWith: { first, _ in first })
        let ids = seen
        service.providers = { ids.map { MetadataProvider(id: $0, name: names[$0] ?? $0, isActive: true, isGloballyEnabled: true) } }
        service.search = { _, provider in
            try await Task.sleep(for: .milliseconds(300))
            return records.filter { $0.providerID == provider }
        }
        service.remoteImage = { _ in throw CWAError.rejected("Covers are not loaded in UI tests.") }
        return service
    }
}

extension LibraryVocabulary {
    /// Names in the local index (authors, tags, series, publishers, languages).
    static func load(from store: LibraryStore) -> LibraryVocabulary {
        func names(_ kind: FacetKind) -> [String] { ((try? store.facetValues(kind)) ?? []).map(\.name) }
        return LibraryVocabulary(authors: names(.author), tags: names(.tag), series: names(.series),
                                 publishers: names(.publisher), languages: names(.language),
                                 accountLocale: try? store.syncValue(SyncStateKey.accountLocale))
    }
}
