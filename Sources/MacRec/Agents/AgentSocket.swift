import Foundation
import Darwin

/// The app's end of `MacRec --mcp`: a Unix socket in the support folder (mode 0600). Each connection is one agent
/// session; it ends when the agent quits. The socket carries MCP's stdio transport as is (JSON-RPC, one message a
/// line), so the helper only copies bytes. There's no secret: whatever connects can only ask, and every recording
/// and upload is decided by the person at the Mac (AgentApproval).
final class AgentSocket: @unchecked Sendable {
    static let shared = AgentSocket()
    static var path: String { Paths.support.appendingPathComponent("agents.sock").path }
    /// sockaddr_un holds 104 bytes, with the closing zero.
    static let maxPath = 103

    private var listenFD: Int32 = -1

    func start() {
        let p = Self.path
        guard p.utf8.count <= Self.maxPath else { NSLog("MacRec: agent socket path too long: \(p)"); return }
        unlink(p)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var addr = Self.address(p)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
        }
        guard ok, chmod(p, 0o600) == 0, listen(fd, 8) == 0 else { NSLog("MacRec: agent socket failed: \(errno)"); close(fd); return }
        listenFD = fd
        let t = Thread { [weak self] in self?.acceptLoop(fd) }
        t.name = "MacRec agent socket"
        t.start()
    }

    static func address(_ path: String) -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            let bytes = Array(path.utf8.prefix(maxPath))
            buf.copyBytes(from: bytes)
            buf[bytes.count] = 0
        }
        return addr
    }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let c = accept(fd, nil, nil)
            if c < 0 { if errno == EINTR { continue }; return }
            var one: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            let identity = AgentIdentityReader.read(socket: c)
            let conn = AgentConnection(fd: c)
            Task { @MainActor in AgentHub.shared.connected(conn, identity: identity) }
            let t = Thread {
                conn.readLoop()
                Task { @MainActor in AgentHub.shared.disconnected(conn.id) }
            }
            t.name = "MacRec agent"
            t.start()
        }
    }
}

/// One agent's connection: reads lines and hands them to the hub; answers go back with `send`.
final class AgentConnection: @unchecked Sendable {
    let id = UUID()
    private let fd: Int32
    private let writeLock = NSLock()
    private var closed = false
    /// A single message larger than this ends the connection.
    static let maxLine = 1 << 20

    init(fd: Int32) { self.fd = fd }

    func readLoop() {
        var pending = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &buf, buf.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            pending.append(contentsOf: buf[0..<n])
            while let nl = pending.firstIndex(of: 0x0A) {
                let line = String(decoding: pending[pending.startIndex..<nl], as: UTF8.self)
                pending.removeSubrange(pending.startIndex...nl)
                guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                let me = self
                Task { @MainActor in
                    if let reply = await AgentHub.shared.handle(line, from: me.id) { me.send(reply) }
                }
            }
            if pending.count > Self.maxLine { break }
        }
        writeLock.withLock { closed = true; close(fd) }
    }

    func send(_ line: String) {
        let data = Array((line + "\n").utf8)
        writeLock.withLock {
            guard !closed else { return }
            var off = 0
            while off < data.count {
                let n = data[off...].withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return }
                off += n
            }
        }
    }

    /// Ends the session from this side (Settings → Disconnect): the read loop sees the end and cleans up.
    func hangUp() { writeLock.withLock { if !closed { shutdown(fd, SHUT_RDWR) } } }
}

/// `MacRec --mcp`: what an MCP client runs. Connects to the running app's socket (opening the app if needed) and
/// copies stdin to it and its answers to stdout. Never returns.
enum MCPHelper {
    static func run() -> Never {
        var fd = connectSocket()
        if fd < 0 {
            openApp()
            let until = Date().addingTimeInterval(20)
            while fd < 0, Date() < until {
                usleep(250_000)
                fd = connectSocket()
            }
        }
        guard fd >= 0 else {
            FileHandle.standardError.write(Data("MacRec isn't running and couldn't be opened. Open MacRec, then try again.\n".utf8))
            exit(1)
        }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        signal(SIGPIPE, SIG_IGN)
        let up = Thread {
            pump(from: 0, to: fd)
            shutdown(fd, SHUT_WR)   // the agent is gone: the app ends the session, then the read below ends
        }
        up.start()
        pump(from: fd, to: 1)
        exit(0)
    }

    static func connectSocket() -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var addr = AgentSocket.address(AgentSocket.path)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
        }
        if !ok { close(fd); return -1 }
        return fd
    }

    /// Opens the app this helper belongs to, in the background. Found from the real executable, so it works through
    /// a `macrec` link too. A development build outside an .app can't be opened.
    static func openApp() {
        guard let exe = AgentIdentityReader.path(of: getpid()), let bundle = AgentIdentityReader.appBundle(exe) else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-g", bundle]
        try? p.run()
        p.waitUntilExit()
    }

    private static func pump(from src: Int32, to dst: Int32) {
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(src, &buf, buf.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return }
            var off = 0
            while off < n {
                let w = buf[off..<n].withUnsafeBufferPointer { write(dst, $0.baseAddress, $0.count) }
                if w < 0 && errno == EINTR { continue }
                if w <= 0 { return }
                off += w
            }
        }
    }
}
