import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import Testing
@testable import Colophon

final class FetchRecorder: @unchecked Sendable {
    let lock = NSLock()
    var queries: [(String, String)] = []
    var saved: [(BookMetadata, BookMetadata)] = []
    var covers: [String] = []
    var events: [String] = []
}

@Suite("fetch metadata")
@MainActor
struct MetadataFetchTests {
    nonisolated static let book = BookMetadata(
        title: "Emma", titleSort: "Emma", authors: ["Jane Austen"], authorSort: "Austen, Jane",
        tags: [], languages: ["English"], identifiers: [BookIdentifier(type: "isbn", value: "1")]
    )

    nonisolated static let record = ProviderRecord(
        id: "google:1", providerID: "google", providerName: "Google", title: "Emma", authors: ["Jane Austen"],
        description: "A novel about youthful hubris.", publisher: "Penguin", publishedDate: "2003-04-01",
        tags: ["Fiction", "Classics"], identifiers: ["isbn": "2", "goodreads": "5"], coverURL: "https://example.com/c.jpg?utm_source=x"
    )

    nonisolated static func service(_ recorder: FetchRecorder, records: [String: [ProviderRecord]] = ["google": [record]],
                                    failing: Set<String> = [], providers: [MetadataProvider]? = nil,
                                    saveReport: @escaping @Sendable (BookMetadata, BookMetadata) -> SaveReport = { _, _ in SaveReport() }) -> MetadataFetchService {
        let list = providers ?? records.keys.sorted().map { MetadataProvider(id: $0, name: $0.capitalized, isActive: true, isGloballyEnabled: true) }
            + failing.sorted().map { MetadataProvider(id: $0, name: $0.capitalized, isActive: true, isGloballyEnabled: true) }
        return MetadataFetchService(
            providers: { list },
            search: { query, provider in
                recorder.lock.withLock { recorder.queries.append((query, provider)) }
                if failing.contains(provider) { throw CWAError.server(status: 500, message: "Provider down") }
                return records[provider] ?? []
            },
            loadBook: { _, _ in MetadataEditorTests.snapshot(book) },
            save: { _, base, edited, progress in
                recorder.lock.withLock {
                    recorder.saved.append((base, edited))
                    recorder.events.append("save")
                }
                let report = saveReport(base, edited)
                for (field, state) in report.fields { progress(field, state) }
                return report
            },
            replaceCover: { _, _, url in
                recorder.lock.withLock {
                    recorder.covers.append(url)
                    recorder.events.append("cover")
                }
            },
            currentCover: { _ in Data() }
        )
    }

    static let subject = MetadataSearchSubject(bookID: 7, title: "Emma", authors: ["Jane Austen"], isbn: "9780141439587")

    // MARK: - Search

    @Test func queryAndAlternatives() {
        let model = MetadataSearchModel(subject: Self.subject, service: Self.service(FetchRecorder()), vocabulary: LibraryVocabulary())
        #expect(model.query == "Emma Jane Austen")
        #expect(model.queryOptions.map(\.query) == ["Emma Jane Austen", "Emma", "9780141439587"])
        let unknown = MetadataSearchModel(subject: MetadataSearchSubject(bookID: 1, title: "Notes", authors: ["Unknown"]),
                                          service: Self.service(FetchRecorder()), vocabulary: LibraryVocabulary())
        #expect(unknown.query == "Notes", "the placeholder author is left out")
        #expect(unknown.queryOptions.count == 1)
    }

    @Test func searchesEachActiveProviderAndKeepsPartialResults() async {
        let recorder = FetchRecorder()
        let other = ProviderRecord(id: "kobo:9", providerID: "kobo", providerName: "Kobo", title: "Emma: A Graphic Novel", authors: ["Someone Else"])
        let providers = [
            MetadataProvider(id: "google", name: "Google", isActive: true, isGloballyEnabled: true),
            MetadataProvider(id: "kobo", name: "Kobo", isActive: true, isGloballyEnabled: true),
            MetadataProvider(id: "dnb", name: "DNB", isActive: true, isGloballyEnabled: true),
            MetadataProvider(id: "amazon", name: "Amazon", isActive: false, isGloballyEnabled: true),
        ]
        let service = Self.service(recorder, records: ["google": [Self.record], "kobo": [other]], failing: ["dnb"], providers: providers)
        let model = MetadataSearchModel(subject: Self.subject, service: service, vocabulary: LibraryVocabulary())
        model.search()
        await waitUntil { model.states.count == 3 && !model.isSearching }
        let asked = Set(recorder.lock.withLock { recorder.queries.map(\.1) })
        #expect(asked == ["google", "kobo", "dnb"], "switched-off providers are not asked")
        #expect(model.switchedOff.map(\.id) == ["amazon"])
        #expect(model.proposals.map(\.id) == ["google:1", "kobo:9"], "closest title and author first")
        let dnbFailed = if case .failed = model.states["dnb"] { true } else { false }
        #expect(dnbFailed)
        #expect(model.statusText.contains("2 results"))
        #expect(model.statusText.contains("1 provider did not answer"))
        model.toggleFilter("kobo")
        #expect(model.visibleProposals.map(\.id) == ["kobo:9"])
        #expect(model.count(for: "google") == 1)
    }

