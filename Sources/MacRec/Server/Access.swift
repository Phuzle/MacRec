import Foundation
import Hummingbird
import Security
import CryptoKit

/// Who may talk to the server (docs/api.md, "Access"): one-time tokens, session cookies, Host and Origin checks.
/// Sessions are kept (hashed) in `store`, so reopening the app doesn't sign the browser out.
final class AccessControl: @unchecked Sendable {
    static let cookieName = "macrec_session"
    static let tokenLifetime: TimeInterval = 60
    /// A session lasts this long after it was last used.
    static let sessionLifetime: TimeInterval = 30 * 24 * 3600
    /// Only rewrite the file when a session's expiry moves by more than this.
    private static let refreshStep: TimeInterval = 24 * 3600

    private let lock = NSLock()
    private var tokens: [String: Date] = [:]     // token → expiry
    private var sessions: [String: Date] = [:]   // SHA-256 of the cookie value → expiry
    private let store: URL?
    private var _port: Int
    private let devOrigin: String?
    private let extraHosts: Set<String>
    private let now: @Sendable () -> Date

    /// - devOrigin: `MACREC_DEV_ORIGIN`, honoured only in DEBUG builds (the caller decides).
    /// - extraHosts: tests only (the test frameworks send `Host: localhost`).
    /// - store: where sessions are kept between launches (nil: memory only, for tests).
    init(port: Int, devOrigin: String? = nil, extraHosts: Set<String> = [], store: URL? = nil,
         now: @escaping @Sendable () -> Date = { Date() }) {
        _port = port; self.devOrigin = devOrigin.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
        self.extraHosts = extraHosts; self.store = store; self.now = now
        if let store, let d = try? Data(contentsOf: store),
           let saved = try? JSONDecoder.iso.decode([String: Date].self, from: d) {
            let n = now()
            sessions = saved.filter { $0.value > n }
        }
    }

    var port: Int {
        get { lock.withLock { _port } }
        set { lock.withLock { _port = newValue } }
    }

    static func randomToken() -> String {
        var b = [UInt8](repeating: 0, count: 32)
        let ok = SecRandomCopyBytes(kSecRandomDefault, b.count, &b) == errSecSuccess
        if !ok { b = (0..<32).map { _ in UInt8.random(in: 0...255) } }
        return Data(b).base64URL
    }

    // MARK: Tokens and sessions

    func makeToken() -> String {
        let t = Self.randomToken()
        lock.withLock {
            let n = now()
            tokens = tokens.filter { $0.value > n }
            tokens[t] = n.addingTimeInterval(Self.tokenLifetime)
        }
        return t
    }

    /// Single use: a token is gone after the first try, valid or late.
    func redeem(_ token: String) -> String? {
        lock.withLock {
            let n = now()
            guard let exp = tokens.removeValue(forKey: token), exp > n else { return nil }
            let s = Self.randomToken()
            sessions = sessions.filter { $0.value > n }
            sessions[Self.hash(s)] = n.addingTimeInterval(Self.sessionLifetime)
            save()
            return s
        }
    }

    enum SessionCheck: Equatable { case none, valid, refreshed }

    func isSession(_ s: String?) -> Bool { checkSession(s) != .none }

    /// Each use moves the session's expiry along, at most once a day; `.refreshed` says it moved, so the cookie's
    /// Max-Age should be sent again (else the browser drops it 30 days after signing in, however often it's used).
    func checkSession(_ s: String?) -> SessionCheck {
        guard let s, !s.isEmpty else { return .none }
        return lock.withLock {
            let h = Self.hash(s), n = now()
            guard let exp = sessions[h], exp > n else { return .none }
            let fresh = n.addingTimeInterval(Self.sessionLifetime)
            guard fresh.timeIntervalSince(exp) > Self.refreshStep else { return .valid }
            sessions[h] = fresh; save()
            return .refreshed
        }
    }

    /// The session cookie, lasting as long as the server keeps the session.
    static func cookie(_ session: String) -> String {
        "\(cookieName)=\(session); HttpOnly; SameSite=Strict; Path=/; Max-Age=\(Int(sessionLifetime))"
    }

