#if SHELFMARK
import Foundation
import Testing
@testable import ShelfmarkClient

@Suite struct CapabilityTests {
    private let enabled = [
        ShelfmarkReleaseSource(name: "direct_download", enabled: true, browseResultsAreReleases: true),
        ShelfmarkReleaseSource(name: "prowlarr", enabled: true, supportedContentTypes: [.ebook, .audiobook]),
        ShelfmarkReleaseSource(name: "irc", enabled: false),
    ]

    private func policy(_ fixture: String) throws -> ShelfmarkRequestPolicy {
        try ShelfmarkJSONReading.object(ShelfmarkRequestPolicy.self, from: Fixtures.live("config/\(fixture)"))
    }

    @Test func downloadUser() throws {
        let caps = ShelfmarkCapabilities(isAdmin: false, policy: try policy("request_policy_reader"), sources: enabled)
        #expect(caps.bookMode() == .download)
        #expect(caps.canSearchReleases())
        #expect(!caps.canRequestBook())
        #expect(caps.action(for: ShelfmarkRelease(source: "prowlarr", sourceID: "1", title: "x")) == .download)
        #expect(caps.hasRequests && !caps.canReviewRequests && !caps.seesAllDownloads)
    }

    @Test func requestUserLiveShape() throws {
        let caps = ShelfmarkCapabilities(isAdmin: false, policy: try policy("request_policy_requester"), sources: enabled)
        // direct_download resolves to request_release (its results are releases); prowlarr to request_book.
        #expect(caps.mode(source: "direct_download") == .requestRelease)
        #expect(caps.mode(source: "prowlarr") == .requestBook)
        #expect(caps.bookMode() == .requestRelease)
        #expect(caps.canSearchReleases())
        #expect(caps.action(for: ShelfmarkRelease(source: "direct_download", sourceID: "1", title: "x")) == .requestRelease)
        #expect(caps.action(for: ShelfmarkRelease(source: "prowlarr", sourceID: "1", title: "x")) == .requestBook)
    }

    @Test func requestBookOnlyUserCannotListReleases() throws {
        let caps = ShelfmarkCapabilities(isAdmin: false, policy: try policy("request_policy_requester"),
                                         sources: [ShelfmarkReleaseSource(name: "prowlarr", enabled: true)])
        #expect(caps.bookMode() == .requestBook)
        #expect(!caps.canSearchReleases())
        #expect(caps.canRequestBook())
    }

    @Test func noEnabledSourcesFallsBackToDefaults() throws {
        let caps = ShelfmarkCapabilities(isAdmin: false, policy: try policy("request_policy_requester"),
                                         sources: try ShelfmarkJSONReading.list(ShelfmarkReleaseSource.self, from: Fixtures.live("config/release_sources")))
        #expect(caps.bookMode() == .requestBook)
        #expect(!caps.canSearchReleases()) // nothing to search on the test server
        #expect(caps.canRequestBook())
        let reader = ShelfmarkCapabilities(isAdmin: false, policy: try policy("request_policy_reader"), sources: [])
        #expect(!reader.canSearchReleases() && !reader.canRequestBook())
    }

    @Test func adminBypassesPolicy() throws {
        let caps = ShelfmarkCapabilities(isAdmin: true, policy: try policy("request_policy_requester"), sources: enabled)
        #expect(caps.bookMode() == .download)
        #expect(caps.action(for: ShelfmarkRelease(source: "prowlarr", sourceID: "1", title: "x")) == .download)
        #expect(caps.canReviewRequests && caps.seesAllDownloads && !caps.canRequestBook())
    }

