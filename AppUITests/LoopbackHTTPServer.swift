import Foundation
import Network

/// A tiny HTTP server on 127.0.0.1 in the UI test runner, standing in for "somewhere on the
/// internet" (a provider's image host, a web font, a tracking pixel). It records every request
/// line it receives and answers with a small body chosen by the path's extension. Nothing leaves
/// the machine: the app in the simulator connects to the Mac's loopback interface.
final class LoopbackHTTPServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "LoopbackHTTPServer")
    private let lock = NSLock()
    private var _requests: [String] = []
    private(set) var port: UInt16 = 0

    /// Request lines received so far ("GET /cover-1.png").
    var requests: [String] { lock.withLock { _requests } }
    /// Request paths received so far.
    var paths: [String] { requests.compactMap { $0.split(separator: " ").dropFirst().first.map(String.init) } }

    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
        port = listener.port?.rawValue ?? 0
    }

    deinit { listener.cancel() }

    func url(_ path: String) -> String { "http://127.0.0.1:\(port)\(path)" }

    func reset() { lock.withLock { _requests = [] } }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                let line = head.components(separatedBy: "\r\n").first ?? ""
                self.lock.withLock { self._requests.append(line) }
                self.respond(to: line, on: connection)
            } else if complete || error != nil {
                connection.cancel()
            } else {
                self.receive(connection, buffer: buffer)
            }
        }
    }

    private func respond(to line: String, on connection: NWConnection) {
        let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let (type, body): (String, Data) = switch (path as NSString).pathExtension.lowercased() {
        case "png", "jpg": ("image/png", Self.png)
        case "css": ("text/css", Data("body { background: rgb(255, 0, 0) !important; }".utf8))
        case "js": ("text/javascript", Data("document.title = 'remote script ran';".utf8))
        case "woff", "woff2", "ttf", "otf": ("font/woff2", Data(repeating: 0, count: 64))
        default: ("text/html", Data("<html><body><p>Remote page</p></body></html>".utf8))
        }
        var head = "HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n"
        head += "Access-Control-Allow-Origin: *\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }
}
