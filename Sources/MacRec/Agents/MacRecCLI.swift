import Foundation
import Darwin

/// `macrec <command>`: the command line. It's an MCP client of the running app, over the same socket as agents, so
/// it gets the same tools and the same approval overlay: a script (or an agent running shell commands) can't record
/// without the person at the Mac saying yes.
enum MacRecCLI {
    static let commands: Set<String> = ["record", "status", "sources", "list", "transcript", "upload", "setup", "mcp", "help"]

    static let usage = """
    macrec: record this Mac's screen from the command line, through MacRec.

      macrec record [what] [options]   Asks the person at the Mac, then records until you stop it.
          what:     --display [id]          a whole display (default: the main one)
                    --window <id>           one window (ids from `macrec sources`)
                    --region x,y,w,h        part of a display, in points from its top-left corner
          options:  --mic --system-audio --camera
                    --max <minutes>         stop by itself after this long (1-60, default 10)
                    --title <text>          the title in the library
                    --reason <text>         what the person at the Mac reads
          While recording: p then Enter pauses or resumes; Enter or Ctrl-C stops and prints the file.
      macrec status                    What MacRec is doing.
      macrec sources                   Displays and windows you can record.
      macrec list                      Recordings made from here (this terminal app or agent).
      macrec transcript <id>           A recording's transcript.
      macrec upload <id> [--drive] [--s3]   Asks, then uploads and prints the link.
      macrec setup [client]            Adds MacRec to your AI agents: claude-code, claude-desktop, cursor
                                       (default: every one found on this Mac).
      macrec mcp                       The MCP server, for an AI agent's settings (same as --mcp).

    Add --json to print MacRec's answer as JSON. Turn this on first in MacRec: Settings → AI agents.
    """

    static func run() -> Never {
        var args = Array(CommandLine.arguments.dropFirst())
        let cmd = args.removeFirst()
        if cmd == "mcp" { MCPHelper.run() }
        if cmd == "help" || args.contains("--help") || args.contains("-h") { print(usage); exit(0) }
        if cmd == "setup" { MCPSetup.run(args.first) }
        let json = args.contains("--json")
        args.removeAll { $0 == "--json" }
        let c: Client
        do { c = try Client.connect() } catch { fail(error.localizedDescription) }
        switch cmd {
        case "status": finish(c.call("status", [:]), json: json, render: renderStatus)
        case "sources": finish(c.call("list_sources", [:]), json: json, render: renderSources)
        case "list": finish(c.call("list_recordings", [:]), json: json, render: renderList)
        case "transcript":
            guard let id = args.first else { usageError("Give a recording id: macrec transcript <id>") }
            finish(c.call("get_transcript", ["id": .string(id)]), json: json) { _, text in text }
        case "upload":
            guard let id = args.first(where: { !$0.hasPrefix("--") }) else { usageError("Give a recording id: macrec upload <id>") }
            var a: [String: JSONValue] = ["id": .string(id)]
            let d = (args.contains("--drive") ? ["drive"] : []) + (args.contains("--s3") ? ["s3"] : [])
            if !d.isEmpty { a["destinations"] = .array(d.map(JSONValue.string)) }
            err("Waiting for the person at the Mac to allow the upload…")
            finish(c.call("upload", a), json: json, render: renderRecording)
        case "record": record(c, args, json: json)
        default: usageError("Unknown command \(cmd).")
        }
    }

    // MARK: record

