import CWAClient
import Foundation
import LibrarySync
import UploadKit

/// Everything the app knows that an export may describe, as it is in memory: it holds secrets
/// (the account, tokens) so the builder can tell the redactor what to look for. It is never
/// written anywhere; only the `DiagnosticsReport` built from it is.
struct DiagnosticsSnapshot: Sendable {
    var generatedAt = Date()
    var appVersion = ""
    var appBuild = ""
    var buildConfiguration = ""
    var systemName = ""
    var systemVersion = ""
    var deviceModel = ""

    var serverVersion: ServerVersion?
    var permissions: AccountPermissions?
    /// E-reader e-mail addresses the server reported (only used to redact them).
    var eReaderAddresses: [String] = []
    var account: StoredAccount?
    var activeAddressID: UUID?
    var addressStatuses: [UUID: AddressFailover.Status] = [:]
    /// `host:port` keys with a trusted certificate.
    var pinnedCertificates: Set<String> = []
    var availability: ServerAvailability = .available

    var bookCount: Int?
    var shelfCount: Int?
    var magicShelfCount: Int?
    var customColumnCount: Int?
    var downloadedBookCount: Int?
    /// Shelf names (only used to redact them).
    var shelfNames: [String] = []

    var syncActivity: SyncActivity = .idle
    var lastSync: Date?
    var lastFullSync: Date?
    var loginBudget: LoginBudget?

    var koboSync = false
    var koboLink: ReadingCenter.KoboLink = .unknown
    var koboToken: String?
    var prefersKEPUB = false
    var offlineCovers = false
    var offlineCoversOnCellular = false
    /// Settings → Privacy → "Load Cover Previews from Providers" (a flag; no address).
    var providerCoverPreviews = false
    var recentlyAddedTab = false
    var shelvesTab = false

    var uploads: [UploadItem] = []
    var bulkJobs: [BulkJobRecord] = []
    /// Other strings known to be library content (titles of books on screen, a search).
    var userText: [String] = []

    var logRecords: [DiagnosticsLogRecord] = []
    var crashReports: [(report: CrashReportStore.Report, json: Data)] = []
}

/// The export itself. Every runtime string in it is `Scrubbed` (it went through the redactor);
/// the plain `String` and number fields are fixed vocabularies, counts, dates and flags.
struct DiagnosticsReport: Encodable, Sendable {
    static let format = "colophon-diagnostics/1"

    struct AppInfo: Encodable, Sendable {
        var version: String
        var build: String
        var configuration: String
    }

    struct DeviceInfo: Encodable, Sendable {
        var system: String
        var systemVersion: String
        /// The hardware model identifier ("iPhone17,1"), never the device's name.
        var model: String
    }

    struct ServerSummary: Encodable, Sendable {
        var version: String?
        /// tested / untested / unsupported.
        var compatibility: String?
        var permissions: [String]?
        var signInMethod: String?
        var availability: Scrubbed
    }

    /// What the capability probe found (API_NOTES §14): per feature true (offered), false (not
    /// offered) or absent (not known). Versions are re-formatted from parsed numbers.
    struct Capabilities: Encodable, Sendable {
        var probedVersion: String?
        var probedAt: Date
        var complete: Bool
        var singleFieldEdits: Bool?
        var toggleRoutes: Bool?
        var bookDetailsRoute: Bool?
        var opdsFeeds: Bool?
        var magicShelves: Bool?
        var koboSync: Bool?
        var cwaAdminRoutes: Bool?
        var metadataProviders: Bool?
        var uploads: Bool?
    }

    /// Whether this profile may write to the server, by version (`WriteAccessPolicy`), and the
    /// grant given after a write self-check. The book the check used is left out.
    struct WriteAccess: Encodable, Sendable {
        /// allowed / versionUnknown / needsGrant / unsupported.
        var decision: String
        var granted: Bool
        var grantedForVersion: String?
        var grantedAt: Date?
    }

    struct Address: Encodable, Sendable {
        var host: Scrubbed
        var scheme: String
        var port: Int?
        var hasPathPrefix: Bool
        var isPlainHTTP: Bool
        var isPlainHTTPToAnotherMachine: Bool
        var plainHTTPAcknowledged: Bool
        var customHeaderCount: Int
        var certificatePinned: Bool
        var isActive: Bool
        var isVerified: Bool
        var lastProbe: Scrubbed
    }

