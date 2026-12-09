import Foundation
import Testing
@testable import CWAClient

/// Admin routes, from fixtures captured on the test server with two throwaway duplicate books
/// (test-server, Phase 5; the books were deleted afterwards).
@Suite("admin parsers")
struct AdminParserTests {
    let parser = AdminParser()

    @Test func duplicateStatusWithOneGroup() throws {
        let status = try parser.duplicateStatus(try Fixtures.data("duplicates/status_one_group.json"))
        #expect(status.enabled)
        #expect(status.count == 1)
        #expect(!status.needsFullScan)
        #expect(status.samples == [DuplicateStatus.Sample(hash: "be268bba0ee7517e32f83ee7508423af", title: "Colophon Duplicate Throwaway",
                                                          author: "Colophon Tester", count: 2)])
    }

    @Test func duplicateStatusBeforeAnyScan() throws {
        let status = try parser.duplicateStatus(try Fixtures.wrappedJSON("admin/duplicates_status.json"))
        #expect(status.count == 0)
        #expect(status.samples.isEmpty)
    }

    @Test func duplicateGroupsFromThePage() throws {
        let groups = try parser.duplicateGroups(try Fixtures.text("duplicates/duplicates_one_group.html"))
        #expect(groups.count == 1)
        let group = try #require(groups.first)
        #expect(group.hash == "be268bba0ee7517e32f83ee7508423af")
        #expect(group.title == "Colophon Duplicate Throwaway")
        #expect(group.author == "Colophon Tester")
        #expect(group.books.map(\.id) == [6064, 6063])
        #expect(group.books.first?.formats == ["EPUB"])
        #expect(group.books.first?.added == "2026-12-09 08:29")
        #expect(group.books.first?.authors == "Colophon Tester")
    }

    @Test func anEmptyDuplicatesPageHasNoGroups() throws {
        let groups = try parser.duplicateGroups(try Fixtures.text("admin/duplicates.html"))
        #expect(groups.isEmpty)
    }

    @Test func resolutionPreview() throws {
        let preview = try parser.resolutionPreview(try Fixtures.data("duplicates/preview_newest.json"))
        #expect(preview.keptCount == 1)
        #expect(preview.deletedCount == 1)
        let entry = try #require(preview.entries.first)
        #expect(entry.groupHash == "be268bba0ee7517e32f83ee7508423af")
        #expect(entry.keptBookID == 6064)
        #expect(entry.keptFormats == ["EPUB"])
        #expect(entry.removed.map(\.id) == [6063])
        #expect(entry.removed.first?.formats == ["EPUB"])
    }

    @Test func anEmptyPreviewCarriesTheMessage() throws {
        let body = Data(#"{"deleted_count":0,"errors":[],"kept_count":0,"message":"No unresolved duplicates found","preview":[],"resolved_count":0,"success":true}"#.utf8)
        let preview = try parser.resolutionPreview(body)
        #expect(preview.entries.isEmpty)
        #expect(preview.message == "No unresolved duplicates found")
        #expect(throws: CWAError.self) { try parser.resolutionPreview(Data(#"{"success":false,"error":"Invalid resolution strategy"}"#.utf8)) }
    }

    @Test func scanResults() throws {
        #expect(try parser.scanResult(Data(#"{"message":"Duplicate scan queued","queued":true,"success":true,"task_id":"b0"}"#.utf8)) == .queued(taskID: "b0"))
        #expect(try parser.scanResult(Data(#"{"blocked":true,"message":"Import is in progress.","reason":"ingest_in_progress","success":false}"#.utf8))
                == .blocked("Import is in progress."))
        #expect(try parser.scanResult(Data(#"{"success":true,"count":3,"fallback":true,"queued":false}"#.utf8)) == .completed(count: 3))
    }

    @Test func jobStatusAndRefreshMessages() throws {
        let summary = try JSONSerialization.jsonObject(with: try Fixtures.data("admin/summary.json")) as? [String: Any]
        let body = try #require((summary?["/convert-library-status"] as? [String: Any])?["body"] as? String)
        let status = try parser.jobStatus(Data(body.utf8))
        #expect(status == BackgroundJobStatus(status: "", current: 0, total: 0))
        #expect(!status.isRunning)
        #expect(BackgroundJobStatus(status: "Converting", current: 3, total: 10).isRunning)
        #expect(try parser.messages(Data(#"{"messages": ["Library refreshed", {"message": "2 books imported"}]}"#.utf8))
                == ["Library refreshed", "2 books imported"])
    }

    @Test func tasksCarryProgressAndRuntime() throws {
        let tasks = try EReaderSendParser().parseTasks(try Fixtures.data("duplicates/emailstat_admin_scan.json"))
        #expect(!tasks.isEmpty)
        let scan = try #require(tasks.first)
        #expect(scan.user == "System")
        #expect(scan.message.hasPrefix("Duplicate scan"))
        #expect(scan.progress == 1)
        #expect(scan.runtime == "0s")
        #expect(scan.state == .finished)
        #expect(EReaderSendParser.percent("45 %") == 0.45)
    }
}
