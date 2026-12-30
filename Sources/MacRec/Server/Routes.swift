import Foundation
import Hummingbird

/// Every route in docs/api.md.
enum Routes {
    static func register(on router: Router<BasicRequestContext>, hub: EventHub, access: AccessControl, assets: WebAssets) {
        let api = router.group("api")

        api.get("about") { _, _ in APIJSON.response(await Backend.about(port: access.port)) }
        api.get("state") { _, _ in APIJSON.response(await Backend.state()) }

        api.post("record/start") { req, ctx in
            let b = try await req.json(Backend.StartBody.self, context: ctx)
            return APIJSON.response(try await Backend.start(b))
        }
        api.post("record/stop") { _, _ in APIJSON.response(await Backend.stop()) }
        api.post("record/pause") { _, _ in APIJSON.response(await Backend.pause()) }
        api.post("record/resume") { _, _ in APIJSON.response(await Backend.resume()) }
        api.post("record/cancel") { _, _ in APIJSON.response(await Backend.cancel()) }

        api.get("sources") { _, _ in APIJSON.response(await Backend.sources()) }
        api.get("permissions") { _, _ in APIJSON.response(await Backend.permissions()) }
        api.post("permissions/:kind/request") { _, ctx in
            APIJSON.response(try await Backend.requestPermission(try ctx.parameters.require("kind")))
        }

        api.get("settings") { _, _ in APIJSON.response(await Backend.settings()) }
        api.patch("settings") { req, ctx in
            let patch = try await req.json(JSONValue.self, context: ctx)
            guard let o = patch.object else { throw APIError(.bad_request, "Send an object with the settings to change.", fix: nil) }
            return APIJSON.response(try await Backend.patchSettings(o))
        }

        struct S3Secret: Decodable { let secret: String }
        struct DriveSecret: Decodable { let clientSecret: String }
        struct S3Flag: Encodable { let s3Secret: Bool }
        struct DriveFlag: Encodable { let driveClientSecret: Bool }
        api.put("secrets/s3") { req, ctx in
            let b = try await req.json(S3Secret.self, context: ctx)
            return APIJSON.response(S3Flag(s3Secret: try await Backend.setS3Secret(b.secret).s3Secret))
        }
        api.put("secrets/drive") { req, ctx in
            let b = try await req.json(DriveSecret.self, context: ctx)
            return APIJSON.response(DriveFlag(driveClientSecret: try await Backend.setDriveSecret(b.clientSecret).driveClientSecret))
        }

        struct Started: Encodable { let started: Bool }
        api.post("drive/connect") { _, _ in
            try await Backend.connectDrive(hub: hub)
            return APIJSON.response(Started(started: true))
        }
        api.post("drive/disconnect") { _, _ in APIJSON.response(try await Backend.disconnectDrive()) }
        api.post("test/:which") { _, ctx in APIJSON.response(try await Backend.test(try ctx.parameters.require("which"))) }
        api.get("storage") { _, _ in APIJSON.response(await Backend.storage()) }
        api.get("storage/cleanup") { _, _ in APIJSON.response(await Backend.cleanup()) }
        api.post("storage/cleanup") { req, ctx in
            let b = try await req.json(Backend.CleanupBody.self, context: ctx)
            return APIJSON.response(try await Backend.runCleanup(b))
        }

        // AI agents
        api.get("agents") { _, _ in APIJSON.response(await Backend.agents()) }
        api.post("agents/:id/disconnect") { _, ctx in APIJSON.response(try await Backend.disconnectAgent(try ctx.parameters.require("id"))) }

        // Folders
        api.post("folders/recordings/choose") { _, _ in APIJSON.response(try await Backend.chooseRecordingsFolder()) }
        api.post("folders/:which/reveal") { _, ctx in APIJSON.response(try await Backend.revealFolder(try ctx.parameters.require("which"))) }

        // Library
        api.get("library") { _, _ in APIJSON.response(await Backend.library()) }
        api.get("library/:id") { _, ctx in APIJSON.response(try await Backend.get(try ctx.parameters.require("id"))) }
        api.patch("library/:id") { req, ctx in
            let id = try ctx.parameters.require("id")
            guard let o = try await req.json(JSONValue.self, context: ctx).object else {
                throw APIError(.bad_request, "Send an object with title, starred or trim.", fix: nil)
            }
            return APIJSON.response(try await Backend.patch(id, o))
        }
        api.post("library/:id/process") { req, ctx in
            let id = try ctx.parameters.require("id")
            let b = try await req.json(Backend.ProcessBody.self, context: ctx)
            return APIJSON.response(try await Backend.process(id, b))
        }
        api.post("library/:id/upload") { req, ctx in
            let id = try ctx.parameters.require("id")
            let b = try await req.json(Backend.UploadBody.self, context: ctx)
            return APIJSON.response(try await Backend.upload(id, b))
        }
        api.post("library/:id/download") { _, ctx in APIJSON.response(try await Backend.download(try ctx.parameters.require("id"))) }
        api.post("library/:id/cancel") { _, ctx in APIJSON.response(try await Backend.cancelJob(try ctx.parameters.require("id"))) }
        api.post("library/:id/reveal") { _, ctx in APIJSON.response(try await Backend.reveal(try ctx.parameters.require("id"))) }
        api.post("library/:id/copy-link") { _, ctx in APIJSON.response(try await Backend.copyLink(try ctx.parameters.require("id"))) }
        api.post("library/:id/delete-cloud") { _, ctx in APIJSON.response(try await Backend.deleteCloud(try ctx.parameters.require("id"))) }
        // Transcripts
        api.get("transcription") { _, _ in APIJSON.response(await Backend.transcription()) }
        api.get("search") { req, _ in
            APIJSON.response(await Backend.search(req.uri.queryParameters["q"].map(String.init) ?? ""))
        }
        api.get("library/:id/transcript") { _, ctx in APIJSON.response(try await Backend.transcript(try ctx.parameters.require("id"))) }
        api.put("library/:id/transcript") { req, ctx in
            let id = try ctx.parameters.require("id")
            let b = try await req.json(Backend.TranscriptEdit.self, context: ctx)
            return APIJSON.response(try await Backend.putTranscript(id, b))
        }
        api.post("library/:id/transcript") { req, ctx in
            let id = try ctx.parameters.require("id")
            let b = try await req.json(Backend.TranscribeBody.self, context: ctx)
            return APIJSON.response(try await Backend.startTranscript(id, b))
        }
        api.get("library/:id/transcript.vtt") { req, ctx in
            let q = req.uri.queryParameters
            let vtt = try await Backend.captions(try ctx.parameters.require("id"), media: q["media"].map(String.init), language: q["lang"].map(String.init))
            return Response(status: .ok, headers: [.contentType: "text/vtt; charset=utf-8", .cacheControl: "no-store"],
                            body: .init(byteBuffer: ByteBuffer(string: vtt)))
        }
        api.delete("library/:id") { req, ctx in
            let cloud = ["1", "true"].contains(req.uri.queryParameters["cloud"].map(String.init) ?? "")
            try await Backend.delete(try ctx.parameters.require("id"), cloud: cloud)
            return Response(status: .noContent)
        }

        api.get("events") { req, _ in
            let mic = req.uri.queryParameters["micPreview"] == "1"
            let hello = SSE.frame("hello", HelloDTO(state: await Backend.state(), permissions: await Backend.permissions()))
            return hub.response(micPreview: mic, page: EventHub.pageID(req.uri.queryParameters["page"]), hello: hello)
        }
        struct PageState: Decodable { let busy: Bool }
        struct OpenPage: Decodable { let path: String }
        struct Navigated: Decodable { let nonce: String }
        // The page confirms a `navigate` (so the app knows the tab is alive, and can find it by the marker).
        api.post("navigated") { req, ctx in
            let body = try await req.json(Navigated.self, context: ctx)
            guard EventHub.pageID(Substring(body.nonce)) != nil, hub.ack(body.nonce) else {
                throw APIError(.not_found, "No such navigation (it may have timed out).", fix: nil)
            }
            return Response(status: .noContent)
        }
        // The page says whether it's busy (a dialog, an unsaved trim): "Open MacRec" then leaves it alone.
        api.put("pages/:id") { req, ctx in
            guard let page = EventHub.pageID(Substring(try ctx.parameters.require("id"))) else {
                throw APIError(.bad_request, "Bad page id.", fix: nil)
            }
            let body = try await req.json(PageState.self, context: ctx)
            hub.setBusy(page: page, body.busy)
            return Response(status: .noContent)
        }
        // A busy page got a "navigate" anyway (it became busy just then): open that page in a new tab.
        api.post("open") { req, ctx in
            let body = try await req.json(OpenPage.self, context: ctx)
            await MainActor.run { WebUI.open(path: body.path, reuse: false) }
            return Response(status: .noContent)
        }

        // Media
        let media = router.group("media")
        for kind in ["final", "raw", "log"] {
            media.get(":id/\(kind)") { req, ctx in
                guard case .file(let url, let type) = try await Backend.mediaFile(try ctx.parameters.require("id"), kind) else {
                    throw APIError(.not_found, "No such file.", fix: nil)
                }
                return try await FileResponder.respond(file: url, request: req, context: ctx, contentType: type)
            }
        }
        media.get(":id/stream") { req, ctx in
            switch try await Backend.stream(try ctx.parameters.require("id")) {
            case .redirect(let u): return Response(status: .found, headers: [.location: u.absoluteString, .cacheControl: "no-store"])
            case .proxy(let u, let h): return try await RemoteProxy.response(url: u, headers: h, range: req.headers[.range])
            case .file(let u, let t): return try await FileResponder.respond(file: u, request: req, context: ctx, contentType: t)
            }
        }
        media.get(":id/thumb.jpg") { req, ctx in
            let url = try await Backend.thumb(try ctx.parameters.require("id"))
            return try await FileResponder.respond(file: url, request: req, context: ctx, contentType: "image/jpeg")
        }

        // Unknown API and media paths are JSON 404s; every other GET is the web UI (a file, or index.html).
        api.on("**", method: .get) { _, _ -> Response in throw APIError(.not_found, "No such route.", fix: nil) }
        router.get("/") { req, ctx in try await assets.respond(req, context: ctx) }
        router.get("**") { req, ctx in try await assets.respond(req, context: ctx) }
    }
}
