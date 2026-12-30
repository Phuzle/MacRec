import Foundation
import Testing
import CoreGraphics
@testable import MacRec

@Suite struct MCPProtocolTests {
    @Test func parsesTheMessagesMacRecHandles() {
        guard case .initialize(let id, let v, let client) = MCP.parse(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","clientInfo":{"name":"claude-code","version":"2.1"}}}"#) else {
            Issue.record("not initialize"); return
        }
        #expect(id == .number(1) && v == "2025-03-26")
        #expect(client == MCP.ClientInfo(name: "claude-code", version: "2.1"))

        guard case .callTool(_, let name, let args) = MCP.parse(#"{"jsonrpc":"2.0","id":"a","method":"tools/call","params":{"name":"stop","arguments":{"wait":false}}}"#) else {
            Issue.record("not a call"); return
        }
        #expect(name == "stop" && args["wait"] == .bool(false))

        if case .listTools = MCP.parse(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#) {} else { Issue.record("not tools/list") }
        if case .ping = MCP.parse(#"{"jsonrpc":"2.0","id":3,"method":"ping"}"#) {} else { Issue.record("not ping") }
        if case .unknownMethod(_, "resources/list") = MCP.parse(#"{"jsonrpc":"2.0","id":4,"method":"resources/list"}"#) {} else { Issue.record("not unknown") }
        if case .notification = MCP.parse(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) {} else { Issue.record("not a notification") }
        if case .notification = MCP.parse(#"{"jsonrpc":"2.0","id":9,"result":{}}"#) {} else { Issue.record("a response is not answered") }
        if case .invalid = MCP.parse(#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{}}"#) {} else { Issue.record("a call needs a name") }
        if case .parseError = MCP.parse("not json") {} else { Issue.record("not a parse error") }
    }

    @Test func idsComeBackAsSent() throws {
        let n = try JSONDecoder().decode(JSONValue.self, from: Data(MCP.result(.number(7), .object([:])).utf8))
        #expect(n.object?["id"] == .number(7))
        #expect(MCP.result(.number(7), .object([:])).contains(#""id":7"#), "a whole number stays one")
        let s = try JSONDecoder().decode(JSONValue.self, from: Data(MCP.error(.string("x"), code: -32601, "no").utf8))
        #expect(s.object?["id"] == .string("x"))
        #expect(s.object?["error"]?.object?["code"] == .number(-32601))
    }

    @Test func negotiatesTheVersion() {
        #expect(MCP.negotiate("2024-11-05") == "2024-11-05")
        #expect(MCP.negotiate("2099-01-01") == MCP.versions[0])
        #expect(MCP.negotiate(nil) == MCP.versions[0])
    }

    @Test func toolResultsCarryTextAndStructure() throws {
        let line = MCP.toolResult(.number(1), .ok(.object(["phase": .string("idle")])))
        let o = try #require(try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)).object?["result"]?.object)
        #expect(o["isError"] == .bool(false))
        #expect(o["structuredContent"]?.object?["phase"] == .string("idle"))
        #expect(o["content"]?.array?.first?.object?["type"] == .string("text"))
        let fail = MCP.toolResult(.number(2), .fail("no"))
        #expect(fail.contains(#""isError":true"#) && !fail.contains("structuredContent"))
    }

    @Test func clipsWhatAgentsSend() {
        #expect(MCP.clip("  hi\nthere ", 80) == "hithere")
        #expect(MCP.clip(String(repeating: "a", count: 300), 200).count == 200)
    }

    @MainActor @Test func everyToolHasASchema() {
        let names = AgentTools.all.map(\.name)
        #expect(Set(names).count == names.count)
        #expect(names.contains("start_recording") && names.contains("upload"))
        for t in AgentTools.all { #expect(t.input.object?["type"] == .string("object"), "\(t.name)") }
        // Nothing that changes settings, deletes, or reads someone else's recordings.
        for banned in ["delete", "settings", "secret", "cleanup"] { #expect(!names.contains { $0.contains(banned) }) }
    }
}

@Suite struct AgentGrantTests {
    let rect = CGRect(x: 100, y: 100, width: 800, height: 600)

    @Test func coversTheSameAreaWithNoMoreAudio() {
        let g = AgentGrant(target: .display(1), mic: false, systemAudio: true, camera: false)
        #expect(g.covers(.display(1), mic: false, systemAudio: true, camera: false))
        #expect(g.covers(.display(1), mic: false, systemAudio: false, camera: false), "less audio is fine")
        #expect(g.covers(.region(display: 1, rect: rect), mic: false, systemAudio: false, camera: false), "part of the same display")
        #expect(!g.covers(.display(1), mic: true, systemAudio: false, camera: false), "the mic wasn't allowed")
        #expect(!g.covers(.display(1), mic: false, systemAudio: false, camera: true), "the camera wasn't allowed")
        #expect(!g.covers(.display(2), mic: false, systemAudio: false, camera: false), "another display")
        #expect(!g.covers(.window(5), mic: false, systemAudio: false, camera: false))
    }

    @Test func regionsAndWindowsStayInside() {
        let r = AgentGrant(target: .region(display: 1, rect: rect), mic: false, systemAudio: false, camera: false)
        #expect(r.covers(.region(display: 1, rect: rect.insetBy(dx: 50, dy: 50)), mic: false, systemAudio: false, camera: false))
        #expect(!r.covers(.region(display: 1, rect: rect.offsetBy(dx: 10, dy: 0)), mic: false, systemAudio: false, camera: false))
        #expect(!r.covers(.display(1), mic: false, systemAudio: false, camera: false), "the whole display is more")
        let w = AgentGrant(target: .window(5), mic: true, systemAudio: false, camera: false)
        #expect(w.covers(.window(5), mic: true, systemAudio: false, camera: false))
        #expect(!w.covers(.window(6), mic: false, systemAudio: false, camera: false))
    }
}

@Suite struct AgentIdentityTests {
    @Test func namesSigners() {
        #expect(AgentIdentityReader.signerName("Developer ID Application: Anthropic PBC (Q6L2SF6YDW)") == "Anthropic PBC")
        #expect(AgentIdentityReader.signerName("Software Signing") == "Apple")
        #expect(AgentIdentityReader.signerName("Apple Development: Jo Doe (AB12CD34EF)") == "Jo Doe")
    }

    @Test func namesPrograms() {
        #expect(AgentIdentityReader.appBundle("/Applications/Claude.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper") == "/Applications/Claude.app")
        #expect(AgentIdentityReader.appBundle("/usr/local/bin/claude") == nil)
        #expect(AgentIdentityReader.displayName(path: "/usr/local/bin/claude", args: ["claude"]) == "claude")
        #expect(AgentIdentityReader.displayName(path: "/opt/homebrew/bin/node", args: ["node", "--no-warnings", "/x/node_modules/@scope/agent/cli.js"]) == "agent/cli.js (node)")
        #expect(AgentIdentityReader.displayName(path: "/usr/bin/python3.12", args: ["python3", "server.py"]) == "server.py (python3.12)")
    }

    @Test func keyAndDetail() {
        let signed = AgentIdentity.Proc(pid: 10, name: "claude", path: "/usr/local/bin/claude", signer: "Anthropic PBC", team: "Q6L2SF6YDW", identifier: "claude")
        let term = AgentIdentity.Proc(pid: 2, name: "Terminal", path: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", signer: "Apple", team: nil, identifier: "com.apple.Terminal")
        let a = AgentIdentity(agent: signed, host: term)
        #expect(a.key == "team:Q6L2SF6YDW:claude")
        #expect(a.detail == "signed by Anthropic PBC · in Terminal")
        #expect(a.isSigned)

        var moved = signed; moved.path = "/elsewhere/claude"; moved.pid = 99
        #expect(AgentIdentity(agent: moved).key == a.key, "a signed program keeps its key wherever it lives")

        let bare = AgentIdentity.Proc(pid: 11, name: "bot", path: "/tmp/bot", signer: nil, team: nil, identifier: "bot")
        let b = AgentIdentity(agent: bare, viaCommandLine: true)
        #expect(b.key == "path:/tmp/bot")
        #expect(b.detail == "not signed · using the macrec command")
        #expect(!b.isSigned)
    }

    @Test func readsThisProcess() throws {
        let me = try #require(AgentIdentityReader.proc(getpid()))
        #expect(me.pid == getpid() && !me.path.isEmpty)
        #expect(AgentIdentityReader.parent(of: getpid()) != nil)
    }
}

@Suite struct AgentApprovalTests {
    @Test func onlyHardwareEventsCount() {
        #expect(AgentApproval.isHuman(sourcePID: 0))
        #expect(!AgentApproval.isHuman(sourcePID: 4242), "posted by a program")
    }
}

@MainActor @Suite(.serialized) struct AgentHubTests {
    func session(_ hub: AgentHub) -> AgentSession {
        let s = AgentSession(id: UUID(), connection: nil, identity: nil)
        hub.addSession(s)
        return s
    }

    func call(_ hub: AgentHub, _ s: AgentSession, _ line: String) async throws -> [String: JSONValue] {
        let reply = try #require(await hub.handle(line, from: s.id))
        return try #require(try JSONDecoder().decode(JSONValue.self, from: Data(reply.utf8)).object)
    }

    @Test func helloListAndOff() async throws {
        let hub = AgentHub(loadLog: false)
        let s = session(hub)
        let before = SettingsStore.shared.s.agentsEnabled
        SettingsStore.shared.s.agentsEnabled = false
        defer { SettingsStore.shared.s.agentsEnabled = before }

        let hello = try await call(hub, s, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","clientInfo":{"name":"test-agent"}}}"#)
        #expect(hello["result"]?.object?["serverInfo"]?.object?["name"] == .string("macrec"))
        #expect(s.client.name == "test-agent")
        #expect(hub.activity.first?.action == "connected")

        let list = try await call(hub, s, #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        #expect(list["result"]?.object?["tools"]?.array?.count == AgentTools.all.count)

        // Agents off: status still answers, everything else says how to turn it on.
        let status = try await call(hub, s, #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"status","arguments":{}}}"#)
        #expect(status["result"]?.object?["isError"] == .bool(false))
        #expect(status["result"]?.object?["structuredContent"]?.object?["agentsEnabled"] == .bool(false))
        let start = try await call(hub, s, #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"start_recording","arguments":{"target":"display","reason":"test"}}}"#)
        #expect(start["result"]?.object?["isError"] == .bool(true))
        let text = start["result"]?.object?["content"]?.array?.first?.object?["text"]?.string ?? ""
        #expect(text.contains("Settings → AI agents"))

        #expect(await hub.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, from: s.id) == nil)
        #expect(await hub.handle(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#, from: UUID()) == nil, "unknown session")
    }

    @Test func argumentsAreChecked() async throws {
        let hub = AgentHub(loadLog: false)
        let s = session(hub)
        let before = SettingsStore.shared.s.agentsEnabled
        SettingsStore.shared.s.agentsEnabled = true
        defer { SettingsStore.shared.s.agentsEnabled = before }
        let noReason = await AgentTools.call("start_recording", ["target": .string("display")], session: s)
        #expect(noReason.isError && noReason.text.contains("reason"))
        let tooLong = await AgentTools.call("start_recording", ["target": .string("display"), "reason": .string("x"), "maxMinutes": .int(90)], session: s)
        #expect(tooLong.isError && tooLong.text.contains("1 to 60"))
        let unknown = await AgentTools.call("delete_everything", [:], session: s)
        #expect(unknown.isError)
        let notMine = await AgentTools.call("get_recording", ["id": .string(UUID().uuidString)], session: s)
        #expect(notMine.isError && notMine.text.contains("only see recordings you made"))
        let stop = await AgentTools.call("stop", [:], session: s)
        #expect(stop.isError && stop.text.contains("Nothing is recording"))
    }

    @Test func coolsOffAfterRepeatedRefusals() {
        let hub = AgentHub(loadLog: false)
        let s = session(hub)
        for _ in 1..<AgentHub.maxRefusals { hub.refused(s) }
        #expect(hub.coolingOff(s) == nil)
        hub.refused(s)
        let wait = hub.coolingOff(s) ?? 0
        #expect(wait > 590 && wait <= 600)
        #expect(hub.coolingOff(s, now: Date().addingTimeInterval(601)) == nil)
    }

    @Test func activityIsCapped() {
        let hub = AgentHub(loadLog: false)
        let s = session(hub)
        for i in 0..<(AgentHub.keepActivity + 5) { hub.log(s, "record", "denied", "\(i)") }
        #expect(hub.activity.count == AgentHub.keepActivity)
        #expect(hub.activity.first?.detail == "\(AgentHub.keepActivity + 4)", "newest first")
    }
}

@Suite struct AgentSettingsTests {
    @Test func agentsAreOffUntilTurnedOn() throws {
        var s = AppSettings()
        #expect(!s.agentsEnabled)
        var x = SettingsExtras(launchAtLogin: false, recordingsFolder: "/tmp")
        try SettingsMapping.apply(["agentsEnabled": .bool(true)], to: &s, extras: &x)
        #expect(s.agentsEnabled)
        #expect(throws: APIError.self) { try SettingsMapping.apply(["agentsEnabled": .string("yes")], to: &s, extras: &x) }
    }

    @Test func recordingsRememberTheAgent() throws {
        var r = Recording(title: "t", folder: "f", rawFile: "raw.mov")
        r.startedBy = AgentRef(app: "claude", client: "claude-code", key: "team:X:claude")
        let back = try JSONDecoder().decode(Recording.self, from: JSONEncoder().encode(r))
        #expect(back.startedBy == r.startedBy)
        let old = try JSONDecoder().decode(Recording.self, from: Data(#"{"id":"\#(UUID().uuidString)","createdAt":0,"title":"t","folder":"f","rawFile":"raw.mov","duration":0,"status":"recorded","progress":0,"hasMic":false,"hasSystem":false}"#.utf8))
        #expect(old.startedBy == nil, "recordings saved before agents still load")
    }
}

@Suite struct MCPSetupTests {
    func object(_ r: Result<Data, Refusal>) throws -> [String: Any] {
        guard case .success(let d) = r else { Issue.record("refused"); return [:] }
        return try #require(try JSONSerialization.jsonObject(with: d) as? [String: Any])
    }

    @Test func addsMacRecAndKeepsTheRest() throws {
        let existing = Data(#"{"theme":"dark","mcpServers":{"other":{"command":"/bin/other"}}}"#.utf8)
        let o = try object(MCPSetup.adding(to: existing, command: "/Applications/MacRec.app/Contents/MacOS/MacRec"))
        #expect(o["theme"] as? String == "dark")
        let servers = try #require(o["mcpServers"] as? [String: Any])
        #expect((servers["other"] as? [String: Any])?["command"] as? String == "/bin/other")
        let m = try #require(servers["macrec"] as? [String: Any])
        #expect(m["command"] as? String == "/Applications/MacRec.app/Contents/MacOS/MacRec")
        #expect(m["args"] as? [String] == ["--mcp"])
    }

    @Test func startsANewFileAndRefusesJunk() throws {
        let o = try object(MCPSetup.adding(to: nil, command: "/x/MacRec"))
        #expect((o["mcpServers"] as? [String: Any])?["macrec"] != nil)
        guard case .failure = MCPSetup.adding(to: Data("not json".utf8), command: "/x") else { Issue.record("junk accepted"); return }
    }
}
