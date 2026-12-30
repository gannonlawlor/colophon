import CWAClient
import Foundation
import os

/// Sends staged uploads with a background `URLSession`, streaming each request body from its
/// file in the App Group, so an upload continues when the share extension closes or the app
/// goes to the background. Results are written to the inbox; whoever is running (the extension,
/// or the app relaunched for the session's events) records them.
public final class BackgroundUploader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// Background session identifiers: one per process, so the app and the extension never
    /// open the same session at once. The app reconnects to the extension's session when the
    /// system relaunches it for that session's events.
    public static let appSessionIdentifier = "com.jackabee.colophon.upload.app"
    public static let extensionSessionIdentifier = "com.jackabee.colophon.upload.extension"

    public let identifier: String
    public let inbox: UploadInbox
    /// Called (on any thread) whenever an upload's state or progress changes.
    public var onChange: (@Sendable (UUID) -> Void)?

    private let lock = NSLock()
    private var responses: [Int: Data] = [:]
    private var progress: [UUID: Double] = [:]
    private var eventsCompletion: (() -> Void)?
    private var session: URLSession!
    private let trust: CertificateTrustStore?
    private let logger = Logger(subsystem: "com.jackabee.colophon", category: "Upload")

    /// - Parameters:
    ///   - appGroup: the shared container the session's files live in (required for an extension).
    ///   - cookieStorage: the App Group cookie storage shared with the app's client.
    ///   - background: `false` for an ordinary session (unit tests).
    ///   - trust: certificates trusted on first use (a self-signed server), shared with the app.
    public init(identifier: String, appGroup: String?, inbox: UploadInbox, cookieStorage: HTTPCookieStorage?,
                trust: CertificateTrustStore? = nil, background: Bool = true) {
        self.identifier = identifier
        self.inbox = inbox
        self.trust = trust
        super.init()
        let configuration: URLSessionConfiguration = background ? .background(withIdentifier: identifier) : .ephemeral
        if background {
            configuration.sharedContainerIdentifier = appGroup
            configuration.sessionSendsLaunchEvents = true
            configuration.isDiscretionary = false
        }
        if let cookieStorage {
            configuration.httpCookieStorage = cookieStorage
        }
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        configuration.timeoutIntervalForRequest = 600
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    /// Fraction sent of a running upload.
    public func fractionSent(_ id: UUID) -> Double? {
        lock.withLock { progress[id] }
    }

    /// Starts sending the item's body (`inbox.bodyURL(for:)`) with `request`.
    public func start(_ item: UploadItem, request: URLRequest) {
        let task = session.uploadTask(with: request, fromFile: inbox.bodyURL(for: item.id))
        task.taskDescription = item.id.uuidString
        inbox.update(item.id) { $0.state = .uploading }
        task.resume()
        logger.info("Upload started: \(item.fileName, privacy: .private) (\(item.byteCount) bytes)")
        onChange?(item.id)
    }

    /// Ids of uploads this session is still sending (after a relaunch, from the system's list).
    public func runningUploadIDs() async -> Set<UUID> {
        let tasks = await session.allTasks
        return Set(tasks.filter { $0.state == .running || $0.state == .suspended }
            .compactMap { $0.taskDescription.flatMap(UUID.init(uuidString:)) })
    }

    /// The app was relaunched for this session's events: call `completion` once they are delivered.
    public func handleEvents(completion: @escaping () -> Void) {
        lock.withLock { eventsCompletion = completion }
    }

    // MARK: - URLSession delegate

    /// A self-signed server's certificate is accepted only when the user trusted it for that
    /// address (the same pins the app's client uses).
    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let (disposition, credential) = trust?.handle(challenge) ?? (.performDefaultHandling, nil)
        completionHandler(disposition, credential)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock { responses[dataTask.taskIdentifier, default: Data()].append(data) }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                           totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard let id = task.taskDescription.flatMap(UUID.init(uuidString:)), totalBytesExpectedToSend > 0 else { return }
        lock.withLock { progress[id] = Double(totalBytesSent) / Double(totalBytesExpectedToSend) }
        onChange?(id)
    }

    /// Redirects are answers (a 302 to `/login` means the session ended), not something to follow.
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? {
        nil
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let body = lock.withLock { responses.removeValue(forKey: task.taskIdentifier) } ?? Data()
        guard let id = task.taskDescription.flatMap(UUID.init(uuidString:)) else { return }
        lock.withLock { _ = progress.removeValue(forKey: id) }
        let state: UploadItem.State
        if let error {
            state = .failed("The upload didn’t finish: \(error.localizedDescription)")
        } else if let http = task.response as? HTTPURLResponse {
            switch UploadAnswer.parse(status: http.statusCode, body: body, redirectLocation: http.value(forHTTPHeaderField: "Location")) {
            case .accepted: state = .accepted
            case .formatAdded(let bookID): state = .formatAdded(bookID: bookID)
            case .refused(let reason): state = .failed(reason)
            }
        } else {
            state = .failed("The server didn’t answer.")
        }
        inbox.update(id) { item in
            // Calibre-Web answers a new book with that book's page, as for an added format.
            if case .formatAdded = state, item.target == .newBook {
                item.state = .accepted
            } else {
                item.state = state
            }
        }
        if case .failed = state {
            inbox.removeBody(id) // keep the staged file for Retry (a session that ended is the usual case)
        } else {
            inbox.removeFiles(id)
        }
        logger.info("Upload finished: \(state.logName, privacy: .public)")
        onChange?(id)
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let completion = lock.withLock { () -> (() -> Void)? in
            defer { eventsCompletion = nil }
            return eventsCompletion
        }
        if let completion {
            // UIKit's handler is not marked Sendable; it must run on the main thread.
            nonisolated(unsafe) let call = completion
            DispatchQueue.main.async { call() }
        }
    }
}

/// Prepares and starts one staged upload: writes the body file, asks the client for a request
/// with a fresh CSRF token (logging in again if the session ended), and hands both to the
/// background session. Failures before sending are recorded on the item.
public enum UploadStarter {
    public static func start(_ item: UploadItem, client: CWAClient, uploader: BackgroundUploader) async {
        let inbox = uploader.inbox
        do {
            // The request first: it signs in again if needed, and finds out about a server updated
            // to CWA 5, which decides the body's layout.
            let boundary = MultipartFileWriter.newBoundary()
            let request = try await client.uploadRequest(boundary: boundary)
            if client.usesJSONAPI, item.target != .newBook { throw CWAError.rejected(CWAClient.noFormatUploads) }
            try MultipartFileWriter.write(file: inbox.stagedFile(item), fileName: item.fileName, target: item.target, jsonAPI: client.usesJSONAPI,
                                          boundary: boundary, to: inbox.bodyURL(for: item.id))
            uploader.start(item, request: request)
        } catch {
            inbox.update(item.id) { $0.state = .failed(message(for: error)) }
            inbox.removeBody(item.id)
            uploader.onChange?(item.id)
        }
    }

    static func message(for error: any Error) -> String {
        if let error = error as? CWAError {
            switch error {
            case .forbidden: return "Your account doesn’t have the upload permission."
            case .unauthorized, .rateLimited: return "Not signed in: \(error.localizedDescription) Open Colophon to sign in, then retry."
            default: return error.localizedDescription
            }
        }
        return error.localizedDescription
    }
}
