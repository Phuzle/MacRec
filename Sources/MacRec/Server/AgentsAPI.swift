import Foundation

/// GET /api/agents and the `agents` event: Settings → AI agents.
struct AgentsDTO: Encodable, Sendable, Equatable {
    struct Session: Encodable, Sendable, Equatable {
        let id: String
        let app: String
        let detail: String
        let signed: Bool
        @Null var client: String?          // what it calls itself
        let since: Date
        let allowedUntilDisconnect: Bool
        let recording: Bool
    }
    struct Activity: Encodable, Sendable, Equatable {
        let at: Date
        let app: String
        @Null var client: String?
        let action: String
        let outcome: String
        @Null var detail: String?
    }
    let enabled: Bool
    let command: String                    // adds MacRec to Claude Code
    let executable: String                 // for other MCP clients, and for a `macrec` link
    let connected: [Session]
    let activity: [Activity]
}

extension Backend {
    static func agents() -> AgentsDTO {
        let hub = AgentHub.shared
        let recordingFor = ctl.agentRun?.session
        let sessions = hub.sessions.values
            .filter { $0.client.name != nil }   // only those that said hello (MCP initialize)
            .sorted { $0.since < $1.since }
            .map { s in
                AgentsDTO.Session(id: s.id.uuidString.lowercased(), app: s.title, detail: s.identity?.detail ?? "Couldn't check which program this is",
                                  signed: s.identity?.isSigned ?? false, client: s.client.name, since: s.since,
                                  allowedUntilDisconnect: s.grant != nil, recording: recordingFor == s.id)
            }
        let activity = hub.activity.prefix(50).map {
            AgentsDTO.Activity(at: $0.at, app: $0.app, client: $0.client, action: $0.action, outcome: $0.outcome, detail: $0.detail)
        }
        return AgentsDTO(enabled: hub.enabled, command: AgentHub.command,
                         executable: Bundle.main.executablePath ?? "/Applications/MacRec.app/Contents/MacOS/MacRec",
                         connected: sessions, activity: Array(activity))
    }

    static func disconnectAgent(_ id: String) throws -> AgentsDTO {
        guard let u = UUID(uuidString: id), AgentHub.shared.session(u) != nil else {
            throw APIError(.not_found, "That agent isn't connected.", fix: nil)
        }
        AgentHub.shared.hangUp(u)
        return agents()
    }
}
