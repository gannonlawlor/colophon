import CWAClient
import os
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UploadKit

/// The share extension (`com.jackabee.colophon.ShareUpload`): uploads the shared book files to the
/// signed-in server with a background URLSession, so the uploads continue after this closes.
/// It reads the account from the shared Keychain and the session cookies from the App Group,
/// stages each file and its request body in the App Group inbox, and never touches the library
/// database: the app picks up the results from the inbox.
final class ShareViewController: UIViewController {
    private let model = ShareUploadModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        model.finish = { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        let host = UIHostingController(rootView: ShareUploadView(model: model))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        Task { await model.load(providers) }
    }
}

@MainActor
@Observable
final class ShareUploadModel {
    enum Phase: Equatable {
        case loading
        case notSignedIn
        case ready
        case uploading
        case failed(String)
    }

    private(set) var phase: Phase = .loading
    private(set) var files: [URL] = []
    private(set) var server = ""
    private(set) var items: [UploadItem] = []
    var finish: (() -> Void)?

    private let inbox = UploadInbox.shared(appGroup: AppConfiguration.appGroup)
    private var account: StoredAccount?
    private var staging: URL?
    private var uploader: BackgroundUploader?
    private var watch: Task<Void, Never>?
    private let logger = Logger(subsystem: "com.jackabee.colophon", category: "ShareUpload")

    /// Copies the shared files out of the providers (their URLs are only valid briefly).
    func load(_ providers: [NSItemProvider]) async {
        account = try? KeychainAccountStore().load()
        guard let account else {
            phase = .notSignedIn
            return
        }
        server = URL(string: account.serverURL)?.host() ?? account.serverURL
        // The same version gate as the app: an untested server version without editing turned on
        // (or one whose version the app has not read yet) takes no uploads.
        if let reason = account.versionWriteBlockReason(current: nil) {
            phase = .failed(reason)
            return
        }
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        self.staging = staging
        var copied: [URL] = []
        for provider in providers {
            if let url = await Self.copyFile(from: provider, into: staging) { copied.append(url) }
        }
        files = copied
        phase = copied.isEmpty ? .failed("There’s no file to upload in what was shared.") : .ready
    }

    private static func copyFile(from provider: NSItemProvider, into directory: URL) async -> URL? {
        let type = provider.registeredTypeIdentifiers.compactMap(UTType.init).first { $0.conforms(to: .data) }
            ?? (provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) ? .fileURL : nil)
        guard let type else { return nil }
        let suggestedName = provider.suggestedName
        return await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(for: type, openInPlace: false) { url, _, _ in
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                let name = suggestedName.map { name in
                    (name as NSString).pathExtension.isEmpty ? name + "." + url.pathExtension : name
                } ?? url.lastPathComponent
                let destination = directory.appendingPathComponent(UploadInbox.safeFileName(name))
                do {
                    try? FileManager.default.removeItem(at: destination)
                    try FileManager.default.copyItem(at: url, to: destination)
                    continuation.resume(returning: destination)
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    func upload() {
        let group = AppConfiguration.appGroup
        // The address the app used last (it chose between the profile's addresses; the
        // extension has no time to probe them all).
        let active = account?.address(ActiveAddressRecord.load(defaults: group.flatMap(UserDefaults.init(suiteName:))))
        // Never plain HTTP the user has not accepted for that address (the app's gate; iOS allows it).
        guard let account, phase == .ready,
              let address = [active, account.primary].compactMap({ $0 }).first(where: \.isAllowed),
              let configuration = try? address.configuration()
        else { return }
        phase = .uploading
        let cookies = group.map(HTTPCookieStorage.sharedCookieStorage(forGroupContainerIdentifier:))
        let transport = URLSessionTransport(cookieStorage: cookies, trust: CertificatePins.shared)
        let client = CWAClient(session: CWASession(
            configuration: configuration, transport: transport,
            credentialProvider: StoredCredentialProvider(store: KeychainAccountStore()),
            rateLimiter: LoginRateLimiter(store: UserDefaultsLoginAttemptStore(suiteName: group)),
            basicPolicy: account.signIn.basicPolicy
        ))
        if account.signIn == .browser {
            // The extension is a separate process: cookies without an expiry date are not in its jar.
            let stored = account.browserCookies.compactMap(\.cookie)
            let present = Set((cookies?.cookies ?? []).map { "\($0.domain)|\($0.path)|\($0.name)" })
            for cookie in stored where !present.contains("\(cookie.domain)|\(cookie.path)|\(cookie.name)") {
                cookies?.setCookie(cookie)
            }
        }
        let uploader = BackgroundUploader(identifier: BackgroundUploader.extensionSessionIdentifier, appGroup: group,
                                          inbox: inbox, cookieStorage: cookies, trust: CertificatePins.shared)
        self.uploader = uploader
        var staged: [UploadItem] = []
        for file in files {
            do {
                staged.append(try inbox.stage(file, target: .newBook, origin: .shareExtension))
            } catch {
                logger.error("Could not stage a shared file: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
            }
        }
        if let staging { try? FileManager.default.removeItem(at: staging) }
        let ids = Set(staged.map(\.id))
        items = staged
        Task {
            for item in staged {
                await UploadStarter.start(item, client: client, uploader: uploader)
            }
        }
        watch = Task { [weak self] in
            while let self, !Task.isCancelled {
                self.items = self.inbox.all().filter { ids.contains($0.id) }
                if self.items.allSatisfy({ $0.state != .waiting && $0.state != .uploading }) { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    func close() {
        watch?.cancel()
        if let staging, phase != .uploading { try? FileManager.default.removeItem(at: staging) }
        finish?()
    }
}

struct ShareUploadView: View {
    let model: ShareUploadModel

    var body: some View {
        NavigationStack {
            List {
                switch model.phase {
                case .loading:
                    ProgressView("Reading the shared files…")
                case .notSignedIn:
                    Text("Open Colophon and sign in to your server first.")
                case .failed(let message):
                    Text(message)
                case .ready:
                    Section {
                        ForEach(model.files, id: \.self) { file in
                            Label(file.lastPathComponent, systemImage: "book.closed")
                        }
                    } footer: {
                        Text("Uploads to \(model.server) as new books. The server reads each book’s title, authors and cover from the file.")
                    }
                case .uploading:
                    Section {
                        ForEach(model.items) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.fileName)
                                Text(Self.describe(item.state)).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    } footer: {
                        Text("Uploads continue in the background. Colophon shows the results under Add Books.")
                    }
                }
            }
            .navigationTitle("Upload to Colophon")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.phase == .uploading ? "Done" : "Cancel") { model.close() }
                }
                if model.phase == .ready {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Upload") { model.upload() }.fontWeight(.semibold)
                    }
                }
            }
        }
    }

    static func describe(_ state: UploadItem.State) -> String {
        switch state {
        case .waiting: "Preparing…"
        case .uploading: "Uploading…"
        case .accepted: "Uploaded; the server is adding it."
        case .inLibrary(_, let title): "In the library as “\(title)”."
        case .formatAdded: "Format added."
        case .failed(let reason): "Not uploaded: \(reason)"
        }
    }
}
