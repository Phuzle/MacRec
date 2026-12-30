import Foundation
import ScreenCaptureKit

/// The tools an agent gets. Recording and uploading go through the person at the Mac (AgentApproval); an agent only
/// ever sees the recordings it made. Settings, secrets, deleting, cleanup and sign-ins are not offered at all.
@MainActor
enum AgentTools {
    static let instructions = """
    MacRec records this Mac's screen, then exports the video (auto-zoom on clicks, cut silences, captions) like any \
    recording made by hand. Every recording and every upload is approved by the person at the Mac in an overlay that \
    you can't see or press: start_recording and upload wait until they answer (up to 60 seconds). Record the smallest \
    area that shows the work (a window, or a region) and ask for the microphone, system audio or camera only when the \
    recording needs them. Pause while you work out the next step, so the video has no dead air. stop waits for the \
    export and returns the file.
    """

    nonisolated static let offMessage = "AI agents are turned off in MacRec. Ask the person at the Mac to turn on Settings → AI agents → Let agents ask to record."

    private static let empty: JSONValue = .object(["type": .string("object"), "properties": .object([:])])
    private static func schema(_ props: [String: JSONValue], required: [String] = []) -> JSONValue {
        .object(["type": .string("object"), "properties": .object(props), "required": .array(required.map(JSONValue.string))])
    }
    private static func prop(_ type: String, _ description: String, _ extra: [String: JSONValue] = [:]) -> JSONValue {
        var o: [String: JSONValue] = ["type": .string(type), "description": .string(description)]
        for (k, v) in extra { o[k] = v }
        return .object(o)
    }
    private static let idProp = prop("string", "A recording id, from start_recording or list_recordings.")

    static let all: [MCP.Tool] = [
        MCP.Tool(name: "status", title: "Recorder status",
                 description: "Whether MacRec is recording, whether agents are allowed to ask, and your current recording, if any.",
                 input: empty, readOnly: true),
        MCP.Tool(name: "list_sources", title: "Displays and windows",
                 description: "The displays (id, name, size in points) and the windows (id, app, size, display) you can record. Window titles are left out; the person at the Mac sees them when you ask.",
                 input: empty, readOnly: true),
        MCP.Tool(name: "start_recording", title: "Start a recording",
                 description: "Asks the person at the Mac to allow a recording, and starts it once they do (after MacRec's countdown). Returns the recording id, and which audio they allowed. If they already allowed you \"until this agent disconnects\", a recording of the same area with no more audio starts without asking. It stops by itself after maxMinutes, or when you disconnect.",
                 input: schema([
                    "target": prop("string", "display: a whole display. window: one window (follows it). region: part of a display.", ["enum": .array(["display", "window", "region"].map(JSONValue.string))]),
                    "displayId": prop("integer", "For display or region; default: the main display."),
                    "windowId": prop("integer", "For window, from list_sources."),
                    "rect": .object(["type": .string("object"), "description": .string("For region: the area in points, from the display's top-left corner."),
                                     "properties": .object(["x": prop("number", "left"), "y": prop("number", "top"), "width": prop("number", "at least 64"), "height": prop("number", "at least 64")]),
                                     "required": .array(["x", "y", "width", "height"].map(JSONValue.string))]),
                    "mic": prop("boolean", "Record the microphone. Default false."),
                    "systemAudio": prop("boolean", "Record the Mac's sound. Default false."),
                    "camera": prop("boolean", "Show the camera bubble. Default false."),
                    "reason": prop("string", "Why, in a sentence the person will read (at most 200 characters)."),
                    "title": prop("string", "The recording's title in the library."),
                    "maxMinutes": prop("integer", "Stop by itself after this many minutes of recording, 1 to 60. Default 10.", ["minimum": .int(1), "maximum": .int(60)]),
                 ], required: ["target", "reason"])),
        MCP.Tool(name: "pause", title: "Pause", description: "Pauses your recording; nothing is recorded until resume.", input: empty),
        MCP.Tool(name: "resume", title: "Resume", description: "Resumes your paused recording.", input: empty),
        MCP.Tool(name: "stop", title: "Stop and export",
                 description: "Stops your recording (or cancels it during the countdown). With wait (default true), returns once the export is done (up to 5 minutes), with the file's path.",
                 input: schema(["wait": prop("boolean", "Wait for the export. Default true.")])),
        MCP.Tool(name: "list_recordings", title: "Your recordings",
                 description: "The recordings you made (in this session or an earlier one), newest first. Other recordings are not shown.",
                 input: empty, readOnly: true),
        MCP.Tool(name: "get_recording", title: "A recording", description: "One of your recordings: status, file path, links.",
                 input: schema(["id": idProp], required: ["id"]), readOnly: true),
        MCP.Tool(name: "get_transcript", title: "Transcript", description: "The transcript of one of your recordings, as timed lines (in the export's time when it has one).",
                 input: schema(["id": idProp], required: ["id"]), readOnly: true),
        MCP.Tool(name: "upload", title: "Upload and share",
                 description: "Asks the person at the Mac to allow uploading one of your recordings, then uploads it and returns the links. Every upload asks.",
                 input: schema(["id": idProp, "destinations": .object(["type": .string("array"), "description": .string("Default: every destination turned on in MacRec."),
                                                                         "items": .object(["type": .string("string"), "enum": .array([.string("drive"), .string("s3")])])])],
                               required: ["id"])),
    ]

