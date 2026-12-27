import Foundation
import AVFoundation
import Testing
import Hummingbird
import HummingbirdTesting
import HTTPTypes
@testable import MacRec

@Suite struct ByteRangeTests {
    @Test func parse() {
        #expect(ByteRange.parse(nil, size: 100) == .whole)
        #expect(ByteRange.parse("bytes=0-9", size: 100) == .part(0...9))
        #expect(ByteRange.parse("bytes=90-", size: 100) == .part(90...99))
        #expect(ByteRange.parse("bytes=-10", size: 100) == .part(90...99))
        #expect(ByteRange.parse("bytes=-500", size: 100) == .part(0...99))
        #expect(ByteRange.parse("bytes=50-500", size: 100) == .part(50...99), "end is clamped")
        #expect(ByteRange.parse("bytes=100-", size: 100) == .unsatisfiable)
        #expect(ByteRange.parse("bytes=9-3", size: 100) == .unsatisfiable)
        #expect(ByteRange.parse("bytes=-0", size: 100) == .unsatisfiable)
        #expect(ByteRange.parse("bytes=0-1,5-6", size: 100) == .whole, "several ranges: send it all")
        #expect(ByteRange.parse("items=0-1", size: 100) == .whole)
        #expect(ByteRange.parse("bytes=x-1", size: 100) == .whole)
    }
}

@Suite struct FileResponseTests {
    static func withFile(_ body: (URL, Data) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = Data((0..<300_000).map { UInt8($0 % 251) })
        let url = dir.appendingPathComponent("final.mp4")
        try data.write(to: url)
        try await body(url, data)
    }

    static func app(_ file: URL, access: AccessControl) -> some ApplicationProtocol {
        Application(router: WebServer.router(access: access, hub: EventHub(), assets: WebAssets(dir: nil)) { r in
            r.get("media/x/final") { req, ctx in try await FileResponder.respond(file: file, request: req, context: ctx) }
            r.get("media/x/missing") { req, ctx in
                try await FileResponder.respond(file: file.deletingLastPathComponent().appendingPathComponent("nope.mp4"), request: req, context: ctx)
            }
        })
    }

    @Test func rangeRequests() async throws {
        try await Self.withFile { url, data in
            let access = AccessControl(port: 7341, extraHosts: ["localhost"])
            let cookie = AccessFlowTests.cookie(access)
            try await Self.app(url, access: access).test(.router) { client in
                let whole = try await client.execute(uri: "/media/x/final", method: .get, headers: [.cookie: cookie])
                #expect(whole.status == .ok)
                #expect(whole.headers[.contentType] == "video/mp4")
                #expect(whole.headers[.acceptRanges] == "bytes")
                #expect(whole.headers[.contentLength] == "\(data.count)")
                #expect(Data(buffer: whole.body) == data)

                let part = try await client.execute(uri: "/media/x/final", method: .get, headers: [.cookie: cookie, .range: "bytes=1000-1999"])
                #expect(part.status == .partialContent)
                #expect(part.headers[.contentRange] == "bytes 1000-1999/\(data.count)")
                #expect(part.headers[.contentLength] == "1000")
                #expect(Data(buffer: part.body) == data[1000...1999])

                let tail = try await client.execute(uri: "/media/x/final", method: .get, headers: [.cookie: cookie, .range: "bytes=-100"])
                #expect(tail.status == .partialContent)
                #expect(Data(buffer: tail.body) == data.suffix(100))

                let open = try await client.execute(uri: "/media/x/final", method: .get, headers: [.cookie: cookie, .range: "bytes=299990-"])
                #expect(open.headers[.contentRange] == "bytes 299990-299999/\(data.count)")
                #expect(open.body.readableBytes == 10)

                let bad = try await client.execute(uri: "/media/x/final", method: .get, headers: [.cookie: cookie, .range: "bytes=400000-"])
                #expect(bad.status == .rangeNotSatisfiable)
                #expect(bad.headers[.contentRange] == "bytes */\(data.count)")

                let missing = try await client.execute(uri: "/media/x/missing", method: .get, headers: [.cookie: cookie])
                #expect(missing.status == .notFound)
                #expect(AccessFlowTests.errorCode(missing) == "not_found")

                let anon = try await client.execute(uri: "/media/x/final", method: .get, headers: [.range: "bytes=0-1"])
                #expect(anon.status == .unauthorized)
            }
        }
    }

