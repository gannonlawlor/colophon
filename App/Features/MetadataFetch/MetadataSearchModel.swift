import CWAClient
import Foundation
import LibrarySync
import Observation

/// The book a metadata search is for.
struct MetadataSearchSubject: Sendable, Equatable {
    var bookID: Int
    var title: String
    var authors: [String]
    var isbn: String?

    /// The first author unless it is the placeholder "Unknown".
    var mainAuthor: String? {
        authors.first.flatMap { NameKey.key($0) == "unknown" || $0.isEmpty ? nil : $0 }
    }
}

/// Searches every provider the account has switched on, one request per provider so results
/// show as each one answers and a slow or failing provider never holds up the others. Results
/// are normalised for this library and ranked closest-first.
@MainActor
@Observable
final class MetadataSearchModel {
    enum ProviderState: Equatable {
        case waiting
        case searching
        case done(Int)
        case failed(String)
    }

    /// Quick alternatives to the typed query.
    struct QueryOption: Identifiable, Equatable {
        var id: String { label }
        var label: String
        var query: String
    }

    let subject: MetadataSearchSubject
    var query: String
    private(set) var providers: [MetadataProvider] = []
    private(set) var states: [String: ProviderState] = [:]
    /// Every proposal so far, ranked.
    private(set) var proposals: [MetadataProposal] = []
    /// Providers whose results are shown (all when empty).
    var providerFilter: Set<String> = []
    private(set) var loadError: String?
    private(set) var lastQuery: String?

    private let service: MetadataFetchService
    private let normaliser: ProviderMetadataNormaliser
    private var task: Task<Void, Never>?
    /// Providers asked at the same time.
    static let concurrency = 4

    init(subject: MetadataSearchSubject, service: MetadataFetchService, vocabulary: LibraryVocabulary) {
        self.subject = subject
        self.service = service
        self.normaliser = ProviderMetadataNormaliser(vocabulary: vocabulary)
        self.query = Self.defaultQuery(for: subject)
    }

    static func defaultQuery(for subject: MetadataSearchSubject) -> String {
        [subject.title, subject.mainAuthor].compactMap { $0 }.joined(separator: " ")
    }

    var queryOptions: [QueryOption] {
        var options = [QueryOption(label: "Title and Author", query: Self.defaultQuery(for: subject))]
        if subject.mainAuthor != nil { options.append(QueryOption(label: "Title Only", query: subject.title)) }
        if let isbn = subject.isbn, !isbn.isEmpty { options.append(QueryOption(label: "ISBN \(isbn)", query: isbn)) }
        return options
    }

    /// Providers that are searched (switched on for the account and by the admin).
    var searchable: [MetadataProvider] { providers.filter(\.isSearchable) }

    /// Providers that are switched off and therefore not searched.
    var switchedOff: [MetadataProvider] { providers.filter { !$0.isSearchable } }

    var isSearching: Bool {
        states.values.contains { $0 == .waiting || $0 == .searching }
    }

    var visibleProposals: [MetadataProposal] {
        providerFilter.isEmpty ? proposals : proposals.filter { providerFilter.contains($0.record.providerID) }
    }

    func count(for provider: String) -> Int {
        proposals.filter { $0.record.providerID == provider }.count
    }

    func toggleFilter(_ provider: String) {
        if providerFilter.contains(provider) { providerFilter.remove(provider) } else { providerFilter.insert(provider) }
    }

    /// One line on progress: "3 of 9 providers answered", failures, or the final count.
    var statusText: String {
        let total = searchable.count
        let finished = searchable.filter { if case .done = states[$0.id] { true } else if case .failed = states[$0.id] { true } else { false } }.count
        let failed = searchable.filter { if case .failed = states[$0.id] { true } else { false } }.count
        if loadError != nil { return "" }
        if isSearching { return "Searching… \(finished) of \(total) providers answered" }
        guard lastQuery != nil else { return "" }
        var text = proposals.count == 1 ? "1 result" : "\(proposals.count) results"
        if failed > 0 { text += " · \(failed) \(failed == 1 ? "provider" : "providers") did not answer" }
        return text
    }

    // MARK: - Searching

    /// Starts a search for the current query, replacing a running one.
    func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        task?.cancel()
        lastQuery = text
        proposals = []
        loadError = nil
        task = Task { await run(text) }
    }

    func search(_ option: QueryOption) {
        query = option.query
        search()
    }

    func cancel() {
        task?.cancel()
        task = nil
        for (id, state) in states where state == .waiting || state == .searching { states[id] = .failed("Cancelled") }
    }

    private func run(_ text: String) async {
        if providers.isEmpty {
            do {
                providers = try await service.providers()
            } catch is CancellationError {
                return
            } catch {
                loadError = "The providers could not be loaded. \(AppModel.message(for: error))"
                return
            }
        }
        let targets = searchable
        guard !targets.isEmpty else {
            loadError = "Every metadata provider is switched off for this account on the server."
            return
        }
        for provider in targets { states[provider.id] = .waiting }
        let service = self.service
        await withTaskGroup(of: (String, Result<[ProviderRecord], any Error>).self) { group in
            var next = 0
            let startNext = { @MainActor (group: inout TaskGroup<(String, Result<[ProviderRecord], any Error>)>) in
                guard next < targets.count else { return }
                let provider = targets[next]
                next += 1
                self.states[provider.id] = .searching
                group.addTask { await Self.answer(from: provider.id, to: text, service: service) }
            }
            for _ in 0..<Self.concurrency { startNext(&group) }
            while let (provider, result) = await group.next() {
                guard !Task.isCancelled, lastQuery == text else { group.cancelAll(); return }
                switch result {
                case .success(let records):
                    states[provider] = .done(records.count)
                    merge(records)
                case .failure(let error):
                    states[provider] = .failed(error is CancellationError ? "Cancelled" : AppModel.message(for: error))
                }
                startNext(&group)
            }
        }
    }

    /// One provider's answer, as the search's task group collects it.
    ///
    /// Keep this a function that builds its result after the call. Written inline in the child
    /// task as `do { return (id, .success(try await …)) } catch { return (id, .failure(error)) }`,
    /// Swift 6.4.2 loses the result in optimised builds: `group.next()` then returns nil with
    /// providers still running, the group is torn down, and the app aborts ("Pure virtual
    /// function called") when the next provider answers. Debug builds are not affected;
    /// `make test-optimized` covers it.
    private nonisolated static func answer(
        from providerID: String, to query: String, service: MetadataFetchService
    ) async -> (String, Result<[ProviderRecord], any Error>) {
        let result: Result<[ProviderRecord], any Error>
        do { result = .success(try await service.search(query, providerID)) } catch { result = .failure(error) }
        return (providerID, result)
    }

    private func merge(_ records: [ProviderRecord]) {
        let new = records.map(normaliser.proposal(from:))
        proposals = ProviderRanking.rank(proposals + new, title: subject.title, authors: subject.authors)
    }
}