    static func call(_ name: String, _ a: [String: JSONValue], session s: AgentSession) async -> MCP.ToolResult {
        guard all.contains(where: { $0.name == name }) else { return .fail("No tool named \(name).") }
        if name == "status" { return status(s) }
        guard AgentHub.shared.enabled else { return .fail(offMessage) }
        switch name {
        case "list_sources": return await sources()
        case "start_recording": return await startRecording(a, s)
        case "pause": return pauseResume(s, pause: true)
        case "resume": return pauseResume(s, pause: false)
        case "stop": return await stop(a, s)
        case "list_recordings": return .ok(.object(["recordings": .array(own(s).prefix(50).map(summary))]))
        case "get_recording": return ownRecording(a, s).map { .ok(summary($0)) } ?? notYours
        case "get_transcript": return transcript(a, s)
        case "upload": return await upload(a, s)
        default: return .fail("No tool named \(name).")
        }
    }

    static var ctl: RecorderController { .shared }

    // MARK: Status and sources

    static func status(_ s: AgentSession) -> MCP.ToolResult {
        let mine = ctl.agentRun?.session == s.id
        let hub = AgentHub.shared
        return .ok(.obj([
            "agentsEnabled": .bool(hub.enabled),
            "phase": .string(ctl.phase.name),
            "yourRecording": mine ? .obj(["id": .str(ctl.currentID?.apiID), "elapsed": .num((ctl.elapsed * 10).rounded() / 10),
                                          "maxMinutes": .int(Int((ctl.agentRun?.maxSeconds ?? 0) / 60))]) : nil,
            "lastRecording": s.recordings.last.flatMap { Library.shared.get($0) }.map(summary),
            "allowedUntilDisconnect": .bool(s.grant != nil),
            "waitSeconds": hub.coolingOff(s).map(JSONValue.int),
        ]))
    }

    static func sources() async -> MCP.ToolResult {
        await ctl.catalog.refresh()
        if ctl.catalog.permissionDenied { return .fail(noScreenAccess) }
        let main = CGMainDisplayID()
        let displays = ctl.catalog.displays.map { d in
            JSONValue.obj(["id": .int(Int(d.displayID)), "name": .string(SourceCatalog.displayName(d)), "width": .int(Int(d.frame.width)),
                           "height": .int(Int(d.frame.height)), "main": .bool(d.displayID == main)])
        }
        let windows = ctl.catalog.windows.map { w in
            JSONValue.obj(["id": .int(Int(w.windowID)), "app": .string(w.owningApplication?.applicationName ?? "App"),
                           "width": .int(Int(w.frame.width)), "height": .int(Int(w.frame.height)),
                           "displayId": display(containing: w.frame).map { .int(Int($0.displayID)) }])
        }
        return .ok(.object(["displays": .array(displays), "windows": .array(windows)]))
    }

