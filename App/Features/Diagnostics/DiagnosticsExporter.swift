import Foundation
import LibraryStore
import LibrarySync
import UIKit

/// Gathers what the app knows into a `DiagnosticsSnapshot` (through the models' public surface),
/// builds the redacted report and writes it to one temporary JSON file for the share sheet.
@MainActor
enum DiagnosticsExporter {
    struct Export: Equatable, Identifiable {
        /// The file the share sheet hands on.
        var url: URL
        /// Exactly the file's contents, for the preview.
        var text: String
        var id: URL { url }
    }

    /// The app's state now, with this launch's log of the last hour.
    static func snapshot(of app: AppModel, now: Date = Date()) async -> DiagnosticsSnapshot {
        var snapshot = DiagnosticsSnapshot()
        snapshot.generatedAt = now
        let info = Bundle.main.infoDictionary ?? [:]
        snapshot.appVersion = info["CFBundleShortVersionString"] as? String ?? "?"
        snapshot.appBuild = info["CFBundleVersion"] as? String ?? "?"
        #if DEBUG
        snapshot.buildConfiguration = "Debug"
        #else
        snapshot.buildConfiguration = "Release"
        #endif
        snapshot.systemName = UIDevice.current.systemName
        snapshot.systemVersion = UIDevice.current.systemVersion
        snapshot.deviceModel = deviceModel()

        snapshot.serverVersion = app.serverInfo?.version
        snapshot.permissions = app.serverInfo?.permissions
        snapshot.eReaderAddresses = app.serverInfo?.eReaderAddresses ?? []
        snapshot.account = app.session?.account ?? app.connection.account
        snapshot.activeAddressID = app.connection.activeAddress?.id
        snapshot.addressStatuses = app.connection.statuses
        snapshot.pinnedCertificates = Set((app.dependencies.trust?.allPins ?? []).map(\.certificate.key))
        snapshot.availability = app.reachability.availability

        let store = app.store
        snapshot.bookCount = try? store.totalBookCount()
        if let shelves = try? store.shelves() {
            snapshot.shelfCount = shelves.filter { $0.kind == .regular }.count
            snapshot.magicShelfCount = shelves.count - (snapshot.shelfCount ?? 0)
            snapshot.shelfNames = shelves.map(\.name)
        }
        snapshot.userText = libraryText(store)
        snapshot.customColumnCount = (try? store.customColumnDefinitions())?.count
        snapshot.downloadedBookCount = (try? store.downloadedBooks())?.count

        snapshot.syncActivity = app.syncActivity
        snapshot.lastSync = app.lastSyncDate
        snapshot.lastFullSync = try? store.syncDate(SyncStateKey.lastFullSync)
        snapshot.loginBudget = await app.session?.client.session.loginBudget()

        snapshot.koboSync = app.reading.syncsWithKobo
        snapshot.koboLink = app.reading.koboLink
        snapshot.koboToken = app.reading.koboToken
        snapshot.prefersKEPUB = app.reading.prefersKEPUB
        snapshot.offlineCovers = app.offlineCovers.keepCovers
        snapshot.offlineCoversOnCellular = app.offlineCovers.allowCellular
        snapshot.providerCoverPreviews = app.providerImages.loadsAutomatically
        snapshot.recentlyAddedTab = app.navigator.showsRecentlyAddedTab
        snapshot.shelvesTab = app.navigator.showsShelvesTab

        snapshot.uploads = app.uploads.items
        snapshot.bulkJobs = ([app.bulk.active].compactMap { $0 } + app.bulk.unseen)

        let reports = app.diagnosticReports.store
        snapshot.crashReports = reports.reports().compactMap { report in
            (try? Data(contentsOf: report.url)).map { (report, $0) }
        }
        snapshot.logRecords = await Task.detached(priority: .userInitiated) {
            DiagnosticsLogCollector.collect(now: now)
        }.value
        return snapshot
    }

    /// Every title, author and series in the library, so the redactor can find them in free text
    /// that does not quote them (a server's error message, an exception).
    static func libraryText(_ store: LibraryStore) -> [String] {
        var filter = BookFilter()
        filter.archived = .include
        let books = (try? store.books(matching: BookQuery(filter: filter), limit: 1_000_000)) ?? []
        var text = books.map(\.title)
        for kind in [FacetKind.author, .series] {
            text += ((try? store.facetValues(kind)) ?? []).map(\.name)
        }
        return text
    }

    /// Builds the report and writes it to a new temporary file.
    static func export(app: AppModel, now: Date = Date()) async throws -> Export {
        let snapshot = await snapshot(of: app, now: now)
        let data = try await Task.detached(priority: .userInitiated) {
            try DiagnosticsReportBuilder.build(snapshot).encoded()
        }.value
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Diagnostics/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(fileName(now))
        try data.write(to: url, options: .atomic)
        return Export(url: url, text: String(decoding: data, as: UTF8.self))
    }

    static func fileName(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        return "Colophon-Diagnostics-\(formatter.string(from: date)).json"
    }

    /// Removes the export's temporary folder (after the share sheet closes).
    static func discard(_ export: Export) {
        try? FileManager.default.removeItem(at: export.url.deletingLastPathComponent())
    }

    /// The hardware model identifier ("iPhone17,1"; in the simulator the simulated model).
    static func deviceModel() -> String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return "\(simulated) (Simulator)"
        }
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