    /// Only hashes are written, so the file alone can't sign anyone in. Call with the lock held.
    private func save() {
        guard let store, let d = try? JSONEncoder.iso.encode(sessions) else { return }
        try? FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: store, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: store.path)
    }

    static func hash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Host and Origin

    var allowedHosts: Set<String> {
        let p = port
        var h: Set<String> = ["127.0.0.1:\(p)", "localhost:\(p)", "macrec.localhost:\(p)"]
        h.formUnion(extraHosts)
        if let d = devOrigin, let u = URL(string: d), let host = u.host { h.insert(u.port.map { "\(host):\($0)" } ?? host) }
        return h
    }

    func hostAllowed(_ host: String?) -> Bool {
        guard let host else { return false }
        return allowedHosts.contains(host.lowercased())
    }

    /// Changes need an Origin that matches the Host they were sent to (or the dev origin in DEBUG builds).
    func originAllowed(_ origin: String?, host: String?) -> Bool {
        guard let origin = origin?.lowercased(), let host = host?.lowercased() else { return false }
        if origin == "http://\(host)" { return true }
        if let d = devOrigin?.lowercased(), origin == d { return true }
        return false
    }

    static func isChange(_ m: HTTPRequest.Method) -> Bool { m == .post || m == .put || m == .patch || m == .delete }

    /// `next` must be a path on this server: one leading slash, no scheme, no `//host`, no backslashes.
    static func safeNext(_ next: String?) -> String {
        // Scalars, not Characters: "\r\n" is one Character in Swift and would slip past contains("\r").
        guard let n = next, n.hasPrefix("/"), !n.hasPrefix("//"),
              !n.unicodeScalars.contains(where: { $0 == "\\" || $0.value < 0x20 || $0.value == 0x7F }),
              URLComponents(string: n)?.host == nil else { return "/" }
        return n
    }
}

/// Runs before every route.
struct AccessMiddleware<Context: RequestContext>: RouterMiddleware {
    let access: AccessControl

    func handle(_ request: Request, context: Context, next: (Request, Context) async throws -> Response) async throws -> Response {
        let host = request.head.authority   // HTTP/1 `Host` ends up here
        let path = request.uri.path
        let isAPI = path.hasPrefix("/api/") || path.hasPrefix("/media/")
        guard access.hostAllowed(host) else {
            return APIError(.forbidden_host, "This address isn't allowed.", fix: "Open MacRec from the menu bar.").response(isAPI: true)
        }
        if path == "/auth" && request.method == .get { return authResponse(request) }
        let session = request.cookies[AccessControl.cookieName]?.value
        let check = access.checkSession(session)
        guard check != .none, let session else {
            return isAPI
                ? APIError(.unauthorized, "You're not signed in.", fix: "Open MacRec from the menu bar to sign in.").response(isAPI: true)
                : Pages.html(Pages.signIn, status: .unauthorized)
        }
        // Changes need a matching Origin. Reads that carry one (another local page's fetch or EventSource; the
        // cookie's SameSite ignores the port) must match too, so other pages can't read or hold an event stream.
        let origin = request.headers[.origin]
        if AccessControl.isChange(request.method) || origin != nil,
           !access.originAllowed(origin, host: host) {
            return APIError(.forbidden_origin, "This request came from another site, so it was refused.", fix: nil).response(isAPI: true)
        }
        var response = try await next(request, context)
        if check == .refreshed { response.headers[values: .setCookie].append(AccessControl.cookie(session)) }
        return response
    }

    private func authResponse(_ request: Request) -> Response {
        let q = request.uri.queryParameters
        guard let t = q["t"].map(String.init), let session = access.redeem(t) else {
            return Pages.html(Pages.signIn, status: .unauthorized)
        }
        var r = Response(status: .found, headers: [.location: AccessControl.safeNext(q["next"].map(String.init)), .cacheControl: "no-store"])
        // Max-Age matches the server's session lifetime, so quitting the browser or the app doesn't sign you out.
        r.headers[values: .setCookie] = [AccessControl.cookie(session)]
        return r
    }
}

extension APIError {
    func response(isAPI: Bool) -> Response { APIJSON.response(body, status: status) }
}

enum Pages {
    static func html(_ body: String, status: HTTPResponse.Status = .ok) -> Response {
        Response(status: status, headers: [.contentType: "text/html; charset=utf-8", .cacheControl: "no-store"],
                 body: .init(byteBuffer: ByteBuffer(string: body)))
    }
    private static func page(_ title: String, _ text: String) -> String {
        """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
        <title>\(title)</title><style>body{font:16px -apple-system,system-ui,sans-serif;display:grid;place-items:center;min-height:90vh;margin:0;color:#222;background:#fafafa}
        main{max-width:28rem;text-align:center}h1{font-size:1.25rem}p{color:#555}@media(prefers-color-scheme:dark){body{background:#111;color:#eee}p{color:#aaa}}</style></head>
        <body><main><h1>\(title)</h1><p>\(text)</p></main></body></html>
        """
    }
    static let signIn = page("MacRec", "Open MacRec from the menu bar to sign in.")
    static let notBuilt = page("The MacRec web UI isn't built",
                               "This build of MacRec has no web assets. Build <code>web/</code> and copy <code>web/dist</code> to <code>MacRec.app/Contents/Resources/web</code>, or set <code>MACREC_WEB_DIR</code>. The API under <code>/api</code> works.")
}

private extension JSONEncoder {
    static let iso: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
}
private extension JSONDecoder {
    static let iso: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}
