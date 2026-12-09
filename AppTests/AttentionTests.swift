import Foundation
import LibraryStore
import Testing
@testable import Colophon

@Suite("needs attention")
@MainActor
struct AttentionAppTests {
    static func book(_ id: Int, cover: Bool, added: TimeInterval) -> BookInput {
        BookInput(id: id, uuid: "u\(id)", title: "Book \(id)", titleSort: "Book \(id)", authors: ["A. Writer"], authorSort: "Writer, A.",
                  tags: ["Fiction"], languages: ["English"], comments: "Text.", hasCover: cover,
                  dateAdded: Date(timeIntervalSince1970: added))
    }

    func store() throws -> LibraryStore {
        let store = try LibraryStore.inMemory()
        _ = try store.upsertBooks([
            Self.book(1, cover: false, added: 100),
            Self.book(2, cover: false, added: 300),
            Self.book(3, cover: true, added: 200),
            Self.book(4, cover: false, added: 400),
        ])
        return store
    }

    @Test func flowSkipsDismissesAndAdvancesWhenFixed() async throws {
        let store = try store()
        let model = AttentionFixModel(rule: .noCover, store: store, archived: .hide)
        let task = Task { await model.run() }
        defer { task.cancel() }
        await waitUntil { model.hasLoaded }
        #expect(model.queue == [4, 2, 1], "newest first")
        #expect(model.current == 4)

        model.skip()
        #expect(model.current == 2)

        // Fixed elsewhere (a cover arrives through a save or a sync): the flow moves on.
        _ = try store.upsertBooks([Self.book(2, cover: true, added: 300)])
        await waitUntil { model.current == 1 }
        #expect(model.fixed == [2])
        #expect(model.lastFixed == 2)

        model.dismiss()
        await waitUntil { model.isFinished }
        #expect(model.dismissed == [1])
        #expect(model.fixed == [2], "a dismissal is not a fix")
        #expect(model.progressText == "0 left · 1 fixed · 1 dismissed · 1 skipped")
        let counts = try store.attentionCounts([.noCover])[.noCover]
        #expect(counts == AttentionCount(matching: 1, dismissed: 1), "the skipped book stays open")

        model.revisitSkipped()
        #expect(model.current == 4)
    }

    @Test func booksThatStartMatchingJoinTheEnd() async throws {
        let store = try store()
        let model = AttentionFixModel(rule: .noCover, store: store, archived: .hide)
        let task = Task { await model.run() }
        defer { task.cancel() }
        await waitUntil { model.hasLoaded }
        _ = try store.upsertBooks([Self.book(5, cover: false, added: 500)])
        await waitUntil { model.queue.count == 4 }
        #expect(model.queue == [4, 2, 1, 5])
        #expect(model.current == 4, "the current book does not change")
    }

    @Test func preferencesPersistPerRule() throws {
        let defaults = try #require(UserDefaults(suiteName: "attention-\(UUID().uuidString)"))
        let settings = AttentionSettings(defaults: defaults)
        #expect(settings.isEnabled(.noCover))
        #expect(!settings.isEnabled(.noSeries), "off by default: many books are standalone")
        settings.setEnabled(.noCover, false)
        settings.setEnabled(.noSeries, true)
        settings.includesArchived = true
        let reloaded = AttentionSettings(defaults: defaults)
        #expect(!reloaded.isEnabled(.noCover))
        #expect(reloaded.isEnabled(.noSeries))
        #expect(reloaded.archivedFilter == .include)
        reloaded.reset()
        #expect(reloaded.isEnabled(.noCover))
        #expect(reloaded.archivedFilter == .hide)
    }

    @Test func recentlyAddedIndicatorsMapToRules() {
        #expect(MetadataGap.allCases.map(\.rule) == [.noCover, .noDescription, .noTags, .noSeries, .noIdentifiers])
    }
}