    @Test func detailsSayWhatEachProviderAnswered() async {
        let providers = [
            MetadataProvider(id: "google", name: "Google", isActive: true, isGloballyEnabled: true),
            MetadataProvider(id: "kobo", name: "Kobo", isActive: true, isGloballyEnabled: true),
            MetadataProvider(id: "dnb", name: "DNB", isActive: true, isGloballyEnabled: true),
            MetadataProvider(id: "amazon", name: "Amazon", isActive: false, isGloballyEnabled: true),
        ]
        let service = Self.service(FetchRecorder(), records: ["google": [Self.record], "kobo": []], failing: ["dnb"], providers: providers)
        let model = MetadataSearchModel(subject: Self.subject, service: service, vocabulary: LibraryVocabulary())
        #expect(model.details.isEmpty, "nothing before the providers are known")
        model.search()
        await waitUntil { model.searchSeconds != nil }
        let details = Dictionary(uniqueKeysWithValues: model.details.map { ($0.id, $0) })
        #expect(model.details.map(\.id) == ["google", "kobo", "dnb", "amazon"], "the server's order, then the ones not asked")
        #expect(details["google"]?.outcome.hasPrefix("1 result · ") == true)
        #expect(details["kobo"]?.outcome.hasPrefix("No results · ") == true)
        #expect(details["dnb"]?.outcome.hasPrefix("Failed after ") == true)
        #expect(details["dnb"]?.outcome.hasSuffix("Provider down") == true)
        #expect(details["dnb"]?.isFailure == true)
        #expect(details["kobo"]?.isFailure == false, "the server reports its own failures as no results")
        #expect(details["amazon"]?.outcome == "Not asked: switched off on the server")
        #expect(Set(model.seconds.keys) == ["google", "kobo", "dnb"])
        let text = model.detailsText
        #expect(text.contains("Book 7: Emma / Jane Austen"))
        #expect(text.contains("Query: Emma Jane Austen"))
        #expect(text.contains("Kobo (kobo): No results"))
        #expect(text.contains("DNB (dnb): Failed after"))
        #expect(text.contains("Total: 1 result in "))
        #expect(MetadataSearchModel.secondsText(5.64) == "5.6 s")
    }

    // MARK: - Provider choice

    static let fourProviders = [
        MetadataProvider(id: "amazon", name: "Amazon", isActive: false, isGloballyEnabled: true),
        MetadataProvider(id: "dnb", name: "DNB", isActive: true, isGloballyEnabled: true),
        MetadataProvider(id: "google", name: "Google", isActive: true, isGloballyEnabled: true),
        MetadataProvider(id: "kobo", name: "Kobo", isActive: true, isGloballyEnabled: true),
    ]

    @Test func aProviderChoiceOrdersAndSkips() {
        var choice = ProviderChoice()
        #expect(!choice.hasOrder)
        #expect(choice.asked(Self.fourProviders).map(\.id) == ["dnb", "google", "kobo"], "the server's order, without the ones it has off")
        // Drag Kobo (third of the three the server searches) to the top.
        choice.move(Self.fourProviders.filter(\.isSearchable), from: IndexSet(integer: 2), to: 0)
        #expect(choice.order == ["kobo", "dnb", "google"])
        choice.setAsked("dnb", false)
        #expect(choice.asked(Self.fourProviders).map(\.id) == ["kobo", "google"])
        #expect(choice.arranged(Self.fourProviders.filter(\.isSearchable)).map(\.id) == ["kobo", "dnb", "google"], "a skipped provider keeps its place")
        // A provider the order does not know yet goes last.
        let newcomer = MetadataProvider(id: "ibdb", name: "IBDb", isActive: true, isGloballyEnabled: true)
        #expect(choice.asked([newcomer] + Self.fourProviders).map(\.id) == ["kobo", "google", "ibdb"])
        choice.setAsked("dnb", true)
        #expect(choice.skipped.isEmpty)
    }