    static let noScreenAccess = "MacRec doesn't have Screen Recording permission. Ask the person at the Mac to allow it in System Settings → Privacy & Security → Screen & System Audio Recording."

    static func display(containing r: CGRect) -> SCDisplay? {
        ctl.catalog.displays.max { $0.frame.intersection(r).area < $1.frame.intersection(r).area }
    }

    static func mainDisplay() -> SCDisplay? {
        ctl.catalog.displays.first { $0.displayID == CGMainDisplayID() } ?? ctl.catalog.displays.first
    }

    // MARK: Start

    struct Target {
        var grant: AgentGrant.Target
        var text: String
        var icon: String
        var outline: CGRect                  // global, top-left origin (ScreenCaptureKit's coordinates)
        var mode: CaptureMode
        var displayID: CGDirectDisplayID?
        var windowID: CGWindowID?
        var region: (CGDirectDisplayID, CGRect)?
    }

    static func resolveTarget(_ a: [String: JSONValue]) -> Result<Target, Refusal> {
        guard let t = a["target"]?.string else { return .failure("Say what to record: target is display, window or region.") }
        func pickDisplay() -> SCDisplay? {
            guard let v = a["displayId"], !v.isNull else { return mainDisplay() }
            return v.int.flatMap { id in ctl.catalog.displays.first { Int($0.displayID) == id } }
        }
        switch t {
        case "display":
            guard let d = pickDisplay() else { return .failure("No display with that displayId. Call list_sources.") }
            return .success(Target(grant: .display(d.displayID), text: "The whole screen of \(SourceCatalog.displayName(d))", icon: "display",
                                   outline: d.frame, mode: .display, displayID: d.displayID))
        case "window":
            guard let id = a["windowId"]?.int, let w = ctl.catalog.windows.first(where: { Int($0.windowID) == id }) else {
                return .failure("Give a windowId from list_sources (the window must be on screen).")
            }
            let app = w.owningApplication?.applicationName ?? "App"
            let title = w.title.map { "“\(MCP.clip($0, 60))”" } ?? ""
            return .success(Target(grant: .window(w.windowID), text: "One window: \(app) \(title)".trimmingCharacters(in: .whitespaces),
                                   icon: "macwindow", outline: w.frame, mode: .window, windowID: w.windowID))
        case "region":
            guard let d = pickDisplay() else { return .failure("No display with that displayId. Call list_sources.") }
            guard let r = a["rect"]?.object, let x = r["x"]?.number, let y = r["y"]?.number, let w = r["width"]?.number, let h = r["height"]?.number,
                  [x, y, w, h].allSatisfy(\.isFinite) else {
                return .failure("For a region, give rect { x, y, width, height } in points from the display's top-left corner.")
            }
            let rect = CGRect(x: x, y: y, width: w, height: h).integral
            let bounds = CGRect(origin: .zero, size: d.frame.size)
            guard rect.width >= 64, rect.height >= 64, bounds.contains(rect) else {
                return .failure("rect must be at least 64×64 and inside the display (\(Int(bounds.width))×\(Int(bounds.height)) points).")
            }
            return .success(Target(grant: .region(display: d.displayID, rect: rect),
                                   text: "Part of \(SourceCatalog.displayName(d)): \(Int(rect.width))×\(Int(rect.height))", icon: "rectangle.dashed",
                                   outline: rect.offsetBy(dx: d.frame.minX, dy: d.frame.minY), mode: .region, displayID: d.displayID,
                                   region: (d.displayID, rect)))
        default:
            return .failure("target must be display, window or region.")
        }
    }

