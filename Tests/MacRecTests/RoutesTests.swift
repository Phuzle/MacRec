import Foundation
import Testing
import Hummingbird
import HummingbirdTesting
import HTTPTypes
@testable import MacRec

/// The real routes. Only the library test reaches the app's state, and a test process always uses the
/// `tests` profile (its own support folder), never the real one.
@Suite(.serialized) struct RoutesTests {
    static func webDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-web-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try "<html>app</html>".write(to: dir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try "body{}".write(to: dir.appendingPathComponent("assets/app.css"), atomically: true, encoding: .utf8)
        return dir
    }

    static func app(_ access: AccessControl, web: URL?) -> some ApplicationProtocol {
        Application(router: WebServer.router(access: access, hub: EventHub(), assets: WebAssets(dir: web)))
    }

    @Test func pageFallbackServesTheApp() async throws {
        let web = try Self.webDir()
        defer { try? FileManager.default.removeItem(at: web) }
        let access = AccessControl(port: 7341, extraHosts: ["localhost"])
        let cookie = AccessFlowTests.cookie(access)
        try await Self.app(access, web: web).test(.router) { client in
            for path in ["/", "/recordings/0b7d3c1e-1111-2222-3333-444455556666", "/settings", "/settings/audio", "/welcome", "/a.b/c.d"] {
                let r = try await client.execute(uri: path, method: .get, headers: [.cookie: cookie])
                #expect(r.status == .ok, "\(path)")
                #expect(String(buffer: r.body) == "<html>app</html>", "\(path)")
                #expect(r.headers[.contentType]?.hasPrefix("text/html") == true)
            }
            let css = try await client.execute(uri: "/assets/app.css", method: .get, headers: [.cookie: cookie])
            #expect(String(buffer: css.body) == "body{}")
            #expect(try await client.execute(uri: "/assets/old-bundle.js", method: .get, headers: [.cookie: cookie]).status == .notFound)

            let api = try await client.execute(uri: "/api/nope", method: .get, headers: [.cookie: cookie])
            #expect(api.status == .notFound)
            #expect(AccessFlowTests.errorCode(api) == "not_found")
            let media = try await client.execute(uri: "/media/x/y/z", method: .get, headers: [.cookie: cookie])
            #expect(AccessFlowTests.errorCode(media) == "not_found", "media paths never get the app")

            let signedOut = try await client.execute(uri: "/settings/audio", method: .get)
            #expect(signedOut.status == .unauthorized)
            #expect(String(buffer: signedOut.body).contains("Open MacRec from the menu bar to sign in"))
        }
    }

    @Test func placeholderForEveryPageWithoutAssets() async throws {
        let access = AccessControl(port: 7341, extraHosts: ["localhost"])
        let cookie = AccessFlowTests.cookie(access)
        try await Self.app(access, web: nil).test(.router) { client in
            for path in ["/", "/settings/audio"] {
                let r = try await client.execute(uri: path, method: .get, headers: [.cookie: cookie])
                #expect(String(buffer: r.body).contains("web UI isn't built"), "\(path)")
            }
        }
    }

    @Test func folderRoutesCheckOriginAndName() async throws {
        let access = AccessControl(port: 7341, extraHosts: ["localhost"])
        let cookie = AccessFlowTests.cookie(access)
        try await Self.app(access, web: nil).test(.router) { client in
            let noOrigin = try await client.execute(uri: "/api/folders/recordings/choose", method: .post, headers: [.cookie: cookie])
            #expect(AccessFlowTests.errorCode(noOrigin) == "forbidden_origin")
            let bad = try await client.execute(uri: "/api/folders/desktop/reveal", method: .post, headers: [.cookie: cookie, .origin: "http://localhost"])
            #expect(bad.status == .notFound)
            #expect(AccessFlowTests.errorCode(bad) == "not_found")
        }
    }