    @Test func blockedAndUnknownModes() {
        let policy = ShelfmarkRequestPolicy(requestsEnabled: true, isAdmin: false, defaults: [.ebook: .download], sourceModes: [
            .init(source: "a", modes: [.ebook: .blocked]),
            .init(source: "b", modes: [.ebook: ShelfmarkPolicyMode(rawValue: "future_mode")]),
        ])
        let caps = ShelfmarkCapabilities(isAdmin: false, policy: policy, sources: [
            ShelfmarkReleaseSource(name: "a", enabled: true), ShelfmarkReleaseSource(name: "b", enabled: true)])
        #expect(caps.action(for: ShelfmarkRelease(source: "a", sourceID: "1", title: "x")) == .unavailable)
        #expect(caps.action(for: ShelfmarkRelease(source: "b", sourceID: "1", title: "x")) == .unavailable)
        #expect(!caps.canSearchReleases())
    }

    @Test func requestsDisabledMakesRequestActionsUnavailable() {
        let policy = ShelfmarkRequestPolicy(requestsEnabled: false, isAdmin: false, defaults: [.ebook: .requestRelease])
        let caps = ShelfmarkCapabilities(isAdmin: false, policy: policy, sources: [ShelfmarkReleaseSource(name: "a", enabled: true)])
        #expect(caps.action(for: ShelfmarkRelease(source: "a", sourceID: "1", title: "x")) == .unavailable)
        #expect(!caps.hasRequests)
    }
}

@Suite struct ReleaseArrangementTests {
    private func releases() throws -> [ShelfmarkRelease] {
        try ShelfmarkJSONReading.object(ShelfmarkReleaseResults.self, from: Fixtures.derived("releases_results")).releases
    }

    @Test func preferredFormatOrderAlwaysStartsWithEPUB() {
        #expect(ShelfmarkReleaseArrangement.normalizedOrder(["PDF", "mobi", "pdf", " ", "epub"]) == ["epub", "pdf", "mobi"])
        let arrangement = ShelfmarkReleaseArrangement(formatOrder: ["pdf", "mobi"])
        #expect(arrangement.rank(format: "epub") == 0)
        #expect(arrangement.rank(format: "PDF") == 1)
        #expect(arrangement.rank(format: "fb2") == 3)
        #expect(arrangement.rank(format: nil) == Int.max)
    }

    @Test func recommendedSort() throws {
        let sorted = ShelfmarkReleaseArrangement(formatOrder: ["mobi", "pdf"]).sorted(try releases())
        #expect(sorted.map(\.sourceID) == [
            "synthetic-p1",  // epub, 12 seeders
            "synthetic-n1",  // epub, bigger than d1
            "synthetic-d1",  // epub
            "synthetic-d2",  // mobi
            "synthetic-p2",  // pdf
            "synthetic-x1",  // fb2 and azw3 are not in the user's order: after it, larger first
            "synthetic-d3",  // azw3
            "synthetic-p3",  // no format: last
        ])
    }

    @Test func preferredLanguageBreaksFormatTies() throws {
        let sorted = ShelfmarkReleaseArrangement(preferredLanguages: ["fr"]).sorted(try releases())
        #expect(sorted.first?.sourceID == "synthetic-n1")
    }

    @Test func otherSorts() throws {
        let arrangement = ShelfmarkReleaseArrangement()
        #expect(arrangement.sorted(try releases(), by: .largest).first?.sourceID == "synthetic-p2")
        #expect(arrangement.sorted(try releases(), by: .smallest).first?.sourceID == "synthetic-d1")
        #expect(arrangement.sorted(try releases(), by: .smallest).last?.sourceID == "synthetic-p3") // no size last
    }

    @Test func groupsByFormatInPreferenceOrder() throws {
        let groups = ShelfmarkReleaseArrangement(formatOrder: ["pdf"]).groups(try releases())
        #expect(groups.map(\.title) == ["EPUB", "PDF", "AZW3", "FB2", "MOBI", "Other"])
        #expect(groups.first?.releases.count == 3)
    }

    @Test func filters() throws {
        let arrangement = ShelfmarkReleaseArrangement()
        let all = try releases()
        #expect(arrangement.filtered(all, by: .init(formats: ["epub"])).count == 3)
        #expect(arrangement.filtered(all, by: .init(formats: ["epub"], languages: ["fr"])).map(\.sourceID) == ["synthetic-n1"])
        #expect(arrangement.filtered(all, by: .init(sources: ["direct_download"])).count == 3)
        #expect(arrangement.filtered(all, by: .init(text: "usenet")).map(\.sourceID) == ["synthetic-p2"])
        #expect(arrangement.groups(all, filter: .init(formats: ["mobi"])).map(\.title) == ["MOBI"])
        let facets = ShelfmarkReleaseArrangement.facets(all)
        #expect(facets.formats == ["azw3", "epub", "fb2", "mobi", "pdf"])
        #expect(facets.languages == ["de", "en", "fr"])
        #expect(facets.sources == ["direct_download", "newznab", "prowlarr", "someNewSource"])
    }
}