    struct Library: Encodable, Sendable {
        var books: Int?
        var shelves: Int?
        var magicShelves: Int?
        var customColumns: Int?
        var downloadedBooks: Int?
    }

    struct Sync: Encodable, Sendable {
        var state: String
        var lastError: Scrubbed?
        var lastSync: Date?
        var lastFullSync: Date?
    }

    struct Login: Encodable, Sendable {
        var remainingThisMinute: Int
        var remainingToday: Int
        var usedToday: Int
        var automaticRenewalsToday: Int
        var lastAutomaticRenewal: Date?
        var nextAllowed: Date?
    }

    struct Features: Encodable, Sendable {
        var koboSync: Bool
        var koboLink: Scrubbed
        var koboTokenStored: Bool
        var prefersKEPUB: Bool
        var offlineCovers: Bool
        var offlineCoversOnCellular: Bool
        var providerCoverPreviews: Bool
        var recentlyAddedTab: Bool
        var shelvesTab: Bool
    }

    struct Uploads: Encodable, Sendable {
        var waiting: Int
        var uploading: Int
        var accepted: Int
        var finished: Int
        var failed: Int
        var errors: [Scrubbed]
    }

    struct BulkJob: Encodable, Sendable {
        /// The kind of change ("addTags", "setRead"), never its values.
        var action: String
        var state: String
        var books: Int
        var succeeded: Int
        var unchanged: Int
        var refused: Int
        var failed: Int
        var errors: [Scrubbed]
    }

    struct CrashReport: Encodable, Sendable {
        var receivedAt: Date
        var kinds: [String: Int]
        var payload: JSONValue
    }

    struct Log: Encodable, Sendable {
        var subsystem: String
        var window: String
        var omittedLines: Int
        var lines: [Scrubbed]
    }

    var format = Self.format
    var generatedAt: Date
    var redaction: String
    var app: AppInfo
    var device: DeviceInfo
    var server: ServerSummary
    var capabilities: Capabilities?
    var writeAccess: WriteAccess
    var addresses: [Address]
    var library: Library
    var sync: Sync
    var login: Login?
    var features: Features
    var uploads: Uploads
    var bulkJobs: [BulkJob]
    var crashReports: [CrashReport]
    var log: Log

    static let redactionNote = "Host names and IP addresses are replaced by host-1, host-2, … (host-1 is the first address). "
        + "User names, e-mail addresses, passwords, cookies, tokens, header values, titles, authors, "
        + "shelf and tag names and search text are not included; quoted text, URLs' paths and file paths are removed."

    /// The file's bytes: pretty-printed JSON with sorted keys (stable between exports), dates in ISO 8601.
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
}