    @MainActor
    @Test func deleteCloudRules() async throws {
        #expect(Profile.name == "tests")
        let lib = Library.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-dc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("r"), withIntermediateDirectories: true)
        func make(_ title: String, local: Bool, links: [String: String]?) throws -> Recording {
            var r = Recording(title: title, folder: "r", rawFile: "raw-\(UUID().uuidString).mov", duration: 3)
            r.base = dir.path; r.links = links
            if local { try Data(count: 10).write(to: r.rawURL) } else { r.localDeleted = links != nil ? true : nil }
            lib.add(r)
            return r
        }
        // No stored remote id: the cloud delete fails without any network call.
        let failing = try make("uploaded", local: true, links: ["s3": "https://example.invalid/a"])
        let notUploaded = try make("local", local: true, links: nil)
        let cloudOnly = try make("cloud", local: false, links: ["s3": "https://example.invalid/b"])
        defer {
            try? FileManager.default.removeItem(at: dir)           // first, so delete() has nothing to put in the Trash
            for r in [failing, notUploaded, cloudOnly] { lib.delete(r.id) }
        }

        let access = AccessControl(port: 7341, extraHosts: ["localhost"])
        let cookie = AccessFlowTests.cookie(access)
        let h: HTTPFields = [.cookie: cookie, .origin: "http://localhost"]
        try await Self.app(access, web: nil).test(.router) { client in
            let a = try await client.execute(uri: "/api/library/\(failing.id.apiID)/delete-cloud", method: .post, headers: h)
            #expect(a.status == .internalServerError)
            #expect(AccessFlowTests.errorCode(a) == "internal")
            let b = try await client.execute(uri: "/api/library/\(notUploaded.id.apiID)/delete-cloud", method: .post, headers: h)
            #expect(b.status == .badRequest)
            let c = try await client.execute(uri: "/api/library/\(cloudOnly.id.apiID)/delete-cloud", method: .post, headers: h)
            #expect(c.status == .badRequest)
            let d = try await client.execute(uri: "/api/library/\(UUID().uuidString)/delete-cloud", method: .post, headers: h)
            #expect(d.status == .notFound)
        }
        let after = try #require(lib.get(failing.id))
        #expect(after.links?["s3"] != nil, "a copy that failed to delete stays in links")
        #expect(after.error?.contains("Cloud delete failed") == true)
        #expect(FileManager.default.fileExists(atPath: after.rawURL.path), "local files are kept")
        #expect(lib.get(cloudOnly.id) != nil)
    }

    /// Open MacRec, Settings… and the first-run Welcome: each sign-in link lands on its web UI page, signed in.
    @MainActor @Test func appRouterLinksSignInToTheirPages() async throws {
        #expect(AppRouter.Page.library.path == "/")
        #expect(AppRouter.Page.settings.path == "/settings")
        #expect(AppRouter.Page.welcome.path == "/welcome")
        let id = UUID()
        #expect(AppRouter.Page.recording(id).path == "/recordings/\(id.uuidString.lowercased())")

        let web = try Self.webDir()
        defer { try? FileManager.default.removeItem(at: web) }
        let access = AccessControl(port: 7341, extraHosts: ["localhost"])
        let pages: [AppRouter.Page] = [.library, .settings, .welcome, .recording(id)]
        let links = try pages.map { p in
            let u = try #require(WebUI.signInURL(port: 7341, path: p.path, access: access))
            #expect(u.host == "127.0.0.1" && u.port == 7341 && u.path == "/auth")
            return (p.path, u.path + "?" + (u.query ?? ""))
        }
        try await Self.app(access, web: web).test(.router) { client in
            for (path, link) in links {
                let r = try await client.execute(uri: link, method: .get)
                #expect(r.status == .found, "\(path)")
                #expect(r.headers[.location] == path)
                let set = try #require(r.headers[.setCookie])
                let cookie = String(set.split(separator: ";")[0])
                let page = try await client.execute(uri: path, method: .get, headers: [.cookie: cookie])
                #expect(page.status == .ok, "\(path)")
                #expect(String(buffer: page.body) == "<html>app</html>")
            }
        }
    }
}
