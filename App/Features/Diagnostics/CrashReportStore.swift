import CryptoKit
import CWAClient
import Foundation
import os

/// MetricKit diagnostic payloads (crashes, hangs, CPU and disk-write exceptions, slow launches)
/// kept as JSON files in the app's own container (`Application Support/Colophon/Diagnostics`,
/// not the App Group: the extensions have no use for them). Only the newest `maximumCount`
/// files are kept, within `maximumBytes` in total. Nothing is sent anywhere; reports leave the
/// device only inside a diagnostics export the user shares.
///
/// What a payload contains (Apple's `MXDiagnosticPayload.jsonRepresentation()`): the period it
/// covers; per diagnostic the app version and build, OS version, device type, region format,
/// platform architecture, whether it is a TestFlight build, the exception type, code and signal,
/// a termination reason, and call stacks (binary names and UUIDs, memory offsets). Hangs add their
/// duration; CPU and disk exceptions the CPU time or bytes written. An Objective-C exception's
/// reason can quote runtime values (a key, a title), so `composedMessage` and `arguments` are
/// removed before the file is written; the class name, exception name and the constant format
/// string stay.
struct CrashReportStore: Sendable {
    struct Report: Sendable, Equatable, Identifiable {
        var url: URL
        var receivedAt: Date
        var byteCount: Int
        /// Diagnostic kinds and their counts ("crash": 1, "hang": 2).
        var kinds: [String: Int]
        var id: URL { url }
    }

    let directory: URL
    var maximumCount = 10
    var maximumBytes = 2 * 1024 * 1024

    private static let logger = Logger(subsystem: "com.jackabee.colophon", category: "Diagnostics")
    /// Keys removed anywhere in a payload: text that can quote runtime values.
    static let removedKeys: Set<String> = ["composedMessage", "arguments"]

    init(directory: URL, maximumCount: Int = 10, maximumBytes: Int = 2 * 1024 * 1024) {
        self.directory = directory
        self.maximumCount = maximumCount
        self.maximumBytes = maximumBytes
    }

    /// `Application Support/Colophon/Diagnostics` in the app's own container.
    static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Colophon/Diagnostics", isDirectory: true)
    }

    enum SaveResult: Equatable {
        case saved(URL)
        /// The same payload is already stored (MetricKit also hands out past payloads at launch).
        case duplicate
        /// Not a JSON object, or larger than the whole budget on its own.
        case rejected
    }

    /// Stores one payload (its JSON representation), then prunes.
    @discardableResult
    func save(payload: Data, receivedAt: Date = Date()) -> SaveResult {
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let sanitised = try? JSONSerialization.data(withJSONObject: Self.sanitise(object), options: [.sortedKeys])
        else { return .rejected }
        guard sanitised.count <= maximumBytes else { return .rejected }
        let digest = SHA256.hash(data: sanitised).map { String(format: "%02x", $0) }.joined().prefix(16)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if let existing = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
               existing.contains(where: { $0.hasSuffix("-\(digest).json") }) {
                return .duplicate
            }
            let url = directory.appendingPathComponent("\(Self.stamp(receivedAt))-\(digest).json")
            try sanitised.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutable = url
            try? mutable.setResourceValues(values)
            prune()
            return FileManager.default.fileExists(atPath: url.path) ? .saved(url) : .rejected
        } catch {
            Self.logger.error("Could not store a diagnostic report: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
            return .rejected
        }
    }

    /// The stored reports, newest first.
    func reports() -> [Report] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names.filter { $0.hasSuffix(".json") }.sorted(by: >).compactMap { name in
            let url = directory.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url) else { return nil }
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            return Report(url: url, receivedAt: Self.date(fromName: name) ?? .distantPast,
                          byteCount: data.count, kinds: Self.kinds(in: object))
        }
    }

    var count: Int { reports().count }

    /// Deletes every stored report.
    func deleteAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Keeps the newest `maximumCount` reports within `maximumBytes`.
    func prune() {
        var total = 0
        for (index, report) in reports().enumerated() {
            total += report.byteCount
            if index >= maximumCount || total > maximumBytes {
                try? FileManager.default.removeItem(at: report.url)
            }
        }
    }

    // MARK: - Content

    /// Removes `removedKeys` at any depth.
    static func sanitise(_ value: Any) -> Any {
        if let dictionary = value as? [String: Any] {
            var result: [String: Any] = [:]
            for (key, inner) in dictionary where !removedKeys.contains(key) {
                result[key] = sanitise(inner)
            }
            return result
        }
        if let array = value as? [Any] { return array.map(sanitise) }
        return value
    }

    /// "crashDiagnostics": [a, b] → "crash": 2.
    static func kinds(in payload: [String: Any]) -> [String: Int] {
        var kinds: [String: Int] = [:]
        for (key, value) in payload where key.hasSuffix("Diagnostics") {
            guard let list = value as? [Any], !list.isEmpty else { continue }
            let name = String(key.dropLast("Diagnostics".count))
                .replacingOccurrences(of: "Exception", with: "")
            kinds[name, default: 0] += list.count
        }
        return kinds
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss.SSS"
        return formatter.string(from: date)
    }

    private static func date(fromName name: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss.SSS"
        return name.split(separator: "-").first.flatMap { formatter.date(from: String($0)) }
    }
}
