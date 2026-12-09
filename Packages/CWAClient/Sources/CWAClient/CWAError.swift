import Foundation

/// Every failure `CWAClient` reports. Callers switch on this; nothing else escapes the client
/// except `CancellationError` when the calling task is cancelled.
public enum CWAError: Error, Sendable, Equatable {
    /// Not signed in, the session expired and could not be renewed, or the credentials were rejected.
    case unauthorized(UnauthorizedReason)
    /// The account lacks the role the route needs (HTTP 403).
    case forbidden
    /// A login was refused, either by the server's limiter or by the client's local guard
    /// (which keeps the app under CWA's 3-per-minute / 40-per-day limit).
    /// `retryAfter` is the earliest moment another attempt is allowed, when known.
    case rateLimited(retryAfter: Date?)
    /// The server answered with something this client does not understand (wrong product,
    /// unsupported version, or an unexpected response shape such as HTML where JSON was expected).
    case unsupportedServer(String)
    /// The server answered with an error status the client does not map to anything more specific.
    case server(status: Int, message: String?)
    /// The request did not reach the server or no response came back.
    case network(NetworkFailure)
    /// The response had the expected kind but a body that could not be decoded.
    case decoding(String)
    /// The server refused a write and said why: a `success: false` answer, an error flash, or a
    /// 400 with a plain-text reason (for example "Book is already part of the shelf").
    case rejected(String)
    /// The session had ended while a write was on its way (with strong session protection, a
    /// change of network does this) and the client signed in again. The write was refused by
    /// the server's sign-in check, so it did not happen, and it is **not** sent again: the caller
    /// re-reads and decides (a toggle sent twice would undo itself).
    case sessionRenewed
    /// The server's certificate is not trusted by the system and the user has not trusted it for
    /// this address yet (trust on first use, Phase 7 B4).
    case untrustedCertificate(CertificateInfo)
    /// The certificate differs from the one the user trusted for this address. Requests are
    /// blocked until the user decides (it can be an attack).
    case certificateChanged(pinned: CertificateInfo, presented: CertificateInfo)

    /// Why a request is unauthorised.
    public enum UnauthorizedReason: String, Sendable, Equatable {
        /// The server rejected the username or password.
        case invalidCredentials
        /// The session expired and silent re-authentication was not possible
        /// (no credential provider, no stored credentials, or it already failed once).
        case sessionExpired
        /// No credentials are available to log in with.
        case noCredentials
    }

    /// A transport-level failure, reduced to what the UI needs.
    public struct NetworkFailure: Sendable, Equatable {
        /// The `URLError.Code` raw value, or 0 when the error was not a `URLError`.
        public var code: Int
        public var description: String

        public init(code: Int, description: String) {
            self.code = code
            self.description = description
        }

        /// True when the device appears to be offline (as opposed to the server being down).
        public var isOffline: Bool {
            code == URLError.notConnectedToInternet.rawValue
                || code == URLError.networkConnectionLost.rawValue
                || code == URLError.dataNotAllowed.rawValue
        }
    }
}

extension CWAError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unauthorized(.invalidCredentials):
            return "The server rejected the username or password."
        case .unauthorized(.sessionExpired):
            return "The session expired. Please sign in again."
        case .unauthorized(.noCredentials):
            return "Please sign in."
        case .forbidden:
            return "This account is not allowed to do that."
        case .rateLimited(let retryAfter):
            if let retryAfter {
                let seconds = max(1, Int(retryAfter.timeIntervalSinceNow.rounded(.up)))
                return "Too many sign-in attempts. Try again in \(seconds) seconds."
            }
            return "Too many sign-in attempts. Try again later."
        case .unsupportedServer(let detail):
            return "The server is not a supported Calibre-Web-Automated version (\(detail))."
        case .server(let status, let message):
            if let message, !message.isEmpty { return "Server error \(status): \(message)" }
            return "Server error \(status)."
        case .network(let failure):
            return failure.description
        case .decoding(let detail):
            return "Unexpected response from the server (\(detail))."
        case .rejected(let message):
            return message
        case .sessionRenewed:
            return "The connection to the server was renewed (the network changed), so this change wasn’t sent. Colophon signed in again; try once more."
        case .untrustedCertificate(let info):
            return "The certificate of \(info.host) is not trusted. Check its fingerprint and trust it in Settings → Server Addresses (Test)."
        case .certificateChanged(_, let presented):
            return "The certificate of \(presented.host) has changed since you trusted it. Colophon stopped connecting: this can mean someone is intercepting the connection. Check the server, then decide in Settings → Server Addresses."
        }
    }
}

extension CWAError {
    /// Maps any error thrown below the client into a `CWAError`, leaving cancellation alone.
    static func wrap(_ error: any Error) -> any Error {
        if error is CWAError || error is CancellationError { return error }
        if let urlError = error as? URLError {
            if urlError.code == .cancelled { return CancellationError() }
            return CWAError.network(.init(code: urlError.code.rawValue, description: urlError.localizedDescription))
        }
        return CWAError.network(.init(code: 0, description: error.localizedDescription))
    }
}
