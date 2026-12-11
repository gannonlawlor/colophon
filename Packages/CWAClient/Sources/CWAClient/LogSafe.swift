import Foundation

/// Text that may be logged with `privacy: .public`.
///
/// On a public build, public log values are readable by anyone who connects the device to a Mac,
/// and they are part of every sysdiagnose. The app's rule (ARCHITECTURE.md, "Conventions"): counts,
/// durations, states, HTTP status codes, fixed words and ids may be public; anything that came
/// from the user's library, account, server address or typing is private. An error's
/// `localizedDescription` often carries such text (a server's refusal message, a certificate's
/// host name, a file name), so it is logged `.private` and this summary next to it as public.
/// `scripts/check-log-privacy.py` (run by `make test`) accepts these functions anywhere.
public enum LogSafe {
    /// A summary of `error` made only of type names, case names and numeric codes: never the
    /// associated strings. `CWAError.rejected("…")` → `CWAError.rejected`,
    /// `URLError(-1001)` → `NSURLErrorDomain -1001`, `CWAError.server(404)` → `CWAError.server(404)`.
    public static func error(_ error: any Error) -> String {
        describe(error, depth: 0)
    }

    /// The route of a request path without anything that could identify a book, a token or the
    /// user's words: the leading segments made of lower-case words, up to the first one that is
    /// not (a number, a UUID, a hex token, a provider id with capitals, a file name), then "/…".
    /// The query is dropped. `/ajax/editbooks/title` stays; `/download/12/epub` → `/download/…`;
    /// `/kobo/<token>/v1/…` → `/kobo/…`.
    public static func route(_ path: String) -> String {
        let withoutQuery = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        let segments = withoutQuery.split(separator: "/", omittingEmptySubsequences: true)
        var kept: [Substring] = []
        for segment in segments {
            guard kept.count < 3, isRouteWord(segment) else { break }
            kept.append(segment)
        }
        let head = "/" + kept.joined(separator: "/")
        return kept.count < segments.count ? (kept.isEmpty ? "/…" : head + "/…") : head
    }

    private static func isRouteWord(_ segment: Substring) -> Bool {
        guard (1...24).contains(segment.count),
              segment.allSatisfy({ ("a"..."z").contains($0) || $0 == "_" || $0 == "-" }) else { return false }
        // A word made only of hex letters (and dashes) could be a token or a UUID that happens to
        // contain no digits; real route words that look like this are rare enough to lose.
        let hexOnly = segment.allSatisfy { "abcdef-".contains($0) }
        return !(hexOnly && segment.count >= 8)
    }

    private static func isIdentifier(_ text: String) -> Bool {
        guard let first = text.first, first.isLetter || first == "_", text.count <= 64 else { return false }
        return text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    private static func describe(_ error: any Error, depth: Int) -> String {
        if let safe = error as? any LogSafeError { return safe.logSafeDescription }
        if error is CancellationError { return "CancellationError" }
        let type = Swift.type(of: error)
        let nsError = error as NSError
        // Objective-C errors and Foundation's wrappers (URLError, CocoaError, POSIXError): the
        // domain and code are fixed vocabulary; userInfo (failing URL, file path) is left out.
        if type is NSError.Type || error is URLError || error is CocoaError || error is POSIXError {
            return "\(nsError.domain) \(nsError.code)"
        }
        let typeName = String(describing: type)
        let mirror = Mirror(reflecting: error)
        if mirror.displayStyle == .enum {
            // A case with a payload: the label is the case name; a nested error is summarised too.
            if let child = mirror.children.first, let label = child.label {
                if depth < 3, let inner = child.value as? any Error {
                    return "\(typeName).\(label)(\(describe(inner, depth: depth + 1)))"
                }
                if let tuple = Mirror(reflecting: child.value).children.first?.value as? any Error, depth < 3 {
                    return "\(typeName).\(label)(\(describe(tuple, depth: depth + 1)))"
                }
                return "\(typeName).\(label)"
            }
            // A case without a payload prints its name, unless the type describes itself (its
            // description could hold anything). Checked on `Any`: the static type `any Error`
            // looks CustomStringConvertible to the compiler because of NSError bridging. The
            // identifier check is a second guard.
            let value: Any = error
            let name = String(describing: error)
            if !(value is CustomStringConvertible), !(value is CustomDebugStringConvertible),
               !(value is any TextOutputStreamable), isIdentifier(name) {
                return "\(typeName).\(name)"
            }
        }
        return "\(typeName) \(nsError.code)"
    }
}

/// An error that knows its own log-safe summary (see `LogSafe.error`).
public protocol LogSafeError: Error {
    /// Type and case names and numbers only; never text from the server, the library or the user.
    var logSafeDescription: String { get }
}

extension CWAError: LogSafeError {
    public var logSafeDescription: String {
        switch self {
        case .unauthorized(let reason): "CWAError.unauthorized(\(reason.rawValue))"
        case .forbidden: "CWAError.forbidden"
        case .rateLimited(let retryAfter): retryAfter == nil ? "CWAError.rateLimited" : "CWAError.rateLimited(retryAfter)"
        case .unsupportedServer: "CWAError.unsupportedServer"
        case .server(let status, _): "CWAError.server(\(status))"
        case .network(let failure): "CWAError.network(\(failure.code))"
        case .decoding: "CWAError.decoding"
        case .rejected: "CWAError.rejected"
        case .sessionRenewed: "CWAError.sessionRenewed"
        case .untrustedCertificate: "CWAError.untrustedCertificate"
        case .certificateChanged: "CWAError.certificateChanged"
        }
    }
}