    static func record(_ c: Client, _ args: [String], json: Bool) -> Never {
        var a: [String: JSONValue] = ["target": .string("display"), "reason": .string("Recording started from the command line.")]
        var i = 0
        func value(_ flag: String) -> String {
            i += 1
            guard i < args.count else { usageError("\(flag) needs a value.") }
            return args[i]
        }
        while i < args.count {
            let f = args[i]
            switch f {
            case "--display":
                a["target"] = .string("display")
                if i + 1 < args.count, let n = Int(args[i + 1]) { a["displayId"] = .int(n); i += 1 }
            case "--window":
                guard let n = Int(value(f)) else { usageError("--window needs a window id from `macrec sources`.") }
                a["target"] = .string("window"); a["windowId"] = .int(n)
            case "--region":
                let p = value(f).split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                guard p.count == 4 else { usageError("--region needs x,y,width,height, such as 0,0,1280,720.") }
                a["target"] = .string("region")
                a["rect"] = .object(["x": .num(p[0]), "y": .num(p[1]), "width": .num(p[2]), "height": .num(p[3])])
            case "--mic": a["mic"] = .bool(true)
            case "--system-audio": a["systemAudio"] = .bool(true)
            case "--camera": a["camera"] = .bool(true)
            case "--max":
                guard let n = Int(value(f)) else { usageError("--max needs a number of minutes.") }
                a["maxMinutes"] = .int(n)
            case "--title": a["title"] = .string(value(f))
            case "--reason": a["reason"] = .string(value(f))
            default: usageError("Unknown option \(f).")
            }
            i += 1
        }
        err("Waiting for the person at the Mac to allow it…")
        let started = c.call("start_recording", a)
        guard !started.isError, let id = started.structured?.object?["recordingId"]?.string else { finish(started, json: json) { _, t in t } }
        let o = started.structured?.object ?? [:]
        let audio = [("mic", "microphone"), ("systemAudio", "system audio"), ("camera", "camera")].filter { o[$0.0]?.bool == true }.map(\.1)
        err("Recording \(id) (\(audio.isEmpty ? "no audio" : audio.joined(separator: ", "))). p + Enter: pause/resume · Enter or Ctrl-C: stop")

        // Commands from the keyboard and Ctrl-C, handled one at a time here.
        let events = EventQueue()
        // Ctrl-C and `kill` stop and export. A closed stdin (run from a script or an agent's shell) doesn't: the
        // recording then runs until a signal, the time limit, or Stop at the Mac.
        var sources: [DispatchSourceSignal] = []
        for sg in [SIGINT, SIGTERM, SIGHUP] {
            signal(sg, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sg, queue: .global())
            src.setEventHandler { events.put("stop") }
            src.resume()
            sources.append(src)
        }
        let reader = Thread {
            while let line = readLine() { events.put(line.trimmingCharacters(in: .whitespaces).lowercased() == "p" ? "pause" : "stop") }
        }
        reader.start()
        var paused = false
        while true {
            switch events.take(timeout: 2) {
            case "pause":
                let r = c.call(paused ? "resume" : "pause", [:])
                if r.isError { err(r.text) } else { paused.toggle(); err(paused ? "Paused. p + Enter resumes." : "Recording again.") }
            case "stop":
                err("Stopping, then exporting…")
                finish(c.call("stop", ["wait": .bool(true)]), json: json, render: renderRecording)
            default:
                // Ended at the Mac (stop button, time limit)?
                let s = c.call("status", [:])
                if let st = s.structured?.object, st["yourRecording"]?.isNull ?? true {
                    err("The recording ended at the Mac (stopped, or its time limit). Waiting for the export…")
                    var r = c.call("get_recording", ["id": .string(id)])
                    let until = Date().addingTimeInterval(300)
                    while Date() < until, let st = r.structured?.object?["status"]?.string, ["processing", "uploading"].contains(st) {
                        sleep(2)
                        r = c.call("get_recording", ["id": .string(id)])
                    }
                    finish(r, json: json, render: renderRecording)
                }
            }
        }
    }

    final class EventQueue: @unchecked Sendable {
        private var items: [String] = []
        private let lock = NSLock()
        private let sem = DispatchSemaphore(value: 0)
        func put(_ s: String) { lock.withLock { items.append(s) }; sem.signal() }
        func take(timeout: Double) -> String? {
            guard sem.wait(timeout: .now() + timeout) == .success else { return nil }
            return lock.withLock { items.isEmpty ? nil : items.removeFirst() }
        }
    }

    // MARK: Output

    static func finish(_ r: Client.Result, json: Bool, render: (JSONValue, String) -> String = { _, t in t }) -> Never {
        if r.isError { fail(r.text) }
        print(json ? (r.structured.map(MCP.pretty) ?? r.text) : render(r.structured ?? .null, r.text))
        exit(0)
    }

    static func renderStatus(_ v: JSONValue, _ text: String) -> String {
        guard let o = v.object else { return text }
        var lines = ["MacRec is \(o["phase"]?.string ?? "?")."]
        if o["agentsEnabled"]?.bool != true { lines.append(AgentTools.offMessage) }
        if let w = o["waitSeconds"]?.int { lines.append("Requests are paused for \(w) more seconds after several denials.") }
        return lines.joined(separator: "\n")
    }

    static func renderSources(_ v: JSONValue, _ text: String) -> String {
        guard let o = v.object else { return text }
        var lines = ["Displays:"]
        for d in o["displays"]?.array ?? [] {
            let x = d.object ?? [:]
            lines.append("  \(x["id"]?.int ?? 0)\t\(x["name"]?.string ?? "")  \(x["width"]?.int ?? 0)×\(x["height"]?.int ?? 0)\(x["main"]?.bool == true ? "  (main)" : "")")
        }
        lines.append("Windows:")
        for w in o["windows"]?.array ?? [] {
            let x = w.object ?? [:]
            lines.append("  \(x["id"]?.int ?? 0)\t\(x["app"]?.string ?? "")  \(x["width"]?.int ?? 0)×\(x["height"]?.int ?? 0)")
        }
        return lines.joined(separator: "\n")
    }

