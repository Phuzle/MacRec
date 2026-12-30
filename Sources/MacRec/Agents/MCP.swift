import Foundation

/// The Model Context Protocol, as far as MacRec needs it: JSON-RPC 2.0 with `initialize`, `ping`, `tools/list` and
/// `tools/call` (https://modelcontextprotocol.io). Messages are one a line.
enum MCP {
    static let versions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    static let serverName = "macrec"

    struct ToolResult: Equatable {
        var text: String
        var isError = false
        var structured: JSONValue?

        static func ok(_ v: JSONValue) -> ToolResult { ToolResult(text: MCP.pretty(v), structured: v) }
        static func fail(_ message: String) -> ToolResult { ToolResult(text: message, isError: true) }
    }

    struct Tool {
        var name: String
        var title: String
        var description: String
        var input: JSONValue
        var readOnly = false

        var json: JSONValue {
            .object(["name": .string(name), "title": .string(title), "description": .string(description), "inputSchema": input,
                     "annotations": .object(["readOnlyHint": .bool(readOnly), "destructiveHint": .bool(false), "openWorldHint": .bool(false)])])
        }
    }

    /// What `initialize` told us about the client.
    struct ClientInfo: Equatable, Sendable { var name: String?; var version: String? }

    enum Incoming {
        case initialize(id: JSONValue, version: String?, client: ClientInfo)
        case ping(id: JSONValue)
        case listTools(id: JSONValue)
        case callTool(id: JSONValue, name: String, arguments: [String: JSONValue])
        case unknownMethod(id: JSONValue, method: String)
        case notification          // nothing to answer (initialized, cancelled, a response from the client…)
        case invalid(id: JSONValue, message: String)
        case parseError
    }

    static func parse(_ line: String) -> Incoming {
        guard let v = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)), let o = v.object else { return .parseError }
        let id = o["id"]
        guard let method = o["method"]?.string else {
            // A response to something we asked (we never ask), or junk with an id.
            return o["result"] != nil || o["error"] != nil ? .notification : .invalid(id: id ?? .null, message: "Missing method.")
        }
        guard let id, !id.isNull else { return .notification }
        let params = o["params"]?.object ?? [:]
        switch method {
        case "initialize":
            let ci = params["clientInfo"]?.object
            return .initialize(id: id, version: params["protocolVersion"]?.string,
                               client: ClientInfo(name: ci?["name"]?.string.map { clip($0, 80) }, version: ci?["version"]?.string.map { clip($0, 40) }))
        case "ping": return .ping(id: id)
        case "tools/list": return .listTools(id: id)
        case "tools/call":
            guard let name = params["name"]?.string else { return .invalid(id: id, message: "tools/call needs a tool name.") }
            return .callTool(id: id, name: name, arguments: params["arguments"]?.object ?? [:])
        default: return .unknownMethod(id: id, method: method)
        }
    }

    static func negotiate(_ asked: String?) -> String { asked.flatMap { versions.contains($0) ? $0 : nil } ?? versions[0] }

    static func result(_ id: JSONValue, _ r: JSONValue) -> String {
        line(.object(["jsonrpc": .string("2.0"), "id": id, "result": r]))
    }

    static func error(_ id: JSONValue, code: Int, _ message: String) -> String {
        line(.object(["jsonrpc": .string("2.0"), "id": id, "error": .object(["code": .number(Double(code)), "message": .string(message)])]))
    }

    static func toolResult(_ id: JSONValue, _ r: ToolResult) -> String {
        var o: [String: JSONValue] = ["content": .array([.object(["type": .string("text"), "text": .string(r.text)])]), "isError": .bool(r.isError)]
        if let s = r.structured, s.object != nil { o["structuredContent"] = s }
        return result(id, .object(o))
    }

    static func initializeResult(version: String, appVersion: String, instructions: String) -> JSONValue {
        .object(["protocolVersion": .string(version),
                 "capabilities": .object(["tools": .object(["listChanged": .bool(false)])]),
                 "serverInfo": .object(["name": .string(serverName), "title": .string("MacRec"), "version": .string(appVersion)]),
                 "instructions": .string(instructions)])
    }

    static let compact: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return e }()
    static let prettyEncoder: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted]; return e }()

    static func line(_ v: JSONValue) -> String { String(decoding: (try? compact.encode(v)) ?? Data("null".utf8), as: UTF8.self) }
    static func pretty(_ v: JSONValue) -> String { String(decoding: (try? prettyEncoder.encode(v)) ?? Data("null".utf8), as: UTF8.self) }

    static func clip(_ s: String, _ n: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).filter { !$0.isNewline }
        return t.count > n ? String(t.prefix(n - 1)) + "…" : t
    }
}

extension JSONValue {
    /// Builds a JSON object from optional values; nil becomes null.
    static func obj(_ pairs: KeyValuePairs<String, JSONValue?>) -> JSONValue {
        var o: [String: JSONValue] = [:]
        for (k, v) in pairs { o[k] = v ?? .null }
        return .object(o)
    }
    static func num(_ n: Double) -> JSONValue { .number(n) }
    static func int(_ n: Int) -> JSONValue { .number(Double(n)) }
    static func str(_ s: String?) -> JSONValue { s.map(JSONValue.string) ?? .null }
    var array: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
}
