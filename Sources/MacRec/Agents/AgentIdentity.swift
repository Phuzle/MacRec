import Foundation
import Darwin
import Security

/// Who is on the other end of an agent connection, as the Mac sees it: the program that started `MacRec --mcp`
/// (the MCP client) and the app it runs in, each with its code signature. What the client calls itself
/// (`clientInfo` in MCP's `initialize`) is kept apart, as a claim.
struct AgentIdentity: Equatable, Sendable {
    struct Proc: Equatable, Sendable {
        var pid: pid_t
        /// The executable's name, or the app's name for a program inside an .app. For a script run by an interpreter
        /// (node, python, bun…), the script's name, with the interpreter in brackets.
        var name: String
        var path: String
        /// The signer: the developer's name from the certificate, or "Apple". nil = unsigned or signed ad hoc.
        var signer: String?
        var team: String?
        var identifier: String?
    }

    /// The MCP client: the process that started `MacRec --mcp` (or, when something talks to the socket directly, that).
    var agent: Proc
    /// The app the client runs in (Terminal, an editor, a desktop app), when it isn't one itself.
    var host: Proc?
    /// It came through the `macrec` command line, not MCP.
    var viaCommandLine = false

    /// Matches "recordings this agent made" across sessions: the signature (team and identifier) when signed,
    /// otherwise the executable's path.
    var key: String {
        if let t = agent.team, !t.isEmpty { return "team:\(t):\(agent.identifier ?? agent.name)" }
        if agent.signer == "Apple", let i = agent.identifier { return "apple:\(i)" }
        return "path:\(agent.path)"
    }

    /// "claude", or the app's name.
    var title: String { agent.name }

    /// "signed by Anthropic PBC · in Terminal", "not signed · in iTerm2".
    var detail: String {
        var parts = [agent.signer.map { "signed by \($0)" } ?? "not signed"]
        if let h = host { parts.append("in \(h.name)") }
        if viaCommandLine { parts.append("using the macrec command") }
        return parts.joined(separator: " · ")
    }

    var isSigned: Bool { agent.signer != nil }
}

enum AgentIdentityReader {
    /// Interpreters whose script, not the interpreter itself, is the program worth naming.
    static let interpreters: Set<String> = ["node", "bun", "deno", "python", "python3", "ruby", "perl", "java", "uv", "npx", "bunx"]
    /// Shells and wrappers between the agent and `MacRec`: skipped, so the agent is what ran them.
    static let shells: Set<String> = ["sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "csh", "env", "login", "nohup", "timeout"]

    /// Reads the identity behind a connected socket, from its peer process.
    static func read(socket fd: Int32) -> AgentIdentity? {
        var pid: pid_t = 0
        var len = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) == 0, pid > 0 else { return nil }
        return read(peer: pid)
    }

    static func read(peer: pid_t) -> AgentIdentity? {
        guard let peerPath = path(of: peer) else { return nil }
        // The usual case: the peer is `MacRec --mcp`, so the agent is whatever started it.
        let ownPath = Bundle.main.executablePath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        var agentPID = peer
        var viaCLI = false
        if let ownPath, URL(fileURLWithPath: peerPath).resolvingSymlinksInPath().path == ownPath, let pp = parent(of: peer), pp > 1 {
            viaCLI = arguments(of: peer).dropFirst().first.map { MacRecCLI.commands.contains($0) && $0 != "mcp" } ?? false
            agentPID = pp
            // Skip the shells in between: whoever ran the shell is the one asking.
            var hops = 0
            while hops < 8, let path = path(of: agentPID), shells.contains(URL(fileURLWithPath: path).lastPathComponent.trimmingCharacters(in: CharacterSet(charactersIn: "-"))),
                  let up = parent(of: agentPID), up > 1 {
                agentPID = up; hops += 1
            }
        }
        guard let agent = proc(agentPID) else { return nil }
        var host: AgentIdentity.Proc?
        if appBundle(agent.path) == nil {
            var p = parent(of: agentPID), hops = 0
            while let pid = p, pid > 1, hops < 12 {
                if let path = path(of: pid), appBundle(path) != nil { host = proc(pid); break }
                p = parent(of: pid); hops += 1
            }
        }
        return AgentIdentity(agent: agent, host: host, viaCommandLine: viaCLI)
    }