    @Test func theChoiceDecidesWhoIsAskedAndWhoseResultsComeFirst() async throws {
        let suite = "colophon-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = MetadataProviderPreferences(defaults: defaults)
        #expect(preferences.choice.order == ["ibdb"])
        preferences.choice = ProviderChoice(order: ["kobo", "google", "dnb"], skipped: ["dnb"])

        let recorder = FetchRecorder()
        let other = ProviderRecord(id: "kobo:9", providerID: "kobo", providerName: "Kobo", title: "Emma: A Graphic Novel", authors: ["Someone Else"])
        let late = ProviderRecord(id: "dnb:3", providerID: "dnb", providerName: "DNB", title: "Emma", authors: ["Jane Austen"])
        let service = Self.service(recorder, records: ["google": [Self.record], "kobo": [other], "dnb": [late]], providers: Self.fourProviders)
        let model = MetadataSearchModel(subject: Self.subject, service: service, vocabulary: LibraryVocabulary(), preferences: preferences)
        model.search()
        await waitUntil { model.searchSeconds != nil }
        #expect(recorder.lock.withLock { recorder.queries.map(\.1) } == ["kobo", "google"], "the skipped provider is not asked")
        #expect(model.searchable.map(\.id) == ["kobo", "google"])
        #expect(model.proposals.map(\.id) == ["kobo:9", "google:1"], "the higher provider first, although Google's is the closer match")
        #expect(model.details.map(\.id) == ["kobo", "google", "dnb", "amazon"])
        #expect(model.details.first { $0.id == "dnb" }?.outcome == "Not asked: switched off in Colophon")
        #expect(preferences.known.map(\.id) == ["amazon", "dnb", "google", "kobo"], "remembered for Settings")
        #expect(preferences.known.first { $0.id == "amazon" }?.isSearchable == false)

        // Skipping one more only drops its results.
        var choice = model.choice
        choice.setAsked("kobo", false)
        model.setChoice(choice)
        #expect(model.proposals.map(\.id) == ["google:1"])
        #expect(recorder.lock.withLock { recorder.queries.count } == 2, "nothing is asked again")
        #expect(preferences.choice == choice, "stored for the next book")

        // Asking a provider that was skipped searches again.
        choice.skipped = []
        model.setChoice(choice)
        await waitUntil { model.searchSeconds != nil && model.proposals.count == 3 }
        #expect(model.proposals.map(\.id) == ["kobo:9", "google:1", "dnb:3"])

        // Without an order, the closest match is first whichever provider it is from.
        choice.order = []
        model.setChoice(choice)
        #expect(model.proposals.last?.id == "kobo:9")

        // Another book starts from the same choice.
        preferences.choice = ProviderChoice(order: ["google"], skipped: ["kobo", "dnb"])
        let next = MetadataSearchModel(subject: Self.subject, service: service, vocabulary: LibraryVocabulary(), preferences: preferences)
        #expect(next.choice.skipped == ["kobo", "dnb"])
        #expect(next.knownProviders.count == 4, "the providers screen can open before the first search")
    }

    @Test func everyProviderSkippedIsExplained() async {
        var model = MetadataSearchModel(subject: Self.subject, service: Self.service(FetchRecorder()), vocabulary: LibraryVocabulary())
        model.setChoice(ProviderChoice(skipped: ["google"]))
        model.search()
        await waitUntil { model.loadError != nil }
        #expect(model.loadError?.contains("switched off in Colophon") == true)
        model.setChoice(ProviderChoice())
        await waitUntil { model.searchSeconds != nil }
        #expect(model.loadError == nil)
        #expect(model.proposals.count == 1)
        model = MetadataSearchModel(subject: Self.subject, service: Self.service(FetchRecorder()), vocabulary: LibraryVocabulary())
        #expect(model.choice == ProviderChoice())
    }

