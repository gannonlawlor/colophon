import Foundation

/// Parses the date formats CWA emits:
///
/// - `2026-12-09T01:51:12+00:00` (listbooks `atom_timestamp`, OPDS)
/// - `1813-01-28 00:00:00` (`/ajax/book` pubdate, UTC implied)
/// - `2026-12-09 01:58:24.359672` (`/ajax/book` last_modified, mtime)
/// - `2026-12-09 01:51:12+00:00` (`/ajax/book` timestamp)
/// - `1813-01-28` (edit form)
public enum CWADateParser {
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }()

    /// Returns `nil` for anything unparseable or empty.
    public static func parse(_ text: String) -> Date? {
        let chars = Array(text.trimmingCharacters(in: .whitespaces).utf8)
        var index = 0

        func number(digits: Int) -> Int? {
            guard index + digits <= chars.count else { return nil }
            var value = 0
            for offset in 0..<digits {
                let c = chars[index + offset]
                guard c >= 48, c <= 57 else { return nil }
                value = value * 10 + Int(c - 48)
            }
            index += digits
            return value
        }
        func expect(_ c: UInt8) -> Bool {
            guard index < chars.count, chars[index] == c else { return false }
            index += 1
            return true
        }

        guard let year = number(digits: 4), expect(UInt8(ascii: "-")),
              let month = number(digits: 2), expect(UInt8(ascii: "-")),
              let day = number(digits: 2)
        else { return nil }

        var components = DateComponents(year: year, month: month, day: day, hour: 0, minute: 0, second: 0)
        var offsetSeconds = 0

        if index < chars.count, chars[index] == UInt8(ascii: "T") || chars[index] == UInt8(ascii: " ") {
            index += 1
            guard let hour = number(digits: 2), expect(UInt8(ascii: ":")),
                  let minute = number(digits: 2)
            else { return nil }
            components.hour = hour
            components.minute = minute
            if expect(UInt8(ascii: ":")) {
                guard let second = number(digits: 2) else { return nil }
                components.second = second
            }
            if expect(UInt8(ascii: ".")) {
                var digits = 0
                var fraction = 0.0
                var scale = 0.1
                while index < chars.count, chars[index] >= 48, chars[index] <= 57 {
                    fraction += Double(chars[index] - 48) * scale
                    scale /= 10
                    digits += 1
                    index += 1
                }
                guard digits > 0 else { return nil }
                components.nanosecond = Int(fraction * 1_000_000_000)
            }
            if index < chars.count {
                let sign = chars[index]
                if sign == UInt8(ascii: "Z") {
                    index += 1
                } else if sign == UInt8(ascii: "+") || sign == UInt8(ascii: "-") {
                    index += 1
                    guard let hours = number(digits: 2) else { return nil }
                    _ = expect(UInt8(ascii: ":"))
                    let minutes = number(digits: 2) ?? 0
                    offsetSeconds = (hours * 3600 + minutes * 60) * (sign == UInt8(ascii: "-") ? -1 : 1)
                }
            }
        }
        guard index == chars.count else { return nil }
        guard let date = utc.date(from: components) else { return nil }
        return date.addingTimeInterval(TimeInterval(-offsetSeconds))
    }

    /// Like `parse`, but maps calibre's "undefined" publication date (`0101-01-01`) to `nil`.
    public static func parsePublicationDate(_ text: String) -> Date? {
        guard let date = parse(text) else { return nil }
        return utc.component(.year, from: date) <= 101 ? nil : date
    }
}
