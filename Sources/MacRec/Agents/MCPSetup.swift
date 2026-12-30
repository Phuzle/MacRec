import Foundation

/// `macrec setup [client]`: adds MacRec's MCP server to the AI agents on this Mac. Claude Code through its own
/// `claude mcp add`; Claude Desktop and Cursor by adding an entry to their JSON settings (the rest is kept, and the
/// old file is saved next to it as .bak). It only adds a way to ask: recording still needs Settings › AI agents on,
/// and your click each time.
enum MCPSetup {
    static let clients = ["claude-code", "claude-desktop", "cursor"]

    /// The real executable (not a `macrec` link), so the setting keeps working wherever the link goes.
    static var executable: String {
        AgentIdentityReader.path(of: getpid()) ?? CommandLine.arguments[0]
    }

    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    static var desktopConfig: URL { home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json") }
    static var cursorConfig: URL { home.appendingPathComponent(".cursor/mcp.json") }

    static func run(_ which: String?) -> Never {
        if let w = which, !clients.contains(w) {
            MacRecCLI.usageError("Unknown client \(w). Use one of: \(clients.joined(separator: ", ")).")
        }
        var tried = 0, failed = 0
        func step(_ name: String, _ found: Bool, _ f: () -> Result<String, Refusal>) {
            guard which == name || (which == nil && found) else { return }
            tried += 1
            switch f() {
            case .success(let m): print("✓ \(m)")
            case .failure(let e): failed += 1; MacRecCLI.err("✗ \(e.message)")
            }
        }
        step("claude-code", claudePath() != nil, claudeCode)
        step("claude-desktop", FileManager.default.fileExists(atPath: desktopConfig.deletingLastPathComponent().path)) {
            jsonConfig(desktopConfig, app: "Claude Desktop", restart: true)
        }
        step("cursor", FileManager.default.fileExists(atPath: cursorConfig.deletingLastPathComponent().path)) {
            jsonConfig(cursorConfig, app: "Cursor", restart: false)
        }
        if tried == 0 {
            print("No AI agent found. Add this MCP server by hand: \(executable) --mcp")
            exit(1)
        }
        print("Then turn on MacRec › Settings › AI agents › Let agents ask to record, if it's off.")
        exit(failed == 0 ? 0 : 1)
    }

    // MARK: Claude Code

    static func claudePath() -> String? {
        let fm = FileManager.default
        var dirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        dirs += [home.appendingPathComponent(".claude/local").path, home.appendingPathComponent(".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin"]
        return dirs.map { ($0 as NSString).appendingPathComponent("claude") }.first { fm.isExecutableFile(atPath: $0) }
    }

    static func claudeCode() -> Result<String, Refusal> {
        guard let claude = claudePath() else { return .failure("Claude Code isn't installed (no claude command found).") }
        let (code, out) = shell(claude, ["mcp", "add", "--scope", "user", "macrec", "--", executable, "--mcp"])
        if code == 0 { return .success("Claude Code: added macrec for every project (start a new session to use it).") }
        if out.lowercased().contains("already exists") { return .success("Claude Code: macrec is already added.") }
        return .failure("Claude Code: claude mcp add failed: \(out.trimmingCharacters(in: .whitespacesAndNewlines))")
    }

    static func shell(_ exe: String, _ args: [String]) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    // MARK: JSON settings (Claude Desktop, Cursor)

    /// Adds `mcpServers.macrec` to a client's settings file. Pure, for tests: returns the new file, or why not.
    static func adding(to data: Data?, command: String) -> Result<Data, Refusal> {
        var root: [String: Any] = [:]
        if let data, !data.isEmpty {
            guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .failure("its settings file isn't JSON MacRec can read; add the server by hand")
            }
            root = o
        }
        var servers = root["mcpServers"] as? [String: Any] ?? [:]
        servers["macrec"] = ["command": command, "args": ["--mcp"]]
        root["mcpServers"] = servers
        guard let out = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
            return .failure("couldn't write its settings")
        }
        return .success(out)
    }

    static func jsonConfig(_ url: URL, app: String, restart: Bool) -> Result<String, Refusal> {
        let old = try? Data(contentsOf: url)
        if let old, let o = try? JSONSerialization.jsonObject(with: old) as? [String: Any],
           let m = (o["mcpServers"] as? [String: Any])?["macrec"] as? [String: Any], m["command"] as? String == executable {
            return .success("\(app): macrec is already added.")
        }
        switch adding(to: old, command: executable) {
        case .failure(let e): return .failure("\(app): \(e.message).")
        case .success(let data):
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let old { try old.write(to: url.appendingPathExtension("bak")) }
                try data.write(to: url, options: .atomic)
            } catch { return .failure("\(app): couldn't save \(url.path): \(error.localizedDescription)") }
            return .success("\(app): added macrec to \(url.path)" + (restart ? ". Quit and reopen \(app) to use it." : "."))
        }
    }
}