    static func startRecording(_ a: [String: JSONValue], _ s: AgentSession) async -> MCP.ToolResult {
        let hub = AgentHub.shared
        guard let raw = a["reason"]?.string, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .fail("Say why in reason: one sentence the person at the Mac will read.")
        }
        let reason = MCP.clip(raw, 200)
        var mic = a["mic"]?.bool ?? false, sys = a["systemAudio"]?.bool ?? false, cam = a["camera"]?.bool ?? false
        let maxMinutes = a["maxMinutes"]?.int ?? 10
        guard (1...60).contains(maxMinutes) else { return .fail("maxMinutes must be 1 to 60.") }
        let title = a["title"]?.string.map { MCP.clip($0, 100) }.flatMap { $0.isEmpty ? nil : $0 }
        guard ctl.state == .idle else { return .fail("MacRec is already recording. Wait until it's done, or call status.") }
        if let w = hub.coolingOff(s) {
            return .fail("The person at the Mac turned down several requests, so MacRec won't ask again for \(max(1, w / 60)) minute(s).")
        }
        guard !s.asking, !AgentApproval.shared.isOpen else {
            return .fail("MacRec is already asking the person at the Mac about another request. Try again in a minute.")
        }
        await ctl.catalog.refresh()
        if ctl.catalog.permissionDenied { return .fail(noScreenAccess) }
        let target: Target
        switch resolveTarget(a) {
        case .failure(let m): return .fail(m.message)
        case .success(let t): target = t
        }

