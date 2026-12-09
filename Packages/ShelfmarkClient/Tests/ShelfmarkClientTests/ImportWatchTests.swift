#if SHELFMARK
import Foundation
import Testing
@testable import ShelfmarkClient

/// Phase 7: the hand-off's watch, measured in minutes (scan gate + ingest on the owner's server).
@Suite("import watch")
struct ImportWatchTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func scheduleBacksOffToFiveMinutes() {
        let schedule = ShelfmarkImportSchedule()
        let intervals = (0..<10).map { schedule.interval(beforeCheck: $0) }
        #expect(intervals.prefix(4).map { ($0 * 10).rounded() / 10 } == [20, 32, 51.2, 81.9])
        #expect(intervals.last == 300)
        #expect(schedule.giveUpAfter == 45 * 60)
        #expect(ShelfmarkImportSchedule.giveUpChoices.contains(45))
    }

    @Test func checksUntilFoundThenArrived() {
        var watch = ShelfmarkImportWatch()
        watch.add(id: "t1", title: "Frankenstein", authors: "Mary Shelley", isbns: [], since: t0, now: t0)
        #expect(watch.due(now: t0).map(\.id) == ["t1"], "first check right away")
        #expect(watch.recordCheck("t1", found: nil, now: t0) == .waiting)
        #expect(watch.nextWake == t0.addingTimeInterval(20))
        #expect(watch.due(now: t0.addingTimeInterval(19)).isEmpty)
        let second = t0.addingTimeInterval(20)
        #expect(watch.recordCheck("t1", found: nil, now: second) == .waiting)
        #expect(watch.nextWake == second.addingTimeInterval(32))
        #expect(watch.recordCheck("t1", found: 84, now: second.addingTimeInterval(32)) == .arrived(bookID: 84))
        #expect(watch.waiting.isEmpty && watch.nextWake == nil)
        #expect(watch.recordCheck("t1", found: nil, now: second.addingTimeInterval(60)) == nil, "resolved items ignore late checks")
    }

    @Test func givesUpAfterTheDeadlineWithALastCheckOnIt() {
        var watch = ShelfmarkImportWatch(schedule: ShelfmarkImportSchedule(giveUpAfter: 10 * 60))
        watch.add(id: "t", title: "X", authors: "", isbns: [], since: nil, now: t0)
        var now = t0
        var checks = 0
        while let wake = watch.nextWake {
            now = wake
            watch.recordCheck("t", found: nil, now: now)
            checks += 1
            #expect(checks < 50)
        }
        #expect(watch.item("t")?.state == .gaveUp)
        #expect(now == t0.addingTimeInterval(600), "the last check is on the deadline")
        #expect(checks == 8, "20, 32, 51, 82, 131, 210 s … then capped at the deadline")

        watch.restart("t", now: now)
        #expect(watch.item("t")?.state == .waiting)
        #expect(watch.nextWake == now, "Check Again looks right away, with a fresh deadline")
        #expect(watch.giveUpAt(watch.item("t")!) == now.addingTimeInterval(600))
    }

    @Test func persistsAndIsBounded() throws {
        var watch = ShelfmarkImportWatch()
        for i in 0..<25 { watch.add(id: "t\(i)", title: "Book \(i)", authors: "", isbns: ["978014143951\(i % 10)"], since: t0, now: t0) }
        #expect(watch.items.count == 20, "the oldest are dropped")
        watch.recordCheck("t24", found: nil, now: t0)
        let decoded = try JSONDecoder().decode(ShelfmarkImportWatch.self, from: JSONEncoder().encode(watch))
        #expect(decoded == watch)
        watch.markArrived("t23", bookID: 9)
        #expect(watch.item("t23")?.state == .arrived(bookID: 9))
        watch.remove("t23")
        #expect(watch.item("t23") == nil)
    }
}
#endif