@Suite struct DownloadTrackerTests {
    private func status(_ name: String) throws -> ShelfmarkQueue {
        try ShelfmarkJSONReading.object(ShelfmarkQueue.self, from: Fixtures.derived(name))
    }

    @Test func followsTheFlowToCompletion() throws {
        var tracker = ShelfmarkDownloadTracker()
        tracker.watch(id: "synthetic-flow-1", title: "Frankenstein", at: Date(timeIntervalSince1970: 0))
        #expect(tracker.hasActive)
        var events: [ShelfmarkDownloadTracker.Event] = []
        for step in ["status_flow_1_queued", "status_flow_2_resolving", "status_flow_2_resolving", "status_flow_3_downloading", "status_flow_4_complete", "status_flow_4_complete"] {
            events += tracker.apply(try status(step))
        }
        #expect(events.count == 4) // repeated snapshots produce nothing
        guard case .progressed(let first) = events[0], case .progressed(let second) = events[1],
              case .progressed(let third) = events[2], case .completed(let done) = events[3] else {
            Issue.record("unexpected events \(events)"); return
        }
        #expect(first.state == .queued && second.state == .resolving && third.progress == 55)
        #expect(done.fileName == "Frankenstein - Mary Shelley.epub")
        #expect(!tracker.hasActive)
    }

    @Test func failureThenRetry() {
        var tracker = ShelfmarkDownloadTracker()
        tracker.watch(id: "a", title: "A", at: Date(timeIntervalSince1970: 0))
        let failed = ShelfmarkDownload(id: "a", title: "A", state: .error, statusMessage: "Download failed", retryAvailable: true)
        #expect(tracker.apply(ShelfmarkQueue(tasks: [failed])) == [.failed(failed)])
        let requeued = ShelfmarkDownload(id: "a", title: "A", state: .queued)
        #expect(tracker.apply(ShelfmarkQueue(tasks: [requeued])) == [.restarted(requeued)])
        #expect(tracker.hasActive)
    }

    @Test func cancelledAndLost() {
        var tracker = ShelfmarkDownloadTracker(missingLimit: 2)
        tracker.watch(id: "a", title: "A", at: Date(timeIntervalSince1970: 0))
        tracker.watch(id: "b", title: "B", at: Date(timeIntervalSince1970: 0))
        let cancelled = ShelfmarkDownload(id: "a", title: "A", state: .cancelled)
        #expect(tracker.apply(ShelfmarkQueue(tasks: [cancelled])) == [.cancelled(cancelled)])
        #expect(tracker.apply(ShelfmarkQueue(tasks: [])) == [.lost(id: "b", title: "B")])
        // A finished task that vanishes (dismissed) is not "lost".
        #expect(tracker.apply(ShelfmarkQueue(tasks: [])).isEmpty)
        #expect(tracker.watched.keys.sorted() == ["a"])
    }