/// A JSON value whose strings are all `Scrubbed` (MetricKit payloads in the export).
enum JSONValue: Encodable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case integer(Int64)
    case string(Scrubbed)
    case array([JSONValue])
    case object([(String, JSONValue)])

    /// Converts `JSONSerialization` output; strings go through the redactor. Keys are MetricKit's
    /// own field names.
    static func make(_ value: Any, redactor: inout DiagnosticsRedactor) -> JSONValue {
        switch value {
        case let dictionary as [String: Any]:
            return .object(dictionary.keys.sorted().map { key in (key, make(dictionary[key] as Any, redactor: &redactor)) })
        case let array as [Any]:
            return .array(array.map { make($0, redactor: &redactor) })
        case let string as String:
            return .string(redactor.redact(string))
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
            if CFNumberIsFloatType(number) { return .number(number.doubleValue) }
            return .integer(number.int64Value)
        default:
            return .null
        }
    }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ string: String) { stringValue = string }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    func encode(to encoder: any Encoder) throws {
        switch self {
        case .null:
            var container = encoder.singleValueContainer()
            try container.encodeNil()
        case .bool(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .number(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .integer(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .string(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .array(let values):
            var container = encoder.unkeyedContainer()
            for value in values { try container.encode(value) }
        case .object(let pairs):
            var container = encoder.container(keyedBy: Key.self)
            for (key, value) in pairs { try container.encode(value, forKey: Key(key)) }
        }
    }
}

/// Turns a snapshot into a report. Pure: no I/O, so the redaction is unit-tested end to end.
enum DiagnosticsReportBuilder {
    static func build(_ snapshot: DiagnosticsSnapshot) -> DiagnosticsReport {
        var redactor = makeRedactor(snapshot)
        let account = snapshot.account

        let addresses = (account?.addresses ?? []).map { address in
            describe(address, snapshot: snapshot, verified: account?.verifiedAddressIDs.contains(address.id) == true,
                     redactor: &redactor)
        }

        let server = DiagnosticsReport.ServerSummary(
            version: snapshot.serverVersion?.description,
            compatibility: snapshot.serverVersion?.compatibility.rawValue,
            permissions: snapshot.permissions?.roleNames,
            signInMethod: account?.signIn.rawValue,
            availability: availability(snapshot.availability, redactor: &redactor)
        )

        let sync: DiagnosticsReport.Sync
        switch snapshot.syncActivity {
        case .idle:
            sync = .init(state: "idle", lastError: nil, lastSync: snapshot.lastSync, lastFullSync: snapshot.lastFullSync)
        case .running(let progress):
            sync = .init(state: progress.map { "running: \(phaseName($0.phase))" } ?? "running", lastError: nil,
                         lastSync: snapshot.lastSync, lastFullSync: snapshot.lastFullSync)
        case .failed(let message):
            sync = .init(state: "failed", lastError: redactor.redact(message),
                         lastSync: snapshot.lastSync, lastFullSync: snapshot.lastFullSync)
        }

        let login = snapshot.loginBudget.map { budget in
            DiagnosticsReport.Login(
                remainingThisMinute: budget.remainingThisMinute, remainingToday: budget.remainingToday,
                usedToday: budget.usedToday, automaticRenewalsToday: budget.silentToday,
                lastAutomaticRenewal: budget.lastSilent, nextAllowed: budget.nextAllowed
            )
        }

        let features = DiagnosticsReport.Features(
            koboSync: snapshot.koboSync,
            koboLink: koboLink(snapshot.koboLink, redactor: &redactor),
            koboTokenStored: !(snapshot.koboToken ?? "").isEmpty,
            prefersKEPUB: snapshot.prefersKEPUB,
            offlineCovers: snapshot.offlineCovers,
            offlineCoversOnCellular: snapshot.offlineCoversOnCellular,
            providerCoverPreviews: snapshot.providerCoverPreviews,
            recentlyAddedTab: snapshot.recentlyAddedTab,
            shelvesTab: snapshot.shelvesTab
        )

        let crashReports = snapshot.crashReports.map { entry in
            let object = (try? JSONSerialization.jsonObject(with: entry.json)).map(CrashReportStore.sanitise) ?? [:]
            return DiagnosticsReport.CrashReport(receivedAt: entry.report.receivedAt, kinds: entry.report.kinds,
                                                 payload: JSONValue.make(object, redactor: &redactor))
        }

        let log = DiagnosticsLogRenderer.render(snapshot.logRecords, redactor: &redactor)

        return DiagnosticsReport(
            generatedAt: snapshot.generatedAt,
            redaction: DiagnosticsReport.redactionNote,
            app: .init(version: snapshot.appVersion, build: snapshot.appBuild, configuration: snapshot.buildConfiguration),
            device: .init(system: snapshot.systemName, systemVersion: snapshot.systemVersion, model: snapshot.deviceModel),
            server: server,
            capabilities: capabilities(account?.capabilities),
            writeAccess: writeAccess(version: snapshot.serverVersion ?? account?.capabilities?.version, grant: account?.writeAccess),
            addresses: addresses,
            library: .init(books: snapshot.bookCount, shelves: snapshot.shelfCount, magicShelves: snapshot.magicShelfCount,
                           customColumns: snapshot.customColumnCount, downloadedBooks: snapshot.downloadedBookCount),
            sync: sync,
            login: login,
            features: features,
            uploads: uploads(snapshot.uploads, redactor: &redactor),
            bulkJobs: snapshot.bulkJobs.map { bulkJob($0, redactor: &redactor) },
            crashReports: crashReports,
            log: .init(subsystem: DiagnosticsLogCollector.subsystem, window: "last hour, this launch",
                       omittedLines: log.omitted, lines: log.lines)
        )
    }

    /// A redactor that knows the account's hosts, secrets and the library content at hand.
    static func makeRedactor(_ snapshot: DiagnosticsSnapshot) -> DiagnosticsRedactor {
        let account = snapshot.account
        var hosts: [String] = []
        var secrets: [String] = snapshot.eReaderAddresses
        var userText = snapshot.userText + snapshot.shelfNames
        if let account {
            for address in account.addresses {
                if let host = (try? ServerConfiguration.normalise(address.url))?.host() { hosts.append(host) }
                secrets += address.headers.map(\.value)
                if !address.label.isEmpty { userText.append(address.label) }
            }
            hosts.append(account.cacheHost)
            hosts += account.browserCookies.map { $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            secrets += [account.username, account.password]
            secrets += account.browserCookies.map(\.value)
            if let token = account.koboToken { secrets.append(token) }
        }
        if let token = snapshot.koboToken { secrets.append(token) }
        for item in snapshot.uploads {
            userText.append(item.fileName)
            userText.append((item.fileName as NSString).deletingPathExtension)
            if case .inLibrary(_, let title) = item.state { userText.append(title) }
        }
        for job in snapshot.bulkJobs {
            userText += job.titles.values
            userText += actionValues(job.action)
        }
        return DiagnosticsRedactor(hosts: hosts, secrets: secrets, userText: userText)
    }

    // MARK: - Parts

    static func capabilities(_ found: ServerCapabilities?) -> DiagnosticsReport.Capabilities? {
        guard let found else { return nil }
        return .init(probedVersion: found.version?.description, probedAt: found.probedAt, complete: found.isComplete,
                     singleFieldEdits: found.singleFieldEdits, toggleRoutes: found.toggleRoutes,
                     bookDetailsRoute: found.bookDetailsRoute, opdsFeeds: found.opdsFeeds, magicShelves: found.magicShelves,
                     koboSync: found.koboSync, cwaAdminRoutes: found.cwaAdminRoutes,
                     metadataProviders: found.metadataProviders, uploads: found.uploads)
    }

    static func writeAccess(version: ServerVersion?, grant: WriteAccessGrant?) -> DiagnosticsReport.WriteAccess {
        let decision = switch WriteAccessPolicy.decide(version: version, grant: grant) {
        case .allowed: "allowed"
        case .versionUnknown: "versionUnknown"
        case .needsGrant: "needsGrant"
        case .unsupported: "unsupported"
        }
        // The grant stores `ServerVersion.description`; only a value that parses back is written.
        return .init(decision: decision, granted: grant != nil,
                     grantedForVersion: grant.flatMap { ServerVersion($0.version)?.description },
                     grantedAt: grant?.grantedAt)
    }

    private static func describe(_ address: ServerAddress, snapshot: DiagnosticsSnapshot, verified: Bool,
                                 redactor: inout DiagnosticsRedactor) -> DiagnosticsReport.Address {
        let url = try? ServerConfiguration.normalise(address.url)
        let scheme = url?.scheme?.lowercased()
        let knownScheme = (scheme == "http" || scheme == "https") ? scheme! : "other"
        let host = url?.host() ?? ""
        let defaultPort = knownScheme == "http" ? 80 : 443
        let port = url?.port
        let pinned = snapshot.pinnedCertificates.contains(CertificateTrustStore.key(host: host, port: port ?? defaultPort))
        let path = url?.path() ?? ""
        return DiagnosticsReport.Address(
            host: redactor.placeholder(forHost: host),
            scheme: knownScheme,
            port: port,
            hasPathPrefix: !(path.isEmpty || path == "/"),
            isPlainHTTP: knownScheme == "http",
            isPlainHTTPToAnotherMachine: address.isPlainHTTPToAnotherMachine,
            plainHTTPAcknowledged: address.plainHTTPAcknowledged,
            customHeaderCount: address.headers.count,
            certificatePinned: pinned,
            isActive: snapshot.activeAddressID == address.id,
            isVerified: verified,
            lastProbe: probe(snapshot.addressStatuses[address.id] ?? .unknown, redactor: &redactor)
        )
    }

    static func probe(_ status: AddressFailover.Status, redactor: inout DiagnosticsRedactor) -> Scrubbed {
        switch status {
        case .unknown:
            return .constant("not probed")
        case .usable(let latency):
            return redactor.redact("usable, \(Int((latency * 1000).rounded())) ms")
        case .unusable(let problem):
            guard let problem else { return .constant("unusable") }
            return redactor.redact("unusable: " + problemText(problem, redactor: &redactor))
        case .differentLibrary(let reason):
            return redactor.redact("leads to another library: \(reason)")
        case .unchecked(let reason):
            return redactor.redact("could not be checked: \(reason)")
        case .needsSignIn:
            return .constant("answers; needs its own sign-in")
        }
    }

    private static func problemText(_ problem: AddressProbeResult.Problem, redactor: inout DiagnosticsRedactor) -> String {
        switch problem {
        case .nameNotFound: "name not found"
        case .noAnswer(let detail): "no answer (\(detail))"
        case .offline: "device offline"
        case .tls(let detail): "TLS failed (\(detail))"
        case .untrustedCertificate: "untrusted certificate"
        case .certificateChanged: "certificate changed since it was trusted"
        case .plainHTTPNotAllowed: "plain HTTP not accepted for this address"
        case .redirectedElsewhere(let host, let product): "sent to a gateway's sign-in (\(redactor.placeholder(forHost: host).text)\(product.map { ", \($0)" } ?? ""))"
        case .gatewayRefused(let status): "gateway refused (HTTP \(status))"
        case .proxyPassword: "the proxy asks for its own password (HTTP Basic)"
        case .notCWA(let detail): "not CWA (\(detail))"
        }
    }

    private static func availability(_ availability: ServerAvailability, redactor: inout DiagnosticsRedactor) -> Scrubbed {
        switch availability {
        case .available: .constant("available")
        case .checking: .constant("checking")
        case .unavailable(.deviceOffline, _): .constant("unavailable: device offline")
        case .unavailable(.serverUnreachable(let message), _): redactor.redact("unavailable: server unreachable (\(message))")
        }
    }

    private static func koboLink(_ link: ReadingCenter.KoboLink, redactor: inout DiagnosticsRedactor) -> Scrubbed {
        switch link {
        case .unknown: .constant("unknown")
        case .linked: .constant("linked")
        case .off: .constant("off")
        case .serverDisabled: .constant("server's Kobo sync is off")
        case .invalidToken: .constant("token refused")
        case .failed(let message): redactor.redact("failed: \(message)")
        }
    }

    private static func phaseName(_ phase: SyncPhase) -> String { phase.rawValue }

    private static func uploads(_ items: [UploadItem], redactor: inout DiagnosticsRedactor) -> DiagnosticsReport.Uploads {
        var result = DiagnosticsReport.Uploads(waiting: 0, uploading: 0, accepted: 0, finished: 0, failed: 0, errors: [])
        for item in items {
            switch item.state {
            case .waiting: result.waiting += 1
            case .uploading: result.uploading += 1
            case .accepted: result.accepted += 1
            case .inLibrary, .formatAdded: result.finished += 1
            case .failed(let message):
                result.failed += 1
                result.errors.append(redactor.redact(message))
            }
        }
        result.errors = unique(result.errors)
        return result
    }

    private static func bulkJob(_ record: BulkJobRecord, redactor: inout DiagnosticsRedactor) -> DiagnosticsReport.BulkJob {
        var job = DiagnosticsReport.BulkJob(action: actionKind(record.action), state: record.state.rawValue,
                                            books: record.bookIDs.count, succeeded: 0, unchanged: 0, refused: 0,
                                            failed: 0, errors: [])
        for outcome in record.outcomes.values {
            switch outcome {
            case .succeeded: job.succeeded += 1
            case .unchanged: job.unchanged += 1
            case .refused(let reason):
                job.refused += 1
                job.errors.append(redactor.redact(reason))
            case .failed(let message):
                job.failed += 1
                job.errors.append(redactor.redact(message))
            }
        }
        job.errors = unique(job.errors)
        return job
    }

    /// The action's case name only: its values (tags, names, shelves) are library content.
    static func actionKind(_ action: BulkAction) -> String {
        switch action {
        case .addTags: "addTags"
        case .removeTags: "removeTags"
        case .setSeries: "setSeries"
        case .setAuthor: "setAuthor"
        case .setPublisher: "setPublisher"
        case .setLanguage: "setLanguage"
        case .addToShelf: "addToShelf"
        case .removeFromShelf: "removeFromShelf"
        case .setRead(let read): read ? "markRead" : "markUnread"
        case .setArchived(let archived): archived ? "archive" : "unarchive"
        case .sendToEReader: "sendToEReader"
        }
    }

    private static func actionValues(_ action: BulkAction) -> [String] {
        switch action {
        case .addTags(let tags), .removeTags(let tags): tags
        case .setSeries(let name, _), .setAuthor(let name), .setPublisher(let name), .setLanguage(let name): [name]
        case .addToShelf(_, let name), .removeFromShelf(_, let name): [name]
        default: []
        }
    }

    /// The first 20 distinct messages, in order.
    private static func unique(_ values: [Scrubbed]) -> [Scrubbed] {
        var seen: Set<String> = []
        return Array(values.filter { seen.insert($0.text).inserted }.prefix(20))
    }
}
