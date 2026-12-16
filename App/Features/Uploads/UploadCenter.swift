import CWAClient
import Foundation
import LibraryStore
import Observation
import os
import UIKit
import UploadKit

/// The background upload sessions of this process, by identifier. The app delegate reconnects
/// to a session (its own or the share extension's) when the system relaunches the app for that
/// session's events; the upload center uses the same objects.
@MainActor
final class UploadSessions {
    static let shared = UploadSessions()
    private var uploaders: [String: BackgroundUploader] = [:]
    /// Called whenever any upload changes (the upload center reloads the inbox).
    var onChange: (@MainActor () -> Void)?

    nonisolated static var inbox: UploadInbox { UploadInbox.shared(appGroup: AppConfiguration.appGroup) }

    func existing(_ identifier: String) -> BackgroundUploader? {
        uploaders[identifier]
    }

    func uploader(_ identifier: String) -> BackgroundUploader {
        if let existing = uploaders[identifier] { return existing }
        let cookies = AppConfiguration.appGroup.map(HTTPCookieStorage.sharedCookieStorage(forGroupContainerIdentifier:))
        let uploader = BackgroundUploader(identifier: identifier, appGroup: AppConfiguration.appGroup,
                                          inbox: Self.inbox, cookieStorage: cookies, trust: CertificatePins.shared)
        uploader.onChange = { _ in
            Task { @MainActor in UploadSessions.shared.onChange?() }
        }
        uploaders[identifier] = uploader
        return uploader
    }

    /// `application(_:handleEventsForBackgroundURLSession:completionHandler:)`.
    func handleEvents(for identifier: String, completion: @escaping () -> Void) {
        guard identifier.hasPrefix("com.jackabee.colophon.upload") else {
            completion()
            return
        }
        uploader(identifier).handleEvents(completion: completion)
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        MainActor.assumeIsolated {
            UploadSessions.shared.handleEvents(for: identifier, completion: completionHandler)
        }
    }
}

/// Uploads, in the app: Add Books (new books) and Add Format, the list of uploads from the app
/// and the share extension (the shared inbox), and finding each new book once the server has
/// ingested it (quick syncs every few seconds for a while after an upload is accepted).
@MainActor
@Observable
final class UploadCenter {
    /// Newest first.
    private(set) var items: [UploadItem] = []
    /// Upload progress by item (this process's uploads only).
    private(set) var fractions: [UUID: Double] = [:]
    private(set) var isWatching = false

    var client: CWAClient?
    var store: LibraryStore?
    /// Runs a quick sync and waits for it (the app model's `syncNow`).
    var sync: (@MainActor () async -> Void)?

    let inbox: UploadInbox
    private var watchTask: Task<Void, Never>?
    private let logger = Logger(subsystem: "com.jackabee.colophon", category: "Uploads")
    /// How long the app looks for an accepted book in the library.
    var ingestTimeout: Duration = .seconds(90)
    /// Whether the server can be reached. While it cannot, new and retried uploads stay waiting
    /// (starting one would fail and drop the staged file) until `resumeWaiting()`.
    var isServerAvailable: @MainActor () -> Bool = { true }
    /// Whether this server version may be written to (editing on, or the tested version). Uploads
    /// are held like an unavailable server's until it may; the Add Books controls are off then.
    var mayUpload: @MainActor () -> Bool = { true }
    /// Items this process staged but has not started (waiting for the server).
    private(set) var held: Set<UUID> = []
    var pollInterval: Duration = .seconds(2)

    init(inbox: UploadInbox) {
        self.inbox = inbox
        items = inbox.all()
    }

    var hasUnfinished: Bool { items.contains { !$0.state.isFinished } }
    var unseenCount: Int { items.filter { $0.state.isFinished && !$0.seen }.count }

    func reload() {
        var loaded = inbox.all()
        // Uploads from the share extension carry no book id floor (it does not read the
        // library); the first time the app sees one, it uses its own newest id.
        if loaded.contains(where: { $0.knownMaxBookID == nil && $0.target == .newBook && !$0.state.isFinished }) {
            let known = knownMaxBookID()
            for item in loaded where item.knownMaxBookID == nil && item.target == .newBook && !item.state.isFinished {
                inbox.update(item.id) { $0.knownMaxBookID = known }
            }
            loaded = inbox.all()
        }
        if items != loaded { items = loaded }
        let uploaders = [BackgroundUploader.appSessionIdentifier, BackgroundUploader.extensionSessionIdentifier]
            .compactMap { UploadSessions.shared.existing($0) }
        fractions = Dictionary(uniqueKeysWithValues: items.compactMap { item in
            uploaders.lazy.compactMap { $0.fractionSent(item.id) }.first.map { (item.id, $0) }
        })
        if hasUnfinished, client != nil { watch() }
    }

    func reset(client: CWAClient?, store: LibraryStore?, sync: (@MainActor () async -> Void)?) {
        self.client = client
        self.store = store
        self.sync = sync
        if client == nil {
            watchTask?.cancel()
            watchTask = nil
            held = []
            inbox.removeAll()
            items = []
        } else {
            UploadSessions.shared.onChange = { [weak self] in self?.reload() }
            reload()
        }
    }

