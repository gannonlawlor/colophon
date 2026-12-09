#if SHELFMARK
import Foundation

/// Any JSON value. Keeps source-specific and unknown fields (`Release.extra`, the raw release
/// sent back when queueing) without the client having to model them.
public enum ShelfmarkJSON: Sendable, Hashable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([ShelfmarkJSON])
    case object([String: ShelfmarkJSON])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([ShelfmarkJSON].self) { self = .array(value) }
        else { self = .object(try container.decode([String: ShelfmarkJSON].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value):
            if value.rounded() == value, abs(value) < 1e15 { try container.encode(Int64(value)) } else { try container.encode(value) }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    public var string: String? {
        switch self {
        case .string(let value): return value
        case .number(let value): return value.rounded() == value ? String(Int64(value)) : String(value)
        case .bool(let value): return value ? "true" : "false"
        default: return nil
        }
    }

    public var double: Double? {
        switch self {
        case .number(let value): return value
        case .string(let value): return Double(value.trimmingCharacters(in: .whitespaces))
        case .bool(let value): return value ? 1 : 0
        default: return nil
        }
    }

    public var int: Int? { double.flatMap { $0.isFinite ? Int(exactly: $0.rounded(.towardZero)) : nil } }

    public var bool: Bool? {
        switch self {
        case .bool(let value): return value
        case .number(let value): return value != 0
        case .string(let value): return ["true", "1", "yes"].contains(value.lowercased())
        default: return nil
        }
    }

    public var object: [String: ShelfmarkJSON]? {
        if case .object(let value) = self { return value }
        return nil
    }

    public var array: [ShelfmarkJSON]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var isNull: Bool { self == .null }

    public subscript(key: String) -> ShelfmarkJSON? { object?[key] }
}

/// Lenient reading of a JSON object. Shelfmark mixes types between routes (a year is a string
/// in `book_data` and a number in search results; `total_results` is either), so every model
/// reads through this instead of synthesised `Decodable`.
struct ShelfmarkJSONObject {
    let fields: [String: ShelfmarkJSON]

    init(_ value: ShelfmarkJSON?) {
        fields = value?.object ?? [:]
    }

    func string(_ key: String) -> String? {
        guard let value = fields[key]?.string else { return nil }
        return value
    }

    /// A string with surrounding whitespace removed; nil when empty.
    func text(_ key: String) -> String? {
        let value = string(key)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }

    func double(_ key: String) -> Double? { fields[key]?.double }
    func int(_ key: String) -> Int? { fields[key]?.int }
    func bool(_ key: String) -> Bool? { fields[key]?.bool }
    func object(_ key: String) -> ShelfmarkJSONObject { ShelfmarkJSONObject(fields[key]) }
    func array(_ key: String) -> [ShelfmarkJSON] { fields[key]?.array ?? [] }
    func strings(_ key: String) -> [String] { array(key).compactMap(\.string) }
    func has(_ key: String) -> Bool { fields[key].map { !$0.isNull } ?? false }
    subscript(key: String) -> ShelfmarkJSON? { fields[key] }
}

/// Decodes a model from a JSON value. Every model's decoding is total: unknown fields are
/// ignored, missing ones become nil, and only a body of the wrong overall kind fails.
protocol ShelfmarkJSONDecodable {
    init(json: ShelfmarkJSONObject)
}

enum ShelfmarkJSONReading {
    static func value(_ data: Data) throws -> ShelfmarkJSON {
        do {
            return try JSONDecoder().decode(ShelfmarkJSON.self, from: data)
        } catch {
            throw ShelfmarkError.decoding("The server's answer was not JSON.")
        }
    }

    static func object<T: ShelfmarkJSONDecodable>(_ type: T.Type, from data: Data) throws -> T {
        let value = try value(data)
        guard value.object != nil else { throw ShelfmarkError.decoding("Expected a JSON object for \(T.self).") }
        return T(json: ShelfmarkJSONObject(value))
    }

    static func list<T: ShelfmarkJSONDecodable>(_ type: T.Type, from data: Data) throws -> [T] {
        let value = try value(data)
        guard let items = value.array else { throw ShelfmarkError.decoding("Expected a JSON list of \(T.self).") }
        return items.compactMap { $0.object == nil ? nil : T(json: ShelfmarkJSONObject($0)) }
    }
}
#endif