    static func renderList(_ v: JSONValue, _ text: String) -> String {
        let items = v.object?["recordings"]?.array ?? []
        if items.isEmpty { return "No recordings made from here yet." }
        return items.map { r in
            let x = r.object ?? [:]
            return "\(x["id"]?.string ?? "")  \(RecorderController.format(x["duration"]?.number ?? 0))  \(x["status"]?.string ?? "")  \(x["title"]?.string ?? "")"
        }.joined(separator: "\n")
    }

    static func renderRecording(_ v: JSONValue, _ text: String) -> String {
        guard let x = v.object else { return text }
        var lines = ["\(x["title"]?.string ?? "Recording") · \(RecorderController.format(x["duration"]?.number ?? 0)) · \(x["status"]?.string ?? "")"]
        if let f = x["file"]?.string { lines.append(f) }
        if let l = x["shareLink"]?.string { lines.append(l) }
        if let n = x["note"]?.string { lines.append(n) }
        if let e = x["error"]?.string { lines.append("Error: \(e)") }
        return lines.joined(separator: "\n")
    }

    static func err(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
    static func fail(_ s: String) -> Never { err("macrec: " + s); exit(1) }
    static func usageError(_ s: String) -> Never { err("macrec: " + s + "\nRun `macrec help` for the commands."); exit(2) }

    // MARK: Client

    /// A blocking MCP client over the app's socket.
    final class Client {
        struct Result { var text: String; var isError: Bool; var structured: JSONValue? }
        struct Failure: LocalizedError { let errorDescription: String? }

        private let fd: Int32
        private var pending = Data()
        private var nextID = 1

        private init(fd: Int32) { self.fd = fd }

        static func connect() throws -> Client {
            var fd = MCPHelper.connectSocket()
            if fd < 0 {
                MCPHelper.openApp()
                let until = Date().addingTimeInterval(20)
                while fd < 0, Date() < until { usleep(250_000); fd = MCPHelper.connectSocket() }
            }
            guard fd >= 0 else { throw Failure(errorDescription: "MacRec isn't running and couldn't be opened. Open MacRec, then try again.") }
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            let c = Client(fd: fd)
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
            _ = try c.request("initialize", ["protocolVersion": .string(MCP.versions[0]), "capabilities": .object([:]),
                                             "clientInfo": .object(["name": .string("macrec command line"), "version": .string(version)])])
            c.send(.object(["jsonrpc": .string("2.0"), "method": .string("notifications/initialized")]))
            return c
        }

        func call(_ tool: String, _ args: [String: JSONValue]) -> Result {
            do {
                let r = try request("tools/call", ["name": .string(tool), "arguments": .object(args)])
                let o = r.object ?? [:]
                let text = o["content"]?.array?.compactMap { $0.object?["text"]?.string }.joined(separator: "\n") ?? ""
                return Result(text: text, isError: o["isError"]?.bool ?? false, structured: o["structuredContent"])
            } catch {
                return Result(text: error.localizedDescription, isError: true, structured: nil)
            }
        }

        func request(_ method: String, _ params: [String: JSONValue]) throws -> JSONValue {
            let id = nextID; nextID += 1
            send(.object(["jsonrpc": .string("2.0"), "id": .int(id), "method": .string(method), "params": .object(params)]))
            while let line = readLine() {
                guard let v = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)), let o = v.object, o["id"]?.int == id else { continue }
                if let e = o["error"]?.object { throw Failure(errorDescription: e["message"]?.string ?? "MacRec answered with an error.") }
                return o["result"] ?? .null
            }
            throw Failure(errorDescription: "MacRec closed the connection.")
        }

        func send(_ v: JSONValue) {
            let data = Array((MCP.line(v) + "\n").utf8)
            var off = 0
            while off < data.count {
                let n = data[off...].withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return }
                off += n
            }
        }

        private func readLine() -> String? {
            var buf = [UInt8](repeating: 0, count: 65536)
            while true {
                if let nl = pending.firstIndex(of: 0x0A) {
                    let line = String(decoding: pending[pending.startIndex..<nl], as: UTF8.self)
                    pending.removeSubrange(pending.startIndex...nl)
                    return line
                }
                let n = Darwin.read(fd, &buf, buf.count)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return nil }
                pending.append(contentsOf: buf[0..<n])
            }
        }
    }
}