    @Test func noProviderSwitchedOnIsExplained() async {
        let providers = [MetadataProvider(id: "google", name: "Google", isActive: false, isGloballyEnabled: true)]
        let model = MetadataSearchModel(subject: Self.subject, service: Self.service(FetchRecorder(), providers: providers),
                                        vocabulary: LibraryVocabulary())
        model.search()
        await waitUntil { model.loadError != nil }
        #expect(model.loadError?.contains("switched off") == true)
    }

    // MARK: - Comparison

    func comparisonModel(_ recorder: FetchRecorder, saveReport: @escaping @Sendable (BookMetadata, BookMetadata) -> SaveReport = { _, _ in SaveReport() }) async -> ProposalComparisonModel {
        let normaliser = ProviderMetadataNormaliser(vocabulary: LibraryVocabulary(tags: ["Classics"]))
        let model = ProposalComparisonModel(subject: Self.subject, proposal: normaliser.proposal(from: Self.record),
                                            service: Self.service(recorder, saveReport: saveReport),
                                            images: ProviderImageGate(fetcher: ProviderImageFetcher(diskCacheName: nil), defaults: freshDefaults()),
                                            vocabulary: LibraryVocabulary(tags: ["Classics"]), canEdit: true)
        await model.load()
        return model
    }

    @Test func defaultsFillEmptyFieldsOnly() async throws {
        let model = await comparisonModel(FetchRecorder())
        #expect(model.loadState == .loaded)
        let comparison = try #require(model.comparison)
        #expect(comparison.row(.publisher)?.isOn == true, "empty now")
        #expect(comparison.row(.description)?.isOn == true, "empty now")
        #expect(comparison.row(.cover)?.isOn == false, "the book has a cover")
        #expect(comparison.identicalRows.map(\.field).contains(.title))
        let identifiers = try #require(comparison.row(.identifiers))
        #expect(identifiers.items.first { $0.id == "goodreads" }?.isOn == true)
        #expect(identifiers.items.first { $0.id == "isbn" }?.isOn == false, "replacing a value is opt-in")
        #expect(model.currentCover.isLoading == false)
        #expect(model.canApply)
    }

    /// Regression: the proposed description was shown as HTML source ("<div><span>Written…").
    /// It is rendered like book detail, and the value that would be saved is the HTML unchanged.
    @Test func descriptionsAreRenderedNotShownAsMarkup() async throws {
        let html = "<div> \n<span>Written between 1895 and 1897, <b>The War of the Worlds</b> is …</span></div>"
        let record = ProviderRecord(id: "amazon:1", providerID: "amazon", providerName: "Amazon", title: "Emma",
                                    authors: ["Jane Austen"], description: html)
        let recorder = FetchRecorder()
        let normaliser = ProviderMetadataNormaliser(vocabulary: LibraryVocabulary(tags: []))
        let proposal = normaliser.proposal(from: record)
        let model = ProposalComparisonModel(subject: Self.subject, proposal: proposal,
                                            service: Self.service(recorder, records: ["amazon": [record]]),
                                            images: ProviderImageGate(fetcher: ProviderImageFetcher(diskCacheName: nil), defaults: freshDefaults()),
                                            vocabulary: LibraryVocabulary(tags: []), canEdit: true)
        await model.load()
        let row = try #require(model.comparison?.row(.description))
        let shown = String(model.renderedDescription(row.proposed).characters)
        #expect(shown.hasPrefix("Written between 1895 and 1897"), "\(shown)")
        #expect(!shown.contains("<"), "no markup on screen: \(shown)")
        #expect(!shown.contains("&"), "no entities on screen: \(shown)")
        #expect(String(model.renderedDescription(row.current).characters).isEmpty, "the book has no description")
        // The value that is saved is untouched by the display.
        #expect(row.proposed == proposal.description)
        #expect(model.comparison?.edited.comments == proposal.description, "chosen by default (empty now)")
    }

