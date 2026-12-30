import Foundation
import CoreGraphics
import Combine

/// What an agent may record, after the person at the Mac allowed it "until this agent disconnects". It covers later
/// recordings of the same screen area (the same display, or a region inside the allowed one, or the same window)
/// with no more audio or camera than was allowed. Anything beyond that asks again.
struct AgentGrant: Equatable, Sendable {
    enum Target: Equatable, Sendable {
        case display(UInt32)
        case window(UInt32)
        case region(display: UInt32, rect: CGRect)
    }
    var target: Target
    var mic: Bool
    var systemAudio: Bool
    var camera: Bool

    func covers(_ t: Target, mic m: Bool, systemAudio s: Bool, camera c: Bool) -> Bool {
        guard (!m || mic), (!s || systemAudio), (!c || camera) else { return false }
        switch (target, t) {
        case (.display(let a), .display(let b)): return a == b
        case (.display(let a), .region(let b, _)): return a == b
        case (.window(let a), .window(let b)): return a == b
        case (.region(let a, let r), .region(let b, let q)): return a == b && r.insetBy(dx: -0.5, dy: -0.5).contains(q)
        default: return false
        }
    }
}

/// One connected agent.
@MainActor
final class AgentSession {
    let id: UUID
    let connection: AgentConnection?
    let identity: AgentIdentity?
    let since = Date()
    var client = MCP.ClientInfo()
    var grant: AgentGrant?
    /// Denials and timeouts this session, for the cool-off.
    var refusals = 0
    var coolUntil: Date?
    var asking = false
    /// Recordings started this session, newest last.
    var recordings: [UUID] = []

    init(id: UUID, connection: AgentConnection?, identity: AgentIdentity?) {
        self.id = id; self.connection = connection; self.identity = identity
    }

    var title: String { identity?.title ?? client.name ?? "Unknown agent" }
    var ownerKey: String { identity?.key ?? "unknown" }
    var ref: AgentRef { AgentRef(app: title, client: client.name, key: ownerKey) }
}

/// Why something an agent asked for didn't happen, in words for the agent.
struct Refusal: Error, Equatable, ExpressibleByStringInterpolation {
    var message: String
    init(_ message: String) { self.message = message }
    init(stringLiteral value: String) { message = value }
}

/// Saved on a recording an agent made.
struct AgentRef: Codable, Equatable, Sendable {
    var app: String
    var client: String?
    var key: String
}

/// A line in Settings → AI agents → Recent activity.
struct AgentActivity: Codable, Equatable, Sendable {
    var at: Date
    var app: String
    var client: String?
    var action: String     // "connected", "record", "upload", "stopped"
    var outcome: String    // "allowed once", "allowed for this session", "denied", "timed out", "refused", "done"…
    var detail: String?
}

/// Every agent session, their grants, and what they did. Tool calls arrive here from AgentSocket.
@MainActor
final class AgentHub: ObservableObject {
    static let shared = AgentHub()
    /// Denials (or unanswered asks) in one session before that agent has to wait.
    static let maxRefusals = 3
    static let coolOff: TimeInterval = 600
    static let keepActivity = 200

    @Published private(set) var sessions: [UUID: AgentSession] = [:]
    @Published private(set) var activity: [AgentActivity] = []
    /// An approval is on screen (one at a time, for every agent).
    var approvalOpen = false
    /// Bumped on any change Settings shows (sessions, grants, activity).
    @Published private(set) var revision = 0

    private var logURL: URL { Paths.support.appendingPathComponent("agents-log.json") }

    init(loadLog: Bool = true) {
        if loadLog, let d = try? Data(contentsOf: logURL) {
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            activity = (try? dec.decode([AgentActivity].self, from: d)) ?? []
        }
    }

    var enabled: Bool { SettingsStore.shared.s.agentsEnabled }

    /// The line to add MacRec to an MCP client.
    static var command: String {
        let exe = Bundle.main.executablePath ?? "/Applications/MacRec.app/Contents/MacOS/MacRec"
        let quoted = exe.contains(" ") ? "'\(exe)'" : exe
        return "claude mcp add --scope user macrec -- \(quoted) --mcp"
    }

    // MARK: Sessions

    func connected(_ conn: AgentConnection, identity: AgentIdentity?) {
        sessions[conn.id] = AgentSession(id: conn.id, connection: conn, identity: identity)
        changed()
    }

    func disconnected(_ id: UUID) {
        guard let s = sessions.removeValue(forKey: id) else { return }
        AgentApproval.shared.cancel(session: id)
        RecorderController.shared.agentDisconnected(id)
        if s.client.name != nil || !s.recordings.isEmpty { changed() } else { changed(log: false) }
    }

    /// Settings → Disconnect.
    func hangUp(_ id: UUID) { sessions[id]?.connection?.hangUp() }

    func session(_ id: UUID) -> AgentSession? { sessions[id] }

    /// For tests: a session without a socket.
    func addSession(_ s: AgentSession) { sessions[s.id] = s }

    func log(_ s: AgentSession, _ action: String, _ outcome: String, _ detail: String? = nil) {
        activity.insert(AgentActivity(at: Date(), app: s.title, client: s.client.name, action: action, outcome: outcome, detail: detail), at: 0)
        if activity.count > Self.keepActivity { activity.removeLast(activity.count - Self.keepActivity) }
        changed()
    }

    private func changed(log save: Bool = true) {
        revision += 1
        if save {
            let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
            if let d = try? enc.encode(activity) { try? d.write(to: logURL, options: .atomic) }
        }
    }

    /// Notes a denial or an unanswered ask; the third in a session starts the cool-off.
    func refused(_ s: AgentSession) {
        s.refusals += 1
        if s.refusals >= Self.maxRefusals { s.coolUntil = Date().addingTimeInterval(Self.coolOff); s.refusals = 0 }
    }

    /// Seconds this agent still has to wait before it may ask again; nil = it may ask.
    func coolingOff(_ s: AgentSession, now: Date = Date()) -> Int? {
        guard let u = s.coolUntil, u > now else { return nil }
        return Int(u.timeIntervalSince(now).rounded(.up))
    }

    // MARK: Messages

    /// Answers one JSON-RPC line from a session. nil = nothing to send.
    func handle(_ line: String, from id: UUID) async -> String? {
        guard let s = sessions[id] else { return nil }
        switch MCP.parse(line) {
        case .parseError: return MCP.error(.null, code: -32700, "That isn't JSON.")
        case .invalid(let id, let m): return MCP.error(id, code: -32600, m)
        case .notification: return nil
        case .ping(let id): return MCP.result(id, .object([:]))
        case .unknownMethod(let id, let m): return MCP.error(id, code: -32601, "MacRec doesn't handle \(m).")
        case .initialize(let rid, let v, let client):
            let first = s.client.name == nil
            s.client = client
            if first { log(s, "connected", enabled ? "connected" : "connected (agents are off)", s.identity?.detail) }
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
            return MCP.result(rid, MCP.initializeResult(version: MCP.negotiate(v), appVersion: version, instructions: AgentTools.instructions))
        case .listTools(let id):
            return MCP.result(id, .object(["tools": .array(AgentTools.all.map(\.json))]))
        case .callTool(let id, let name, let args):
            let r = await AgentTools.call(name, args, session: s)
            return MCP.toolResult(id, r)
        }
    }
}
