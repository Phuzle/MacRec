import Foundation
import Testing
import Hummingbird
import HummingbirdTesting
import HTTPTypes
@testable import MacRec

/// Locked clock for token expiry tests.
final class Clock: @unchecked Sendable {
    private let lock = NSLock(); private var t = Date(timeIntervalSince1970: 1_000_000)
    var now: Date { lock.withLock { t } }
    func advance(_ s: TimeInterval) { lock.withLock { t += s } }
}

@Suite struct AccessControlTests {
    @Test func tokenIsSingleUse() {
        let a = AccessControl(port: 7341)
        let t = a.makeToken()
        let s = a.redeem(t)
        #expect(s != nil)
        #expect(a.isSession(s))
        #expect(a.redeem(t) == nil, "a token works once")
    }

    @Test func tokenShape() {
        let t = AccessControl(port: 7341).makeToken()
        #expect(t.count == 43, "32 bytes in base64url without padding")
        #expect(t.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
    }

    @Test func tokenExpiresAfterSixtySeconds() {
        let clock = Clock()
        let a = AccessControl(port: 7341, now: { clock.now })
        let late = a.makeToken(), onTime = a.makeToken()
        clock.advance(59)
        #expect(a.redeem(onTime) != nil)
        clock.advance(2)
        #expect(a.redeem(late) == nil)
    }

    @Test func sessionsSurviveAnAppRestart() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-sessions-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = dir.appendingPathComponent("web-sessions.json")
        let clock = Clock()
        let first = AccessControl(port: 7341, store: store, now: { clock.now })
        let s = try #require(first.redeem(first.makeToken()))
        // A new instance (the app reopened) reads the same file.
        let second = AccessControl(port: 7341, store: store, now: { clock.now })
        #expect(second.isSession(s))
        #expect(!second.isSession("made-up"))
        // Only the hash is on disk, and only the owner can read it.
        let text = try String(contentsOf: store, encoding: .utf8)
        #expect(!text.contains(s))
        #expect(text.contains(AccessControl.hash(s)))
        let mode = try FileManager.default.attributesOfItem(atPath: store.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func sessionsExpireThirtyDaysAfterLastUse() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-sessions-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = dir.appendingPathComponent("web-sessions.json")
        let clock = Clock()
        let a = AccessControl(port: 7341, store: store, now: { clock.now })
        let s = try #require(a.redeem(a.makeToken()))
        clock.advance(20 * 86400)
        #expect(a.isSession(s), "used on day 20: lasts until day 50")
        clock.advance(25 * 86400)
        #expect(AccessControl(port: 7341, store: store, now: { clock.now }).isSession(s), "day 45, after a restart")
        clock.advance(31 * 86400)
        #expect(!a.isSession(s))
        #expect(!AccessControl(port: 7341, store: store, now: { clock.now }).isSession(s))
    }

    @Test func unknownSessionsAreRefused() {
        let a = AccessControl(port: 7341)
        #expect(!a.isSession(nil))
        #expect(!a.isSession(""))
        #expect(!a.isSession("made-up"))
    }

    @Test func hosts() {
        let a = AccessControl(port: 7345)
        for h in ["127.0.0.1:7345", "localhost:7345", "macrec.localhost:7345", "LOCALHOST:7345"] { #expect(a.hostAllowed(h), "\(h)") }
        for h in [nil, "", "127.0.0.1", "127.0.0.1:7341", "evil.com:7345", "evil.com", "192.168.1.2:7345", "localhost.evil.com:7345"] {
            #expect(!a.hostAllowed(h), "\(h ?? "nil")")
        }
    }

    @Test func origins() {
        let a = AccessControl(port: 7341)
        #expect(a.originAllowed("http://127.0.0.1:7341", host: "127.0.0.1:7341"))
        #expect(a.originAllowed("http://localhost:7341", host: "localhost:7341"))
        #expect(!a.originAllowed(nil, host: "127.0.0.1:7341"))
        #expect(!a.originAllowed("null", host: "127.0.0.1:7341"))
        #expect(!a.originAllowed("http://localhost:7341", host: "127.0.0.1:7341"), "must match the Host it was sent to")
        #expect(!a.originAllowed("https://127.0.0.1:7341", host: "127.0.0.1:7341"))
        #expect(!a.originAllowed("http://localhost:5173", host: "127.0.0.1:7341"), "dev origin is off unless configured")
        let dev = AccessControl(port: 7341, devOrigin: "http://localhost:5173/")
        #expect(dev.originAllowed("http://localhost:5173", host: "127.0.0.1:7341"))
        #expect(dev.hostAllowed("localhost:5173"))
    }

    @Test func nextMustStayOnThisServer() {
        #expect(AccessControl.safeNext(nil) == "/")
        #expect(AccessControl.safeNext("/settings/audio") == "/settings/audio")
        #expect(AccessControl.safeNext("/recording/abc?x=1") == "/recording/abc?x=1")
        for bad in ["", "settings", "//evil.com", "http://evil.com/", "/\\evil.com", "\\\\evil.com", "/a\r\nSet-Cookie: x=1"] {
            #expect(AccessControl.safeNext(bad) == "/", "\(bad)")
        }
    }
}

/// The whole access flow through the real middleware (the test framework always sends `Host: localhost`).
@Suite struct AccessFlowTests {
    struct Echo: Encodable { let ok = true }

