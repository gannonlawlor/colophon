import CWAClient
import Foundation
import Testing
@testable import UploadKit

/// CWA's admin routes against the live local test server. The duplicates flow uploads two
/// throwaway copies of one book as the admin, scans, lists, previews (a dry run: nothing is
/// deleted by the server), dismisses and restores the group, then deletes both copies and scans
/// again, so the library and the duplicate index end as they started. Resolution itself is never
/// executed (the app is preview-only; see API_NOTES §12).
@Suite(
    "CWA admin routes (live local test server)",
    .serialized,
    .enabled(if: UploadContractEnvironment.isAvailable, "set CWA_CONTRACT_* with the admin account and start colophon-cwa-test"),
    .disabled(if: UploadContractEnvironment.isCalibreWeb, "Calibre-Web has none of these routes")
)
struct AdminContractTests {
    @Test func safeAdminRoutesAnswer() async throws {
        let admin = try await UploadContractEnvironment.client(.admin)
        let editor = try await UploadContractEnvironment.client(.editor)
        _ = try await admin.libraryRefreshMessages()
        // Up to 4.0.6 the route has no login or admin check and reads /config/convert-library.log
        // without checking it exists, so it answers 500 to anyone until a library conversion has
        // run once (cps/cwa_functions.py `get_status`; both fixed in 4.0.7). The admin panel shows
        // "Not Reported" for it (AdminModel); non-admins never see the panel.
        let version = ProcessInfo.processInfo.environment["CWA_CONTRACT_VERSION"].flatMap { ServerVersion($0) } ?? .tested
        let statusRouteUnguarded = version < ServerVersion(raw: "4.0.7", major: 4, minor: 0, patch: 7)
        if statusRouteUnguarded {
            do {
                #expect(!(try await admin.convertLibraryStatus()).isRunning)
            } catch CWAError.server(status: 500, message: _) {
                // the known missing-log answer
            }
        } else {
            let convert = try await admin.convertLibraryStatus()
            #expect(!convert.isRunning)
        }
        let fixer = try await admin.epubFixerStatus()
        #expect(!fixer.isRunning)
        let status = try await admin.duplicateStatus()
        #expect(status.enabled)
        _ = try await admin.serverTasks()
        let info = try await admin.serverInfo()
        #expect(info.permissions.isAdmin)
        #expect(info.version == (ProcessInfo.processInfo.environment["CWA_CONTRACT_VERSION"].flatMap { ServerVersion($0) } ?? .tested))

        // The editor may read the duplicate status but not preview a resolution or read job status.
        _ = try await editor.duplicateStatus()
        await #expect(throws: CWAError.forbidden) { _ = try await editor.previewDuplicateResolution(.newest) }
        if statusRouteUnguarded {
            do {
                _ = try await editor.convertLibraryStatus()
            } catch CWAError.server(status: 500, message: _) {
                // the same missing-log answer: the route does not check the role
            }
        } else {
            await #expect(throws: CWAError.forbidden) { _ = try await editor.convertLibraryStatus() }
        }
        let editorInfo = try await editor.serverInfo()
        #expect(!editorInfo.permissions.isAdmin)
        await UploadContractEnvironment.saveCookies()
    }

    @Test func duplicatesFlowWithThrowawayBooks() async throws {
        let admin = try await UploadContractEnvironment.client(.admin)
        let title = "Colophon Duplicate Throwaway \(Int(Date().timeIntervalSince1970))"
        func copies() async throws -> [Int] {
            try await admin.listBooks(offset: 0, limit: 50, search: title).books.filter { $0.title == title }.map(\.id).sorted()
        }

        var created: [Int] = []
        var failure: (any Error)?
        do {
            for index in 0..<2 {
                let epub = MinimalEPUB.make(title: title, author: "Colophon Tester")
                #expect(try await admin.upload(epub, filename: "duplicate-\(index).epub", to: .newBook) == .accepted)
                for _ in 0..<40 where try await copies().count <= index {
                    try await Task.sleep(for: .milliseconds(500))
                }
            }
            created = try await copies()
            try #require(created.count == 2, "both copies were imported: \(created)")

            try await scan(admin)
            var group: DuplicateGroup?
            for _ in 0..<60 where group == nil {
                group = try await admin.duplicateGroups().first { $0.title == title }
                if group == nil { try await Task.sleep(for: .seconds(1)) }
            }
            let found = try #require(group, "the scan found the throwaway group")
            #expect(Set(found.books.map(\.id)) == Set(created))
            #expect(found.author == "Colophon Tester")
            let status = try await admin.duplicateStatus()
            #expect(status.count >= 1)

            let preview = try await admin.previewDuplicateResolution(.newest)
            let entry = try #require(preview.entries.first { $0.groupHash == found.hash }, "the preview covers the group")
            #expect(entry.keptBookID == created.max(), "newest kept")
            #expect(entry.removed.map(\.id) == [created.min()!])
            #expect(try await copies() == created, "a preview deletes nothing")

            try await admin.dismissDuplicateGroup(found.hash)
            #expect(try await admin.duplicateGroups().first { $0.hash == found.hash } == nil, "dismissed groups leave the page")
            let afterDismiss = try await admin.previewDuplicateResolution(.newest)
            #expect(!afterDismiss.entries.contains { $0.groupHash == found.hash }, "and the resolution")
            try await admin.undismissDuplicateGroup(found.hash)
            #expect(try await admin.duplicateGroups().contains { $0.hash == found.hash }, "restored")
        } catch {
            failure = error
        }
        for id in try await copies() {
            try await UploadContractEnvironment.delete(id, admin: admin)
        }
        #expect(try await copies().isEmpty, "throwaway books deleted")
        try? await scan(admin)
        await UploadContractEnvironment.saveCookies()
        if let failure { throw failure }
    }

    /// Starts a scan, waiting while an import blocks it.
    private func scan(_ admin: CWAClient) async throws {
        for _ in 0..<60 {
            switch try await admin.triggerDuplicateScan() {
            case .queued, .completed: return
            case .blocked: try await Task.sleep(for: .seconds(2))
            }
        }
        Issue.record("the duplicate scan stayed blocked")
    }
}