    @Test func staticAssetsAndClientRoutes() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-web-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("assets"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "<html>app</html>".write(to: dir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try "console.log(1)".write(to: dir.appendingPathComponent("assets/app-1234.js"), atomically: true, encoding: .utf8)
        let assets = WebAssets(dir: dir)
        #expect(assets.isBuilt)
        let access = AccessControl(port: 7341, extraHosts: ["localhost"])
        let cookie = AccessFlowTests.cookie(access)
        let app = Application(router: WebServer.router(access: access, hub: EventHub(), assets: assets) { r in
            r.get("/") { req, ctx in try await assets.respond(req, context: ctx) }
            r.get("**") { req, ctx in try await assets.respond(req, context: ctx) }
        })
        try await app.test(.router) { client in
            let index = try await client.execute(uri: "/", method: .get, headers: [.cookie: cookie])
            #expect(String(buffer: index.body) == "<html>app</html>")
            #expect(index.headers[.cacheControl] == "no-cache")
            let js = try await client.execute(uri: "/assets/app-1234.js", method: .get, headers: [.cookie: cookie])
            #expect(js.headers[.contentType]?.hasPrefix("text/javascript") == true)
            #expect(js.headers[.cacheControl]?.contains("immutable") == true)
            let route = try await client.execute(uri: "/recordings/abc", method: .get, headers: [.cookie: cookie])
            #expect(String(buffer: route.body) == "<html>app</html>", "client-side routes get the app")
            let missing = try await client.execute(uri: "/assets/missing.js", method: .get, headers: [.cookie: cookie])
            #expect(missing.status == .notFound)
            let escape = try await client.execute(uri: "/../../etc/passwd", method: .get, headers: [.cookie: cookie])
            #expect(!String(buffer: escape.body).contains("root:"))
        }
        #expect(!WebAssets(dir: dir.appendingPathComponent("nope")).isBuilt)
        #expect(WebAssets.locate(environment: ["MACREC_WEB_DIR": dir.path]).root?.path == dir.standardizedFileURL.path)
    }
}

@Suite struct SSETests {
    struct P: Encodable { let a: Int; let b: String? }

    @Test func framing() {
        #expect(SSE.frame("state", data: "{\"a\":1}") == "event: state\ndata: {\"a\":1}\n\n")
        #expect(SSE.frame("x", data: "one\ntwo") == "event: x\ndata: one\ndata: two\n\n", "each line gets its own data: field")
        #expect(SSE.frame("bad\nname", data: "1").hasPrefix("event: badname\n"))
        #expect(SSE.frame("p", P(a: 1, b: nil)) == "event: p\ndata: {\"a\":1}\n\n" || SSE.frame("p", P(a: 1, b: nil)).contains("\"a\":1"))
        #expect(SSE.ping == ": ping\n\n")
        #expect(!SSE.frame("recording", P(a: 1, b: "line\nbreak")).dropLast(2).contains("\n\n"), "JSON escapes newlines, so one message stays one message")
    }