    @Test func applyAndSaveSendsOnlyTheChosenFieldsThenTheCover() async throws {
        let recorder = FetchRecorder()
        let model = await comparisonModel(recorder) { base, edited in
            SaveReport(fields: Dictionary(uniqueKeysWithValues: EditableField.changes(from: base, to: edited).map { ($0, .saved) }))
        }
        model.set(.description, on: false)
        model.set(.cover, on: true)
        await model.applyAndSave()
        let (base, edited) = try #require(recorder.lock.withLock { recorder.saved.first })
        #expect(base == Self.book, "the fresh base from the server")
        #expect(edited.publisher == "Penguin")
        #expect(edited.comments == nil, "switched off")
        #expect(edited.tags.contains("Classics"))
        #expect(edited.identifiers.contains(BookIdentifier(type: "goodreads", value: "5")))
        #expect(edited.identifiers.contains(BookIdentifier(type: "isbn", value: "1")), "kept")
        #expect(edited.title == "Emma")
        let events = recorder.lock.withLock { recorder.events }
        #expect(events == ["save", "cover"], "the cover goes after the fields")
        #expect(recorder.lock.withLock { recorder.covers } == ["https://example.com/c.jpg"], "tracking removed")
        #expect(model.fieldStates[.publisher] == .saved)
        #expect(model.fieldStates[.cover] == .saved)
        guard case .finished(let allSaved, _) = model.applyState else {
            Issue.record("not finished")
            return
        }
        #expect(allSaved)
    }

    @Test func aRefusedFieldIsReportedNotHidden() async {
        let recorder = FetchRecorder()
        let model = await comparisonModel(recorder) { base, edited in
            var fields = Dictionary(uniqueKeysWithValues: EditableField.changes(from: base, to: edited).map { ($0, FieldSaveState.saved) })
            fields[.publisher] = .failed("Refused to protect the data")
            return SaveReport(fields: fields)
        }
        await model.applyAndSave()
        #expect(model.fieldStates[.publisher] == .failed("Refused to protect the data"))
        guard case .finished(let allSaved, let summary) = model.applyState else {
            Issue.record("not finished")
            return
        }
        #expect(!allSaved)
        #expect(summary.contains("Publisher"))
    }

    // MARK: - Apply and Review

    @Test func reviewPutsTheChoicesIntoTheEditorDraft() async throws {
        let recorder = FetchRecorder()
        let comparison = await comparisonModel(recorder)
        comparison.set(.cover, on: true)
        let reviewed = try #require(comparison.reviewed)

        let editorService = MetadataEditorService(
            load: { _, _ in MetadataEditorTests.snapshot(Self.book) },
            save: { _, base, edited, _, _, _ in
                recorder.lock.withLock { recorder.events.append("editor-save") }
                return SaveReport(fields: Dictionary(uniqueKeysWithValues: EditableField.changes(from: base, to: edited).map { ($0, .saved) }))
            },
            replaceCover: { _, _, url in
                recorder.lock.withLock {
                    recorder.covers.append(url)
                    recorder.events.append("editor-cover")
                }
            }
        )
        let editor = MetadataEditorViewModel(bookID: 7, titleHint: "Emma", service: editorService, vocabulary: EditorVocabulary())
        editor.reviewOnLoad = reviewed
        await editor.load()
        #expect(editor.draft.publisher == "Penguin")
        #expect(editor.descriptionText.contains("youthful hubris"))
        #expect(editor.changes.contains(.comments))
        #expect(editor.pendingCover?.url == "https://example.com/c.jpg")
        #expect(editor.appliedProvider == "Google")
        #expect(editor.canSave)
        let closed = await editor.save()
        #expect(closed)
        #expect(recorder.lock.withLock { recorder.events } == ["editor-save", "editor-cover"])
        #expect(editor.pendingCover == nil)
        #expect(editor.coverState == .saved)
    }

    @Test func aCoverAloneCanBeSaved() async throws {
        let recorder = FetchRecorder()
        let comparison = await comparisonModel(recorder)
        comparison.comparison?.setAll(false)
        comparison.set(.cover, on: true)
        let reviewed = try #require(comparison.reviewed)
        let editorService = MetadataEditorService(
            load: { _, _ in MetadataEditorTests.snapshot(Self.book) },
            save: { _, _, _, _, _, _ in
                recorder.lock.withLock { recorder.events.append("editor-save") }
                return SaveReport()
            },
            replaceCover: { _, _, _ in throw CWAError.rejected("Cover too small") }
        )
        let editor = MetadataEditorViewModel(bookID: 7, titleHint: "Emma", service: editorService, vocabulary: EditorVocabulary())
        await editor.load()
        editor.apply(reviewed)
        #expect(editor.changes.isEmpty)
        #expect(editor.hasChanges)
        let closed = await editor.save()
        #expect(!closed, "a failed cover keeps the editor open")
        #expect(recorder.lock.withLock { recorder.events }.isEmpty, "no metadata save without metadata changes")
        #expect(editor.saveSummary?.contains("Cover not saved") == true)
        #expect(editor.pendingCover != nil, "kept for another try")
    }
}
