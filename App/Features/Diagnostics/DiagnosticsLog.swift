import Foundation
import OSLog

/// One log entry as `OSLogStore` gives it, before redaction: the constant format string the
/// developer wrote and its arguments.
struct DiagnosticsLogRecord: Sendable, Equatable {
    enum Argument: Sendable, Equatable {
        /// A number (ids, counts, durations, status codes): kept.
        case number(String)
        /// A string or object logged with `privacy: .public`: redacted, or dropped in categories that
        /// log library content.
        case publicText(String)
        /// A value the system redacted, or that was not marked public.
        case privateValue
    }

    var date: Date
    var category: String
    var level: String
    var format: String
    var arguments: [Argument]
}

/// Builds the export's log lines from records: the format text is kept, each argument is redacted
/// on its own. Pure.
enum DiagnosticsLogRenderer {
    /// Categories whose public strings are library content (titles, authors, search queries,
    /// file names, shelf names). Their string arguments are dropped whole, numbers are kept.
    static let contentCategories: Set<String> = [
        "MetadataFetch", "Upload", "Uploads", "ShareUpload", "Reader", "Reading", "BookEditor",
        "LibraryActions", "BulkJob", "BulkJobs", "SendTo", "Spotlight", "Widget",
    ]

    /// At most this many lines (the newest) and this many UTF-8 bytes of lines in an export.
    static let maximumLines = 400
    static let maximumBytes = 96 * 1024

    struct Output: Equatable {
        var lines: [Scrubbed]
        /// Lines left out by the caps (the oldest).
        var omitted: Int
    }

    static func render(_ records: [DiagnosticsLogRecord], redactor: inout DiagnosticsRedactor,
                       maximumLines: Int = maximumLines, maximumBytes: Int = maximumBytes) -> Output {
        let newestFirst = records.sorted { $0.date > $1.date }
        var kept: [Scrubbed] = []
        var bytes = 0
        for record in newestFirst {
            guard kept.count < maximumLines else { break }
            let line = render(record, redactor: &redactor)
            let size = line.text.utf8.count + 1
            guard bytes + size <= maximumBytes else { break }
            bytes += size
            kept.append(line)
        }
        return Output(lines: kept.reversed(), omitted: records.count - kept.count)
    }

    static func render(_ record: DiagnosticsLogRecord, redactor: inout DiagnosticsRedactor) -> Scrubbed {
        let stripsText = contentCategories.contains(record.category)
        var values = record.arguments.makeIterator()
        let message = substitute(format: record.format) { () -> String in
            switch values.next() {
            case .number(let text)?: return text
            case .publicText(let text)?: return stripsText ? "‹text›" : redactor.redact(text).text
            case .privateValue?, nil: return "‹private›"
            }
        }
        let time = record.date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))
        // Time, level and category are the app's own; the message is built from the constant
        // format text and arguments redacted one by one, and goes through the redactor once more.
        return redactor.logLine(prefix: "\(time) \(record.level) [\(record.category)] ", message: message)
    }

    /// Replaces each printf-style placeholder of an `os_log` format (`%{public}s`, `%ld`, `%@`,
    /// `%.1f`, …) with the next value; `%%` is a percent sign.
    static func substitute(format: String, next: () -> String) -> String {
        var result = ""
        var index = format.startIndex
        while index < format.endIndex {
            let character = format[index]
            guard character == "%" else {
                result.append(character)
                index = format.index(after: index)
                continue
            }
            var cursor = format.index(after: index)
            guard cursor < format.endIndex else { result.append("%"); break }
            if format[cursor] == "%" {
                result.append("%")
                index = format.index(after: cursor)
                continue
            }
            if format[cursor] == "{", let close = format[cursor...].firstIndex(of: "}") {
                cursor = format.index(after: close)
            }
            // Flags, width, precision and length modifiers, then the conversion.
            while cursor < format.endIndex, "-+ #0123456789.*hlqLjztv'".contains(format[cursor]) {
                cursor = format.index(after: cursor)
            }
            guard cursor < format.endIndex else { result.append(next()); break }
            result.append(next())
            index = format.index(after: cursor)
        }
        return result
    }
}

/// Reads this process's recent log entries of the app's subsystem from `OSLogStore`.
enum DiagnosticsLogCollector {
    static let subsystem = "com.jackabee.colophon"

    /// Entries from the last `window` seconds (default one hour), oldest first. Runs off the main
    /// actor; `OSLogStore` can take a moment. Returns an empty list if the store cannot be read.
    static func collect(window: TimeInterval = 3600, now: Date = Date()) -> [DiagnosticsLogRecord] {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier) else { return [] }
        let position = store.position(date: now.addingTimeInterval(-window))
        let predicate = NSPredicate(format: "subsystem == %@", subsystem)
        guard let entries = try? store.getEntries(at: position, matching: predicate) else { return [] }
        var records: [DiagnosticsLogRecord] = []
        for case let entry as OSLogEntryLog in entries where entry.subsystem == subsystem {
            guard entry.level != .debug && entry.level != .undefined else { continue }
            records.append(DiagnosticsLogRecord(
                date: entry.date,
                category: entry.category,
                level: levelName(entry.level),
                format: entry.formatString,
                arguments: entry.components.compactMap(argument)
            ))
        }
        return records
    }

    private static func levelName(_ level: OSLogEntryLog.Level) -> String {
        switch level {
        case .debug: "debug"
        case .info: "info"
        case .notice: "notice"
        case .error: "error"
        case .fault: "fault"
        case .undefined: "log"
        @unknown default: "log"
        }
    }

    /// One component per placeholder. Public strings carry their text; private ones arrive as
    /// "<private>" or without a value.
    private static func argument(_ component: OSLogMessageComponent) -> DiagnosticsLogRecord.Argument? {
        let isPublic = component.placeholder.contains("public")
        switch component.argumentCategory {
        case .int64:
            return .number(String(component.argumentInt64Value))
        case .uInt64:
            return .number(String(component.argumentUInt64Value))
        case .double:
            return .number(String(component.argumentDoubleValue))
        case .string:
            guard isPublic, let text = component.argumentStringValue, text != "<private>" else { return .privateValue }
            return .publicText(text)
        case .data, .undefined:
            return component.placeholder.isEmpty ? nil : .privateValue
        @unknown default:
            return .privateValue
        }
    }
}