    @Test func hubFansOutAndThrottlesProgress() async throws {
        let hub = EventHub()
        let counts = Counts()
        hub.onClientsChanged = { c, m in counts.set(c, m) }
        let (a, sa) = hub.subscribe()
        let (_, sb) = hub.subscribe(micPreview: true)
        #expect(counts.get == (2, 1))
        hub.publish("state", P(a: 1, b: nil))
        hub.send(raw: SSE.frame("mic", data: "{}"), micPreviewOnly: true)
        let t0 = Date()
        hub.publishProgress(id: "r1", progress: 0.1, now: t0)
        hub.publishProgress(id: "r1", progress: 0.2, now: t0.addingTimeInterval(0.1))   // dropped: < 250 ms
        hub.publishProgress(id: "r2", progress: 0.5, now: t0.addingTimeInterval(0.1))   // other item: sent
        hub.publishProgress(id: "r1", progress: 0.3, now: t0.addingTimeInterval(0.3))
        hub.unsubscribe(a)
        #expect(counts.get == (1, 1))
        hub.finishAll()

        var gotA: [String] = []; for await m in sa { gotA.append(m) }
        var gotB: [String] = []; for await m in sb { gotB.append(m) }
        #expect(gotA.count == 4)
        #expect(gotA[0].hasPrefix("event: state\n"))
        #expect(gotA.filter { $0.contains("\"r1\"") }.count == 2)
        #expect(gotB.contains { $0.hasPrefix("event: mic\n") }, "mic preview clients get preview levels")
        #expect(!gotA.contains { $0.hasPrefix("event: mic\n") }, "others don't")
    }

    /// Reads the first message of a page's stream and confirms it if it's a `navigate` (as the web UI does).
    private static func answer(_ hub: EventHub, _ stream: AsyncStream<String>) async -> String? {
        for await m in stream {
            guard m.hasPrefix("event: navigate\n"), let r = m.range(of: "\"nonce\":\"") else { return nil }
            let nonce = String(m[r.upperBound...].prefix { $0 != "\"" })
            hub.ack(nonce)
            return nonce
        }
        return nil
    }

    @Test func navigateGoesToTheNewestPageOnly() async throws {
        let hub = EventHub()
        #expect(!hub.hasPage)
        #expect(await hub.navigateNewestPage(path: "/", timeout: 0.05) == nil, "no page: the app opens a new tab")
        let (_, mic) = hub.subscribe(micPreview: true)
        #expect(!hub.hasPage, "a mic-preview stream isn't a page")
        let (_, noID) = hub.subscribe()
        #expect(await hub.navigateNewestPage(path: "/", timeout: 0.05) == nil, "a stream without a page id is never a target")
        let (_, old) = hub.subscribe(page: "old")
        try await Task.sleep(for: .milliseconds(5))
        let (_, new) = hub.subscribe(page: "new")
        async let answered = Self.answer(hub, new)
        let nonce = await hub.navigateNewestPage(path: "/settings")
        let seen = await answered
        #expect(nonce != nil && nonce == seen)
        #expect(EventHub.pageID(nonce.map { Substring($0) }) != nil, "the nonce is safe to put in a URL and a script")
        #expect(!hub.ack(nonce!), "a nonce is good once")
        hub.finishAll()
        withExtendedLifetime((mic, noID, old)) {}
    }

    @Test func aPageThatDoesNotAnswerIsDropped() async throws {
        let hub = EventHub()
        let (_, closed) = hub.subscribe(page: "closed-tab")
        #expect(hub.clientCount == 1)
        #expect(await hub.navigateNewestPage(path: "/", timeout: 0.05) == nil, "no answer: the app opens a new tab")
        #expect(hub.clientCount == 0, "and the dead stream is dropped, so the next Open MacRec doesn't wait on it")
        withExtendedLifetime(closed) {}
    }

    @Test func busyPagesAreSkipped() async throws {
        let hub = EventHub()
        let (_, old) = hub.subscribe(page: "old")
        try await Task.sleep(for: .milliseconds(5))
        let (_, new) = hub.subscribe(page: "new")
        hub.setBusy(page: "new", true)
        async let answered = Self.answer(hub, old)
        #expect(await hub.navigateNewestPage(path: "/") != nil, "the older idle tab gets it")
        _ = await answered
        hub.setBusy(page: "old", true)
        #expect(await hub.navigateNewestPage(path: "/", timeout: 0.05) == nil, "all busy: the app opens a new tab")
        #expect(hub.clientCount == 2, "busy pages aren't dropped")
        hub.finishAll()
        withExtendedLifetime(new) {}
        #expect(EventHub.pageID("6F9619FF-8B86-D011-B42D-00C04FC964FF") != nil)
        #expect(EventHub.pageID("a b") == nil && EventHub.pageID("") == nil && EventHub.pageID(nil) == nil)
    }