    static func app(access: AccessControl, hub: EventHub = EventHub()) -> some ApplicationProtocol {
        let router = WebServer.router(access: access, hub: hub, assets: WebAssets(dir: nil)) { r in
            r.get("api/ping") { _, _ in APIJSON.response(Echo()) }
            r.post("api/ping") { _, _ in APIJSON.response(Echo()) }
            r.delete("api/ping") { _, _ in Response(status: .noContent) }
            r.get("api/events") { _, _ in hub.response(micPreview: false, hello: SSE.frame("hello", Echo())) }
            r.get("/") { req, ctx in try await WebAssets(dir: nil).respond(req, context: ctx) }
            r.get("**") { req, ctx in try await WebAssets(dir: nil).respond(req, context: ctx) }
        }
        return Application(router: router)
    }

    static func cookie(_ access: AccessControl) -> String {
        "\(AccessControl.cookieName)=\(access.redeem(access.makeToken())!)"
    }

    static func errorCode(_ r: TestResponse) -> String? {
        struct E: Decodable { struct I: Decodable { let code: String; let message: String; let fix: String? }; let error: I }
        return (try? JSONDecoder().decode(E.self, from: Data(buffer: r.body)))?.error.code
    }

    @Test func authSetsCookieAndRedirects() async throws {
        let access = AccessControl(port: 7341, extraHosts: ["localhost"])
        let token = access.makeToken()
        try await Self.app(access: access).test(.router) { client in
            let r = try await client.execute(uri: "/auth?t=\(token)&next=/settings/audio", method: .get)
            #expect(r.status == .found)
            #expect(r.headers[.location] == "/settings/audio")
            let set = try #require(r.headers[.setCookie])
            #expect(set.hasPrefix("macrec_session="))
            #expect(set.contains("HttpOnly"))
            #expect(set.contains("SameSite=Strict"))
            #expect(set.contains("Max-Age=2592000"), "the cookie outlives a browser or app restart")
            #expect(set.contains("Path=/"))
            let value = String(set.split(separator: ";")[0])

            let ok = try await client.execute(uri: "/api/ping", method: .get, headers: [.cookie: value])
            #expect(ok.status == .ok)

            let again = try await client.execute(uri: "/auth?t=\(token)", method: .get)
            #expect(again.status == .unauthorized, "token is single use")
            #expect(again.headers[.setCookie] == nil)
        }
    }

    @Test func authRefusesBadTokensAndOffsiteNext() async throws {
        let access = AccessControl(port: 7341, extraHosts: ["localhost"])
        let token = access.makeToken()
        try await Self.app(access: access).test(.router) { client in
            #expect(try await client.execute(uri: "/auth", method: .get).status == .unauthorized)
            #expect(try await client.execute(uri: "/auth?t=nope", method: .get).status == .unauthorized)
            let r = try await client.execute(uri: "/auth?t=\(token)&next=//evil.com/x", method: .get)
            #expect(r.status == .found)
            #expect(r.headers[.location] == "/")
        }
    }

    @Test func cookieIsRequired() async throws {
        let access = AccessControl(port: 7341, extraHosts: ["localhost"])
        try await Self.app(access: access).test(.router) { client in
            let api = try await client.execute(uri: "/api/ping", method: .get)
            #expect(api.status == .unauthorized)
            #expect(Self.errorCode(api) == "unauthorized")
            #expect(api.headers[.contentType]?.hasPrefix("application/json") == true)

            let media = try await client.execute(uri: "/media/x/final", method: .get)
            #expect(Self.errorCode(media) == "unauthorized")

            let page = try await client.execute(uri: "/library", method: .get)
            #expect(page.status == .unauthorized)
            #expect(page.headers[.contentType]?.hasPrefix("text/html") == true)
            #expect(String(buffer: page.body).contains("Open MacRec from the menu bar to sign in"))

            let forged = try await client.execute(uri: "/api/ping", method: .get, headers: [.cookie: "macrec_session=forged"])
            #expect(forged.status == .unauthorized)
        }
    }

