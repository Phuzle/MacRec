import Foundation
import Hummingbird

/// Any JSON value, for request bodies that are checked key by key (PATCH /api/settings).
enum JSONValue: Codable, Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    var number: Double? { if case .number(let n) = self { return n }; return nil }
    var string: String? { if case .string(let s) = self { return s }; return nil }
    var object: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
    var isNull: Bool { self == .null }
    /// A whole number, from JSON like `3` or `3.0`.
    var int: Int? { number.flatMap { $0.rounded() == $0 && abs($0) < 1e15 ? Int($0) : nil } }
}

/// Encodes nil as `null` instead of leaving the key out: the contract never omits optional values.
@propertyWrapper
struct Null<T: Encodable & Sendable>: Encodable, Sendable {
    var wrappedValue: T?
    init(wrappedValue: T?) { self.wrappedValue = wrappedValue }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if let v = wrappedValue { try c.encode(v) } else { try c.encodeNil() }
    }
}

enum APIJSON {
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601        // UTC, "2026-12-27T12:11:42Z"
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()
    static let decoder = JSONDecoder()

    static func data<T: Encodable>(_ v: T) -> Data { (try? encoder.encode(v)) ?? Data("null".utf8) }
    static func string<T: Encodable>(_ v: T) -> String { String(decoding: data(v), as: UTF8.self) }

    static func response<T: Encodable>(_ v: T, status: HTTPResponse.Status = .ok) -> Response {
        Response(status: status, headers: [.contentType: "application/json; charset=utf-8", .cacheControl: "no-store"],
                 body: .init(byteBuffer: ByteBuffer(data: data(v))))
    }
}

extension Request {
    /// Decodes a JSON body; an empty body decodes as `{}`. Bad JSON is a 400.
    func json<T: Decodable>(_ type: T.Type, context: some RequestContext) async throws -> T {
        var req = self
        let buf = try await req.collectBody(upTo: 1_048_576)
        let data = buf.readableBytes == 0 ? Data("{}".utf8) : Data(buffer: buf)
        do { return try APIJSON.decoder.decode(T.self, from: data) }
        catch { throw APIError.badRequest("The request body isn't valid JSON for this route.", key: nil) }
    }
}
extension Null: Equatable where T: Equatable {}