    @Test func browserTabScripts() {
        let safari = BrowserTab.script(bundleID: "com.apple.Safari", marker: "#macrec-1234")
        #expect(safari?.contains("set current tab of w to t") == true)
        #expect(safari?.contains("contains \"#macrec-1234\"") == true, "the tab is found by the marker, not the host")
        #expect(safari?.contains("with timeout of 3 seconds") == true)
        #expect(BrowserTab.script(bundleID: "com.google.Chrome", marker: "#macrec-1")?.contains("active tab index") == true)
        #expect(BrowserTab.script(bundleID: "org.mozilla.firefox", marker: "x") == nil, "no tab scripting: just bring the app forward")
        #expect(BrowserTab.script(bundleID: "com.apple.Safari", marker: "a\"b")?.contains("a\"b") == false, "quotes can't break the script")
    }

    @Test func eventStreamResponse() async throws {
        let access = AccessControl(port: 7341, extraHosts: ["localhost"])
        let hub = EventHub()
        let cookie = AccessFlowTests.cookie(access)
        try await AccessFlowTests.app(access: access, hub: hub).test(.router) { client in
            let closer = Task {
                for _ in 0..<200 where hub.clientCount == 0 { try? await Task.sleep(for: .milliseconds(10)) }
                hub.publish("state", P(a: 2, b: nil))
                hub.send(raw: SSE.ping)
                hub.finishAll()
            }
            let r = try await client.execute(uri: "/api/events", method: .get, headers: [.cookie: cookie])
            await closer.value
            #expect(r.status == .ok)
            #expect(r.headers[.contentType]?.hasPrefix("text/event-stream") == true)
            let body = String(buffer: r.body)
            #expect(body.hasPrefix("event: hello\ndata: {\"ok\":true}\n\n"), "hello comes first")
            #expect(body.contains("event: state\ndata: {\"a\":2}\n\n"))
            #expect(body.hasSuffix(": ping\n\n"))
            #expect(hub.clientCount == 0)
        }
    }

    final class Counts: @unchecked Sendable {
        private let l = NSLock(); private var v = (0, 0)
        func set(_ a: Int, _ b: Int) { l.withLock { v = (a, b) } }
        var get: (Int, Int) { l.withLock { v } }
    }
}

@Suite struct ContractShapeTests {
    @Test func recordingSendsNullsAndMediaPaths() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-rec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("r1"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var r = Recording(title: "Test", folder: "r1", rawFile: "raw.mov", duration: 12.5)
        r.base = dir.path
        try Data(count: 1234).write(to: r.rawURL)
        let o = try #require(try JSONDecoder().decode(JSONValue.self, from: APIJSON.data(RecordingDTO(r))).object)
        let id = r.id.uuidString.lowercased()
        #expect(o["id"] == .string(id))
        #expect(o["error"] == JSONValue.null && o["note"] == JSONValue.null && o["trim"] == JSONValue.null && o["shareLink"] == JSONValue.null)
        #expect(o["hasRaw"] == .bool(true) && o["hasFinal"] == .bool(false) && o["cloudOnly"] == .bool(false))
        #expect(o["sizeBytes"] == .number(1234))
        #expect(o["status"] == .string("recorded"))
        #expect(o["links"] == .object([:]))
        let media = try #require(o["media"]?.object)
        #expect(media["raw"] == .string("/media/\(id)/raw"))
        #expect(media["final"] == JSONValue.null)
        #expect(media["thumb"] == .string("/media/\(id)/thumb.jpg"))
        #expect(media["stream"] == JSONValue.null && media["log"] == JSONValue.null)
        #expect(o["createdAt"]?.string?.hasSuffix("Z") == true, "ISO 8601 in UTC")

        r.trimStart = 2; r.links = ["s3": "https://x"]; r.remoteKeys = ["s3": "k"]; r.localDeleted = true
        try FileManager.default.removeItem(at: r.rawURL)
        let c = try #require(try JSONDecoder().decode(JSONValue.self, from: APIJSON.data(RecordingDTO(r))).object)
        #expect(c["cloudOnly"] == .bool(true))
        #expect(c["sizeBytes"] == .number(0))
        #expect(c["trim"] == .object(["start": .number(2), "end": .number(12.5)]))
        #expect(c["media"]?.object?["stream"] == .string("/media/\(id)/stream"))
        #expect(c["media"]?.object?["thumb"] == JSONValue.null)
    }