    @Test func wrongHostIsRefused() async throws {
        // No "localhost" without a port: the framework's Host is refused like any other.
        let access = AccessControl(port: 7341)
        let token = access.makeToken()
        try await Self.app(access: access).test(.router) { client in
            let r = try await client.execute(uri: "/api/ping", method: .get, headers: [.cookie: Self.cookie(access)])
            #expect(r.status == .forbidden)
            #expect(Self.errorCode(r) == "forbidden_host")
            let auth = try await client.execute(uri: "/auth?t=\(token)", method: .get)
            #expect(auth.status == .forbidden, "the Host check comes before the token")
            #expect(access.redeem(token) != nil, "a refused Host doesn't burn the token")
        }
    }

    @Test func changesNeedAMatchingOrigin() async throws {
        let access = AccessControl(port: 7341, extraHosts: ["localhost"])
        try await Self.app(access: access).test(.router) { client in
            let c = Self.cookie(access)
            let none = try await client.execute(uri: "/api/ping", method: .post, headers: [.cookie: c])
            #expect(none.status == .forbidden)
            #expect(Self.errorCode(none) == "forbidden_origin")
            let evil = try await client.execute(uri: "/api/ping", method: .post, headers: [.cookie: c, .origin: "http://evil.com"])
            #expect(Self.errorCode(evil) == "forbidden_origin")
            let del = try await client.execute(uri: "/api/ping", method: .delete, headers: [.cookie: c, .origin: "http://evil.com"])
            #expect(Self.errorCode(del) == "forbidden_origin")
            let ok = try await client.execute(uri: "/api/ping", method: .post, headers: [.cookie: c, .origin: "http://localhost"])
            #expect(ok.status == .ok)
            let get = try await client.execute(uri: "/api/ping", method: .get, headers: [.cookie: c])
            #expect(get.status == .ok, "reads need no Origin")
            #expect(get.headers[.accessControlAllowOrigin] == nil, "no CORS headers")
            let otherPage = try await client.execute(uri: "/api/events", method: .get, headers: [.cookie: c, .origin: "http://127.0.0.1:5500"])
            #expect(Self.errorCode(otherPage) == "forbidden_origin", "another local page can't hold an event stream")
        }
    }

    @Test func theCookieIsRenewedWhenTheSessionIs() async throws {
        let clock = Clock()
        let access = AccessControl(port: 7341, extraHosts: ["localhost"], now: { clock.now })
        let c = Self.cookie(access)
        #expect(access.checkSession(String(c.split(separator: "=")[1])) == .valid, "used again the same day: nothing to renew")
        try await Self.app(access: access).test(.router) { client in
            let same = try await client.execute(uri: "/api/ping", method: .get, headers: [.cookie: c])
            #expect(same.headers[values: .setCookie].isEmpty)
            clock.advance(3 * 86400)
            let later = try await client.execute(uri: "/api/ping", method: .get, headers: [.cookie: c])
            let set = later.headers[values: .setCookie].joined()
            #expect(set.contains(c) && set.contains("Max-Age=2592000"), "a fresh Max-Age, so the browser keeps it as long as the server does")
        }
    }

    @Test func devOriginIsAllowedWhenSet() async throws {
        let access = AccessControl(port: 7341, devOrigin: "http://localhost:5173", extraHosts: ["localhost"])
        try await Self.app(access: access).test(.router) { client in
            let r = try await client.execute(uri: "/api/ping", method: .post, headers: [.cookie: Self.cookie(access), .origin: "http://localhost:5173"])
            #expect(r.status == .ok)
        }
    }

    @Test func placeholderWhenWebUIIsMissing() async throws {
        let access = AccessControl(port: 7341, extraHosts: ["localhost"])
        try await Self.app(access: access).test(.router) { client in
            let r = try await client.execute(uri: "/", method: .get, headers: [.cookie: Self.cookie(access)])
            #expect(r.status == .ok)
            #expect(String(buffer: r.body).contains("web UI isn't built"))
        }
    }

    @Test func unknownRoutesAnswerWithJSONErrors() async throws {
        let access = AccessControl(port: 7341, extraHosts: ["localhost"])
        try await Self.app(access: access).test(.router) { client in
            let r = try await client.execute(uri: "/api/ping", method: .put, headers: [.cookie: Self.cookie(access), .origin: "http://localhost"])
            #expect(r.status.code >= 400)
            #expect(Self.errorCode(r) != nil)
        }
    }
}