        if let g = s.grant, g.covers(target.grant, mic: mic, systemAudio: sys, camera: cam) {
            hub.log(s, "record", "covered by this session's approval", target.text)
        } else {
            s.asking = true
            let answer = await AgentApproval.shared.ask(.record(.init(
                session: s.id, who: AgentApproval.Who(s), reason: reason, target: target.text, icon: target.icon, outline: target.outline,
                sources: .init(mic: mic, systemAudio: sys, camera: cam), maxMinutes: maxMinutes)))
            s.asking = false
            switch answer {
            case .denied:
                hub.refused(s); hub.log(s, "record", "denied", target.text)
                return .fail("The person at the Mac said no. Don't ask again for the same recording unless they tell you to.")
            case .timedOut:
                hub.refused(s); hub.log(s, "record", "not answered", target.text)
                return .fail("No one answered within 60 seconds, so nothing was recorded. The person may be away from the Mac.")
            case .cancelled:
                return .fail("The request was cancelled.")
            case .allowed(let src, let untilDisconnect):
                mic = src.mic; sys = src.systemAudio; cam = src.camera
                if untilDisconnect { s.grant = AgentGrant(target: target.grant, mic: mic, systemAudio: sys, camera: cam) }
                hub.log(s, "record", untilDisconnect ? "allowed until it disconnects" : "allowed once", target.text)
            }
        }
        guard ctl.state == .idle else { return .fail("Another recording started while MacRec was asking. Try again when it's done.") }
        let run = RecorderController.AgentRun(session: s.id, ref: s.ref, title: title, maxSeconds: Double(maxMinutes * 60),
                                              mic: mic, systemAudio: sys, camera: cam)
        switch await ctl.startForAgent(run, mode: target.mode, displayID: target.displayID, windowID: target.windowID, region: target.region) {
        case .failure(let m):
            hub.log(s, "record", "couldn't start", m.message)
            return .fail("Couldn't start the recording: \(m.message)")
        case .success(let id):
            s.recordings.append(id)
            return .ok(.obj([
                "recordingId": .string(id.apiID), "phase": .string(ctl.phase.name), "target": .string(target.text),
                "mic": .bool(mic), "systemAudio": .bool(sys), "camera": .bool(cam), "maxMinutes": .int(maxMinutes),
                "next": .string("Recording. Pause while you plan the next step; call stop when done."),
            ]))
        }
    }

    // MARK: Pause, resume, stop

    static func notYoursNow(_ s: AgentSession) -> MCP.ToolResult {
        if ctl.state == .idle {
            if let last = s.recordings.last {
                return .fail("Nothing is recording. Your last recording (\(last.apiID)) has ended; it may have been stopped at the Mac or reached its time limit.")
            }
            return .fail("Nothing is recording. Call start_recording first.")
        }
        return .fail("MacRec is recording, but not for you.")
    }

    static func pauseResume(_ s: AgentSession, pause: Bool) -> MCP.ToolResult {
        guard ctl.agentRun?.session == s.id else { return notYoursNow(s) }
        if pause {
            guard ctl.state == .recording else { return .fail("Can't pause: the recorder is \(ctl.phase.name).") }
            ctl.pause()
        } else {
            guard ctl.state == .paused else { return .fail("Can't resume: the recorder is \(ctl.phase.name).") }
            ctl.resume()
        }
        return .ok(.obj(["phase": .string(ctl.phase.name), "elapsed": .num((ctl.elapsed * 10).rounded() / 10)]))
    }

    static func stop(_ a: [String: JSONValue], _ s: AgentSession) async -> MCP.ToolResult {
        guard ctl.agentRun?.session == s.id else { return notYoursNow(s) }
        if case .countdown = ctl.state {
            ctl.cancelCountdown()
            return .ok(.obj(["phase": .string("idle"), "note": .string("Cancelled during the countdown; nothing was recorded.")]))
        }
        guard let id = ctl.currentID else { return .fail("The recording is still starting. Try again in a moment.") }
        await ctl.stop()
        guard let r = Library.shared.get(id) else { return .fail(ctl.lastError ?? "The recording couldn't be saved.") }
        AgentHub.shared.log(s, "stopped", "saved", RecorderController.format(r.duration))
        var timedOut = false
        if a["wait"]?.bool ?? true { timedOut = !(await waitForJobs(id, limit: 300)) }
        guard let done = Library.shared.get(id) else { return .fail("The recording is gone.") }
        var out = summary(done)
        if timedOut, case .object(var o) = out { o["note"] = .string("Still exporting; call get_recording later."); out = .object(o) }
        return .ok(out)
    }

    /// Waits until no export, transcript or upload is running for the recording. false = gave up at the limit.
    static func waitForJobs(_ id: UUID, limit: TimeInterval) async -> Bool {
        let until = Date().addingTimeInterval(limit)
        try? await Task.sleep(for: .milliseconds(300))
        while Date() < until {
            guard let r = Library.shared.get(id) else { return true }
            if !Pipeline.shared.isBusy(id), ![.processing, .uploading, .downloading].contains(r.status) { return true }
            try? await Task.sleep(for: .seconds(1))
        }
        return false
    }

    // MARK: Library

    static func own(_ s: AgentSession) -> [Recording] {
        Library.shared.items.filter { $0.startedBy?.key == s.ownerKey }.sorted { $0.createdAt > $1.createdAt }
    }

    static func ownRecording(_ a: [String: JSONValue], _ s: AgentSession) -> Recording? {
        guard let v = a["id"]?.string, let id = UUID(uuidString: v), let r = Library.shared.get(id), r.startedBy?.key == s.ownerKey else { return nil }
        return r
    }

    static let notYours = MCP.ToolResult.fail("None of your recordings has that id. You can only see recordings you made; call list_recordings.")

    static func summary(_ r: Recording) -> JSONValue {
        .obj([
            "id": .string(r.id.apiID), "title": .string(r.title), "createdAt": .string(ISO8601DateFormatter().string(from: r.createdAt)),
            "duration": .num((r.duration * 10).rounded() / 10), "status": .string(r.status.rawValue),
            "file": r.hasLocalFile ? .string(r.bestURL.path) : nil, "exported": .bool(r.hasFinalFile),
            "rawFile": r.hasRawFile ? .string(r.rawURL.path) : nil,
            "transcript": r.transcript.map { .string($0.status.rawValue) },
            "shareLink": .str(r.shareLink), "links": .object((r.links ?? [:]).mapValues(JSONValue.string)),
            "error": .str(r.error), "note": .str(r.note),
        ])
    }

    static func transcript(_ a: [String: JSONValue], _ s: AgentSession) -> MCP.ToolResult {
        guard let r = ownRecording(a, s) else { return notYours }
        guard let t = TranscriptStore.load(r) else {
            let st = r.transcript?.status.rawValue
            return .fail(st.map { "No transcript yet (it's \($0))." } ?? "This recording has no transcript.")
        }
        let media = r.hasFinalFile ? "final" : "raw"
        let cues = TranscriptStore.cues(r, t, media: media, language: nil) ?? TranscriptStore.cues(r, t, media: "raw", language: nil) ?? []
        var text = cues.map { "[\(RecorderController.format($0.start))] \($0.text.replacingOccurrences(of: "\n", with: " "))" }.joined(separator: "\n")
        if text.isEmpty { text = "(The transcript is empty: no speech was found.)" }
        if text.utf8.count > 200_000 { text = String(text.prefix(200_000)) + "\n…" }
        return MCP.ToolResult(text: text)
    }

    // MARK: Upload

    static func upload(_ a: [String: JSONValue], _ s: AgentSession) async -> MCP.ToolResult {
        let hub = AgentHub.shared
        guard let r = ownRecording(a, s) else { return notYours }
        if let w = hub.coolingOff(s) {
            return .fail("The person at the Mac turned down several requests, so MacRec won't ask again for \(max(1, w / 60)) minute(s).")
        }
        guard !s.asking, !AgentApproval.shared.isOpen else {
            return .fail("MacRec is already asking the person at the Mac about another request. Try again in a minute.")
        }
        let dest = a["destinations"]?.array?.compactMap(\.string)
        let targets: [UploadTarget]
        do { targets = try Backend.uploadTargets(r, destinations: dest) }
        catch let e as APIError { return .fail([e.message, e.fix].compactMap { $0 }.joined(separator: " ")) }
        catch { return .fail(error.localizedDescription) }
        let names = targets.map { Backend.destinationName($0) }
        s.asking = true
        let answer = await AgentApproval.shared.ask(.upload(.init(
            session: s.id, who: AgentApproval.Who(s), title: r.title, detail: "\(RecorderController.format(r.duration)) · \(ByteCountFormatter.string(fromByteCount: r.sizeBytes, countStyle: .file))",
            destinations: names)))
        s.asking = false
        switch answer {
        case .denied:
            hub.refused(s); hub.log(s, "upload", "denied", r.title)
            return .fail("The person at the Mac said no to uploading it.")
        case .timedOut:
            hub.refused(s); hub.log(s, "upload", "not answered", r.title)
            return .fail("No one answered within 60 seconds, so nothing was uploaded.")
        case .cancelled:
            return .fail("The request was cancelled.")
        case .allowed:
            hub.log(s, "upload", "allowed", "\(r.title) → \(names.joined(separator: ", "))")
        }
        guard !Pipeline.shared.isBusy(r.id) else { return .fail("MacRec is busy with this recording (an export or upload). Try again when it's done.") }
        Pipeline.shared.upload(r.id, destinations: targets)
        let finished = await waitForJobs(r.id, limit: 300)
        guard let done = Library.shared.get(r.id) else { return .fail("The recording is gone.") }
        if done.status == .failed { return .fail("The upload failed: \(done.error ?? "unknown error").") }
        var out = summary(done)
        if !finished, case .object(var o) = out { o["note"] = .string("Still uploading; call get_recording later."); out = .object(o) }
        return .ok(out)
    }
}

extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}