    @Test func matchesAnOpaqueIDByTitle() {
        var tracker = ShelfmarkDownloadTracker()
        let start = Date(timeIntervalSince1970: 1000)
        tracker.watch(id: "synthetic-d1", title: "Frankenstein", at: start)
        let opaque = ShelfmarkDownload(id: "dl_9f2", title: "Frankenstein", state: .downloading, progress: 10, addedTime: start.addingTimeInterval(3))
        #expect(tracker.apply(ShelfmarkQueue(tasks: [opaque])) == [.progressed(opaque)])
        let older = ShelfmarkDownload(id: "dl_old", title: "Frankenstein", state: .complete, addedTime: start.addingTimeInterval(-600))
        let twin = ShelfmarkDownload(id: "dl_new", title: "Frankenstein", state: .queued, addedTime: start.addingTimeInterval(5))
        var other = ShelfmarkDownloadTracker()
        other.watch(id: "x", title: "Frankenstein", at: start)
        // Two candidates: ambiguous, nothing matched.
        #expect(other.apply(ShelfmarkQueue(tasks: [opaque, twin, older])).isEmpty)
    }

    @Test func unknownStateCountsAsProgress() {
        var tracker = ShelfmarkDownloadTracker()
        tracker.watch(id: "a", title: "A", at: .distantPast)
        let seeding = ShelfmarkDownload(id: "a", title: "A", state: ShelfmarkDownloadState(rawValue: "seeding"))
        #expect(tracker.apply(ShelfmarkQueue(tasks: [seeding])) == [.progressed(seeding)])
        #expect(tracker.hasActive)
    }
}

@Suite struct PollingTests {
    @Test func backoffGrowsResetsAndCaps() {
        var backoff = ShelfmarkBackoff(initial: 2, multiplier: 1.5, maximum: 10, errorMaximum: 40)
        #expect(backoff.next(changed: false) == 3)
        #expect(backoff.next(changed: false) == 4.5)
        #expect(backoff.next(changed: false) == 6.75)
        #expect(backoff.next(changed: false) == 10)
        #expect(backoff.next(changed: false) == 10)
        #expect(backoff.next(changed: true) == 2)
        #expect(backoff.nextAfterError() == 4)
        #expect(backoff.nextAfterError() == 8)
        #expect(backoff.nextAfterError() == 16)
        #expect(backoff.nextAfterError() == 32)
        #expect(backoff.nextAfterError() == 40)
        #expect(backoff.consecutiveErrors == 5)
        #expect(backoff.next(changed: false) == 40 || backoff.current <= 40)
        backoff.reset()
        #expect(backoff.current == 2 && backoff.consecutiveErrors == 0)
    }

    @Test func boundedPollFindsWithinTheWindow() async throws {
        let clock = FakeClock()
        let attempts = Counter()
        let outcome = try await ShelfmarkBoundedPoll.run(window: 60, clock: clock) { () -> Int? in
            attempts.next() >= 4 ? 42 : nil
        }
        guard case .found(let value) = outcome else { Issue.record("timed out"); return }
        #expect(value == 42 && attempts.count == 4)
        #expect(clock.sleeps == [3, 4.5, 6.75])
    }

    @Test func boundedPollTimesOutWithoutRealSleeping() async throws {
        let clock = FakeClock()
        let start = clock.now
        let outcome = try await ShelfmarkBoundedPoll.run(window: 90, clock: clock) { () -> Int? in
            throw ShelfmarkError.timedOut // errors count as "not yet"
        }
        guard case .timedOut = outcome else { Issue.record("should time out"); return }
        #expect(clock.now.timeIntervalSince(start) == 90) // the last sleep is trimmed to the deadline
        #expect(clock.sleeps.allSatisfy { $0 <= 15 })
    }

    @Test func boundedPollStopsWhenCancelled() async {
        let clock = FakeClock()
        let task = Task {
            try await ShelfmarkBoundedPoll.run(window: 1_000_000, clock: clock) { () -> Int? in nil }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
#endif