    @Test func errorBody() throws {
        let e = APIError(.busy, "Busy.")
        let o = try JSONDecoder().decode(JSONValue.self, from: APIJSON.data(e.body))
        #expect(o == .object(["error": .object(["code": .string("busy"), "message": .string("Busy."), "fix": .null])]))
        #expect(e.status == .conflict)
    }
}

@Suite struct SecretsMigrationTests {
    @Test func movesSecretsFileIntoKeychainThenDeletesIt() throws {
        let service = "dev.phuzle.MacRec.tests.\(UUID().uuidString)"
        defer { try? Keychain.delete(service: service, account: SecretsVault.account) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-sec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("secrets.json")
        let legacy = Secrets(s3Secret: "test-s3", driveClientSecret: "test-client", driveRefreshToken: "test-refresh")
        try JSONEncoder().encode(legacy).write(to: file)

        let loaded = SecretsVault.loadMigrating(file: file, service: service)
        #expect(loaded == legacy)
        #expect(!FileManager.default.fileExists(atPath: file.path), "file goes once the Keychain has it")
        #expect(try SecretsVault.read(service: service) == legacy)

        // Next launch: no file, read from the Keychain.
        #expect(SecretsVault.loadMigrating(file: file, service: service) == legacy)

        // Clearing every secret removes the item.
        try SecretsVault.save(Secrets(), service: service)
        #expect(try SecretsVault.read(service: service) == nil)
    }
}

@Suite struct MuteTests {
    /// 480 frames of mono Float32 at 48 kHz, every sample 0.5.
    static func loudBuffer() throws -> CMSampleBuffer {
        var asbd = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                                               mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                                               mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        var fmt: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &fmt)
        let frames = 480, n = frames * 4
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: n, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: n,
                                           flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        var samples = [Float](repeating: 0.5, count: frames)
        CMBlockBufferReplaceDataBytes(with: &samples, blockBuffer: block!, offsetIntoDestination: 0, dataLength: n)
        var sb: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: fmt!,
                                                             sampleCount: frames, presentationTimeStamp: CMTime(value: 7, timescale: 1),
                                                             packetDescriptions: nil, sampleBufferOut: &sb)
        return try #require(sb)
    }

    static func floats(_ sb: CMSampleBuffer) -> [Float] {
        let b = CMSampleBufferGetDataBuffer(sb)!
        var out = [Float](repeating: 1, count: CMBlockBufferGetDataLength(b) / 4)
        CMBlockBufferCopyDataBytes(b, atOffset: 0, dataLength: out.count * 4, destination: &out)
        return out
    }

    @Test func mutedAudioIsSilentWithTheSameTiming() throws {
        let loud = try Self.loudBuffer()
        let quiet = try #require(RecordingEngine.silenced(loud))
        #expect(Self.floats(quiet).allSatisfy { $0 == 0 })
        #expect(quiet.numSamples == loud.numSamples)
        #expect(quiet.presentationTimeStamp == loud.presentationTimeStamp)
        #expect(Self.floats(loud).allSatisfy { $0 == 0.5 }, "the captured buffer itself is left alone")
    }
}
