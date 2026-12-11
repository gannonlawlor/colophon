import CWAClient
import Foundation
import LibrarySync
import Observation
import os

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

/// Searches the providers the account has switched on and the user has not skipped
/// (`ProviderChoice`), one request per provider so results show as each one answers and a slow
/// or failing provider never holds up the others. Results are normalised for this library and
/// ranked closest-first, or by the user's provider order when there is one.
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
    /// How long each provider took to answer in the last search.
    private(set) var seconds: [String: Double] = [:]
    /// When the last search started, and how long it ran once every provider had answered.
    private(set) var searchStarted: Date?
    private(set) var searchSeconds: Double?

    /// Which providers are asked and in which order (the same for every book).
    private(set) var choice: ProviderChoice
    private let preferences: MetadataProviderPreferences?
    private let service: MetadataFetchService
    private let normaliser: ProviderMetadataNormaliser
    private var task: Task<Void, Never>?
    /// Providers asked at the same time.
    static let concurrency = 4
    /// Console: subsystem `com.jackabee.colophon`, category `MetadataFetch`. Written at `notice`
    /// and above so the lines are kept on the device. The query is logged in the clear: it is
    /// the book's title and author, and without it a failed search cannot be traced.
    private let logger = Logger(subsystem: "com.jackabee.colophon", category: "MetadataFetch")

    /// - Parameter preferences: where the provider choice is kept; `nil` keeps it for this search only.
    init(subject: MetadataSearchSubject, service: MetadataFetchService, vocabulary: LibraryVocabulary,
         preferences: MetadataProviderPreferences? = nil) {
        self.subject = subject
        self.service = service
        self.preferences = preferences
        self.choice = preferences?.choice ?? ProviderChoice()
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

    /// Providers that are searched: switched on for the account and by the admin, and not
    /// skipped in the app; in the user's order.
    var searchable: [MetadataProvider] { choice.asked(providers) }

    /// Providers the user chose not to ask (they are on for the server).
    var skipped: [MetadataProvider] { choice.arranged(providers.filter(\.isSearchable)).filter { choice.skipped.contains($0.id) } }

    /// Providers that are switched off on the server and therefore not searched.
    var switchedOff: [MetadataProvider] { providers.filter { !$0.isSearchable } }

    /// The server's providers when last loaded (from the preferences before this search has them).
    var knownProviders: [MetadataProvider] { providers.isEmpty ? (preferences?.known ?? []) : providers }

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
        states = [:]
        lastQuery = text
        proposals = []
        loadError = nil
        seconds = [:]
        searchStarted = Date()
        searchSeconds = nil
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

    // MARK: - Provider choice

    /// Takes a new choice (and stores it). A newly asked provider starts the search again; a
    /// provider that is no longer asked loses its results; a new order re-sorts what is shown.
    func setChoice(_ new: ProviderChoice) {
        guard new != choice else { return }
        let before = Set(searchable.map(\.id))
        choice = new
        preferences?.choice = new
        let after = Set(searchable.map(\.id))
        logger.notice("Provider choice changed: order \(new.order.joined(separator: ", "), privacy: .public); skipped \(new.skipped.sorted().joined(separator: ", "), privacy: .public)")
        providerFilter.formIntersection(after)
        guard lastQuery != nil else { return }
        if isSearching || loadError != nil || after.isEmpty || !after.isSubset(of: before) {
            search()
        } else {
            for id in before.subtracting(after) {
                states[id] = nil
                seconds[id] = nil
            }
            proposals = rank(proposals.filter { after.contains($0.record.providerID) })
        }
    }

    private func rank(_ list: [MetadataProposal]) -> [MetadataProposal] {
        ProviderRanking.rank(list, title: subject.title, authors: subject.authors, providerOrder: choice.hasOrder ? searchable.map(\.id) : [])
    }

    private func run(_ text: String) async {
        let clock = ContinuousClock()
        let started = clock.now
        let bookID = subject.bookID
        if providers.isEmpty {
            do {
                providers = try await service.providers()
                preferences?.known = providers
            } catch is CancellationError {
                return
            } catch {
                logger.error("Book \(bookID, privacy: .public): the provider list could not be loaded: \(LogSafe.error(error), privacy: .public) (\(String(describing: error), privacy: .private))")
                loadError = "The providers could not be loaded. \(AppModel.message(for: error))"
                return
            }
        }
        guard !Task.isCancelled else { return }
        let targets = searchable
        logger.notice("""
            Book \(bookID, privacy: .public): searching for “\(text, privacy: .private(mask: .hash))”. \
            Asking \(targets.isEmpty ? "none" : targets.map(\.id).joined(separator: ", "), privacy: .public); \
            skipped in the app: \(self.skipped.isEmpty ? "none" : self.skipped.map(\.id).joined(separator: ", "), privacy: .public); \
            switched off on the server: \(self.switchedOff.isEmpty ? "none" : self.switchedOff.map(\.id).joined(separator: ", "), privacy: .public)
            """)
        guard !targets.isEmpty else {
            if providers.contains(where: \.isSearchable) {
                logger.error("Book \(bookID, privacy: .public): every provider is skipped in the app")
                loadError = "Every metadata provider is switched off in Colophon. Turn one on under Providers."
            } else {
                logger.error("Book \(bookID, privacy: .public): every provider is switched off for this account")
                loadError = "Every metadata provider is switched off for this account on the server."
            }
            return
        }
        states = [:]
        for provider in targets { states[provider.id] = .waiting }
        let service = self.service
        await withTaskGroup(of: ProviderAnswer.self) { group in
            var next = 0
            let startNext = { @MainActor (group: inout TaskGroup<ProviderAnswer>) in
                guard next < targets.count else { return }
                let provider = targets[next]
                next += 1
                self.states[provider.id] = .searching
                group.addTask { await Self.answer(from: provider.id, to: text, service: service) }
            }
            for _ in 0..<(choice.hasOrder ? 1 : Self.concurrency) { startNext(&group) }
            while let answer = await group.next() {
                guard !Task.isCancelled, lastQuery == text else {
                    logger.notice("Book \(bookID, privacy: .public): search for “\(text, privacy: .private(mask: .hash))” stopped (closed or replaced)")
                    group.cancelAll()
                    return
                }
                let provider = answer.providerID
                seconds[provider] = answer.seconds
                switch answer.result {
                case .success(let records):
                    states[provider] = .done(records.count)
                    merge(records)
                    logger.notice("\(provider, privacy: .public): \(records.count, privacy: .public) results in \(Self.secondsText(answer.seconds), privacy: .public)")
                case .failure(let error):
                    states[provider] = .failed(error is CancellationError ? "Cancelled" : AppModel.message(for: error))
                    logger.error("\(provider, privacy: .public): failed after \(Self.secondsText(answer.seconds), privacy: .public): \(LogSafe.error(error), privacy: .public) (\(String(describing: error), privacy: .private))")
                }
                startNext(&group)
            }
        }
        guard !Task.isCancelled, lastQuery == text else { return }
        let elapsed = Self.seconds(started.duration(to: clock.now))
        searchSeconds = elapsed
        let empty = targets.filter { states[$0.id] == .done(0) }.map(\.id)
        let failed = targets.filter { if case .failed = states[$0.id] { true } else { false } }.map(\.id)
        let list = { (ids: [String]) in ids.isEmpty ? "none" : ids.joined(separator: ", ") }
        logger.notice("""
            Book \(bookID, privacy: .public): \(self.proposals.count, privacy: .public) results from \
            \(targets.count - empty.count - failed.count, privacy: .public) of \(targets.count, privacy: .public) \
            providers in \(Self.secondsText(elapsed), privacy: .public). \
            No results: \(list(empty), privacy: .public); \
            failed: \(list(failed), privacy: .public)
            """)
    }

    /// One provider's answer and how long it took.
    private struct ProviderAnswer: Sendable {
        var providerID: String
        var result: Result<[ProviderRecord], any Error>
        var seconds: Double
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
    ) async -> ProviderAnswer {
        let clock = ContinuousClock()
        let started = clock.now
        let result: Result<[ProviderRecord], any Error>
        do { result = .success(try await service.search(query, providerID)) } catch { result = .failure(error) }
        return ProviderAnswer(providerID: providerID, result: result, seconds: seconds(started.duration(to: clock.now)))
    }

    private nonisolated static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// "5.6 s"
    nonisolated static func secondsText(_ seconds: Double) -> String {
        String(format: "%.1f s", locale: Locale(identifier: "en_US_POSIX"), seconds)
    }

    // MARK: - Details

    /// One provider's line in Search Details: what it did and how long it took.
    struct ProviderDetail: Identifiable, Equatable {
        var id: String
        var name: String
        var outcome: String
        var isFailure: Bool
    }

    /// Every searched provider in the order it is asked, then the ones that were not asked.
    var details: [ProviderDetail] {
        searchable.map { provider in
            let time = seconds[provider.id].map(Self.secondsText)
            let (outcome, isFailure): (String, Bool) = switch states[provider.id] {
            case .waiting, nil: ("Waiting", false)
            case .searching: ("Searching…", false)
            case .done(0): (["No results", time].compactMap { $0 }.joined(separator: " · "), false)
            case .done(let count): (["\(count) \(count == 1 ? "result" : "results")", time].compactMap { $0 }.joined(separator: " · "), false)
            case .failed(let message): ("Failed\(time.map { " after \($0)" } ?? ""): \(message)", true)
            }
            return ProviderDetail(id: provider.id, name: provider.name, outcome: outcome, isFailure: isFailure)
        } + skipped.map {
            ProviderDetail(id: $0.id, name: $0.name, outcome: "Not asked: switched off in Colophon", isFailure: false)
        } + switchedOff.map {
            ProviderDetail(id: $0.id, name: $0.name, outcome: "Not asked: switched off on the server", isFailure: false)
        }
    }

    /// Why "no results" may not mean "no match": the server hides its providers' failures.
    static let detailsNote = "The server reports a provider that failed on its side (blocked, rate-limited, or missing "
        + "its key) as “no results”, so Colophon cannot tell the two apart. The reason is in the Calibre-Web "
        + "Automated log, on lines from cps.metadata_provider."

    /// The last search as text, to copy or send.
    var detailsText: String {
        var lines = ["Colophon Fetch Metadata"]
        if let searchStarted { lines.append(searchStarted.formatted(.iso8601)) }
        lines.append("Book \(subject.bookID): \(subject.title) / \(subject.authors.joined(separator: " & "))")
        lines.append("Query: \(lastQuery ?? query)")
        if let loadError { lines.append("Error: \(loadError)") }
        lines += details.map { "\($0.name) (\($0.id)): \($0.outcome)" }
        var total = "Total: \(proposals.count) \(proposals.count == 1 ? "result" : "results")"
        if let searchSeconds { total += " in \(Self.secondsText(searchSeconds))" } else if isSearching { total += " so far" }
        lines.append(total)
        return lines.joined(separator: "\n")
    }

    private func merge(_ records: [ProviderRecord]) {
        proposals = rank(proposals + records.map(normaliser.proposal(from:)))
    }
}
