import EraCore
import Foundation

/// Any JSON, for socket arguments and tool inputs whose shape is not ours.
public enum JSONValue: Codable, Sendable, Hashable {
    case null, bool(Bool), int(Int64), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int64.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    public init<T: Encodable>(encoding v: T) throws { self = try EraJSON.decode(JSONValue.self, from: EraJSON.encode(v)) }
    public func decode<T: Decodable>(_ type: T.Type) throws -> T { try EraJSON.decode(type, from: EraJSON.encode(self)) }

    public subscript(_ key: String) -> JSONValue? {
        get { if case .object(let o) = self { o[key] } else { nil } }
        set { if case .object(var o) = self { o[key] = newValue; self = .object(o) } }
    }
    public var string: String? { if case .string(let s) = self { s } else { nil } }

    public var pretty: String {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}