    static func proc(_ pid: pid_t) -> AgentIdentity.Proc? {
        guard let path = path(of: pid) else { return nil }
        let sig = signature(pid)
        return AgentIdentity.Proc(pid: pid, name: displayName(path: path, args: arguments(of: pid)), path: path,
                                  signer: sig.signer, team: sig.team, identifier: sig.identifier)
    }

    /// The outermost .app a path is inside, if any.
    static func appBundle(_ path: String) -> String? {
        guard let r = path.range(of: ".app/") else { return nil }
        return String(path[..<r.lowerBound]) + ".app"
    }

    /// The name shown for a program: the app's name inside an .app, the script for an interpreter, else the file name.
    static func displayName(path: String, args: [String]) -> String {
        if let app = appBundle(path) {
            let b = Bundle(path: app)
            let n = (b?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? (b?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            return n ?? URL(fileURLWithPath: app).deletingPathExtension().lastPathComponent
        }
        let exe = URL(fileURLWithPath: path).lastPathComponent
        let base = exe.lowercased().replacingOccurrences(of: #"[0-9.]+$"#, with: "", options: .regularExpression)
        if interpreters.contains(base) || interpreters.contains(exe.lowercased()),
           let script = args.dropFirst().first(where: { !$0.hasPrefix("-") }) {
            return "\(scriptName(script)) (\(exe))"
        }
        return exe
    }

    /// ".../node_modules/@anthropic-ai/claude-code/cli.js" → "claude-code/cli.js"; "server.py" → "server.py".
    static func scriptName(_ s: String) -> String {
        let parts = s.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return parts.last ?? s }
        return parts.suffix(2).joined(separator: "/")
    }

    // MARK: Processes

    static func path(of pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard n > 0 else { return nil }
        return String(cString: buf)
    }

    static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }

    /// The process's arguments (argv), from KERN_PROCARGS2.
    static func arguments(of pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return [] }
        let argc = Int(buf.withUnsafeBytes { $0.load(as: Int32.self) })
        var i = 4
        while i < size, buf[i] != 0 { i += 1 }   // the executable path
        while i < size, buf[i] == 0 { i += 1 }   // padding
        var args: [String] = []
        while args.count < argc, i < size {
            let start = i
            while i < size, buf[i] != 0 { i += 1 }
            args.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }

    // MARK: Signatures

    static func signature(_ pid: pid_t) -> (signer: String?, team: String?, identifier: String?) {
        var code: SecCode?
        let attrs = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, [], nil) == errSecSuccess else { return (nil, nil, nil) }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return (nil, nil, nil) }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let d = info as? [String: Any] else { return (nil, nil, nil) }
        let team = d[kSecCodeInfoTeamIdentifier as String] as? String
        let identifier = d[kSecCodeInfoIdentifier as String] as? String
        let certs = d[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
        guard let leaf = certs.first, let summary = SecCertificateCopySubjectSummary(leaf) as String? else {
            return (nil, nil, identifier)   // ad hoc: no certificate, so no one vouches for it
        }
        return (signerName(summary), team, identifier)
    }

    /// "Developer ID Application: Anthropic PBC (Q6L2SF6YDW)" → "Anthropic PBC"; Apple's own certificates → "Apple".
    static func signerName(_ summary: String) -> String {
        if ["Software Signing", "Apple Mac OS Application Signing", "Apple iPhone OS Application Signing"].contains(summary) { return "Apple" }
        var s = summary
        if let r = s.range(of: ": ") { s = String(s[r.upperBound...]) }
        s = s.replacingOccurrences(of: #"\s*\([A-Z0-9]{10}\)$"#, with: "", options: .regularExpression)
        return s.isEmpty ? summary : s
    }
}