    /// Stages and uploads files (security-scoped URLs from the document picker are opened here).
    func add(_ urls: [URL], target: UploadTarget = .newBook) {
        guard let client else { return }
        let known = knownMaxBookID()
        var staged: [UploadItem] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                staged.append(try inbox.stage(url, target: target, origin: .app, knownMaxBookID: known))
            } catch {
                logger.error("Could not stage \(url.lastPathComponent, privacy: .private): \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
                let failed = UploadItem(fileName: url.lastPathComponent, byteCount: 0, target: target, origin: .app,
                                        state: .failed("Couldn’t read the file: \(error.localizedDescription)"))
                try? inbox.save(failed)
            }
        }
        reload()
        start(staged, client: client)
    }

    private func start(_ items: [UploadItem], client: CWAClient) {
        guard !items.isEmpty else { return }
        guard isServerAvailable(), mayUpload() else {
            held.formUnion(items.map(\.id))
            return
        }
        let starter = self.starter
        Task {
            for item in items {
                held.remove(item.id)
                await starter(item, client)
                reload()
            }
        }
    }

    /// Starts uploads that were held while the server was unavailable.
    func resumeWaiting() {
        guard let client, !held.isEmpty else { return }
        let waiting = inbox.all().filter { held.contains($0.id) && $0.state == .waiting }
        held = []
        start(waiting, client: client)
    }

    /// Starts one staged upload (tests replace it).
    var starter: @MainActor (UploadItem, CWAClient) async -> Void = { item, client in
        await UploadStarter.start(item, client: client, uploader: UploadSessions.shared.uploader(BackgroundUploader.appSessionIdentifier))
    }

    /// Uploads data made in the app (the UI tests' generated book).
    func add(data: Data, fileName: String, target: UploadTarget = .newBook) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(fileName)
        guard (try? data.write(to: file)) != nil else { return }
        add([file], target: target)
        try? FileManager.default.removeItem(at: directory)
    }

    /// Sends a failed upload again from its staged copy (kept until it succeeds or is removed).
    func retry(_ item: UploadItem) {
        guard let client, FileManager.default.fileExists(atPath: inbox.stagedFile(item).path) else { return }
        inbox.update(item.id) { $0.state = .waiting }
        reload()
        start([item], client: client)
    }

    func canRetry(_ item: UploadItem) -> Bool {
        if case .failed = item.state { return FileManager.default.fileExists(atPath: inbox.stagedFile(item).path) }
        return false
    }

    func remove(_ item: UploadItem) {
        inbox.remove(item.id)
        reload()
    }

    func clearFinished() {
        for item in items where item.state.isFinished { inbox.remove(item.id) }
        reload()
    }

    func markSeen() {
        for item in items where item.state.isFinished && !item.seen {
            inbox.update(item.id) { $0.seen = true }
        }
        reload()
    }

    private func knownMaxBookID() -> Int? {
        ((try? store?.bookIDs(matching: BookQuery())) ?? []).max()
    }

    // MARK: - Watching

    /// While uploads are running or accepted books are not found yet: re-read the inbox (the
    /// extension writes to it) and run quick syncs until the new books appear.
    func watch() {
        guard watchTask == nil else { return }
        isWatching = true
        watchTask = Task { [weak self] in
            let clock = ContinuousClock()
            var acceptedSince: ContinuousClock.Instant?
            while let self, !Task.isCancelled {
                try? await Task.sleep(for: self.pollInterval)
                self.items = self.inbox.all()
                let accepted = self.items.filter { $0.state == .accepted && $0.target == .newBook }
                let running = self.items.contains { $0.state == .waiting || $0.state == .uploading }
                if !accepted.isEmpty {
                    if acceptedSince == nil { acceptedSince = clock.now }
                    await self.sync?()
                    self.matchIngested()
                    if let since = acceptedSince, clock.now - since > self.ingestTimeout, !running { break }
                } else {
                    acceptedSince = nil
                    if !running { break }
                }
                self.reload()
            }
            self?.watchTask = nil
            self?.isWatching = false
            self?.reload()
        }
    }

    /// Pairs accepted uploads with books that appeared since they started (oldest upload with the
    /// lowest new id), recording each book's title.
    func matchIngested() {
        guard let store else { return }
        let accepted = items.filter { $0.state == .accepted && $0.target == .newBook }.sorted { $0.createdAt < $1.createdAt }
        guard !accepted.isEmpty else { return }
        let claimed = Set(items.compactMap { item -> Int? in
            if case .inLibrary(let id, _) = item.state { return id }
            return nil
        })
        let ids = ((try? store.bookIDs(matching: BookQuery())) ?? []).filter { !claimed.contains($0) }.sorted()
        var available = ids
        for item in accepted {
            let floor = item.knownMaxBookID ?? .max
            guard let index = available.firstIndex(where: { $0 > floor }) else { continue }
            let id = available.remove(at: index)
            let title = ((try? store.books(ids: [id])) ?? []).first?.title ?? item.fileName
            inbox.update(item.id) { $0.state = .inLibrary(bookID: id, title: title) }
        }
        items = inbox.all()
    }
}
