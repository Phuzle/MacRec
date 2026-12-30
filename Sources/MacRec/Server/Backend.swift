import Foundation
import ScreenCaptureKit

/// The API's view of the app: every route ends up here, on the main actor, calling the same
/// `RecorderController`, `Library`, `Pipeline` and `SettingsStore` functions the menu and windows use.
@MainActor
enum Backend {
    static var ctl: RecorderController { .shared }
    static var lib: Library { .shared }
    static var pipeline: Pipeline { .shared }
    static var store: SettingsStore { .shared }

    // MARK: State

    static func state() -> RecorderStateDTO {
        let p = ctl.phase
        let live = p.name == "recording" || p.name == "paused"
        return RecorderStateDTO(phase: p.name, countdown: p.countdown, elapsed: (ctl.elapsed * 10).rounded() / 10,
                                elapsedText: ctl.elapsedText, lastError: ctl.lastError,
                                mic: .init(level: live ? Double(ctl.micLevel) : 0, warning: live ? ctl.micWarning : nil),
                                storage: DiskWatch.shared.reading.map(DiskDTO.init),
                                liveExport: live ? liveExportDTO() : nil)
    }

    static func liveExportDTO() -> LiveExportDTO? {
        let l = LiveExport.shared
        let status: String
        switch l.status {
        case .off: return nil
        case .working: status = "working"
        case .waiting: status = "waiting"
        case .upToDate: status = "upToDate"
        }
        return LiveExportDTO(status: status, text: l.statusText, doneSeconds: (l.doneSeconds * 10).rounded() / 10)
    }

    static func permissions() -> PermissionsDTO {
        let p = Permissions.current
        return PermissionsDTO(screen: p.screen.slug, microphone: p.microphone.slug, camera: p.camera.slug)
    }

    // MARK: Recording

    struct StartBody: Decodable { var mode: String?; var displayId: UInt32?; var windowId: UInt32? }

    static func start(_ b: StartBody) async throws -> RecorderStateDTO {
        var mode: CaptureMode?
        if let m = b.mode {
            guard let v = CaptureMode(slug: m) else { throw SettingsMapping.bad("mode", "must be \"display\", \"window\" or \"region\"") }
            mode = v
        }
        if ctl.state == .idle {
            ctl.startDetached(mode: mode, displayID: b.displayId, windowID: b.windowId)
            // Give it a moment to reach the countdown, the picker, or an error, so the answer says what happened.
            for _ in 0..<15 {
                try? await Task.sleep(for: .milliseconds(20))
                if ctl.state != .idle || ctl.lastError != nil { break }
            }
        }
        return state()
    }

    static func stop() async -> RecorderStateDTO { await ctl.stop(); return state() }
    static func pause() -> RecorderStateDTO { ctl.pause(); return state() }
    static func resume() -> RecorderStateDTO { ctl.resume(); return state() }
    static func cancel() -> RecorderStateDTO {
        if case .countdown = ctl.state { ctl.cancelCountdown() }
        return state()
    }

    static func sources() async -> SourcesDTO {
        await ctl.catalog.refresh()
        let displays = ctl.catalog.displays.map {
            SourcesDTO.Display(id: $0.displayID, name: SourceCatalog.displayName($0), width: $0.width, height: $0.height)
        }
        let windows = ctl.catalog.windows.map {
            SourcesDTO.Window(id: $0.windowID, app: $0.owningApplication?.applicationName ?? "App", title: $0.title ?? "")
        }
        return SourcesDTO(displays: displays, windows: windows,
                          mics: Devices.mics().map { .init(id: $0.id, name: $0.name, isDefault: $0.isDefault) },
                          cameras: Devices.cameras().map { .init(id: $0.id, name: $0.name) })
    }

    static func requestPermission(_ kind: String) async throws -> PermissionRequestDTO {
        guard let k = Permissions.Kind(rawValue: kind) else { throw APIError(.not_found, "No such permission.", fix: nil) }
        let opened = await Permissions.request(k)
        return PermissionRequestDTO(permissions: permissions(), openedSystemSettings: opened)
    }

    // MARK: Settings

    static func extras() -> SettingsExtras {
        SettingsExtras(launchAtLogin: LoginItem.isEnabled, recordingsFolder: Paths.recordings.path)
    }

    static func settings() -> SettingsDTO {
        SettingsMapping.dto(store.s, extras: extras(), secrets: SecretFlags(store.secrets))
    }

    static func patchSettings(_ patch: [String: JSONValue]) throws -> SettingsDTO {
        var s = store.s
        let before = extras()
        var x = before
        try SettingsMapping.apply(patch, to: &s, extras: &x)
        // Side effects outside AppSettings first, so a failure leaves everything as it was: the login item first,
        // as it can be set back, then the folder, which puts the login item back if it fails.
        let loginChanged = x.launchAtLogin != before.launchAtLogin
        if loginChanged {
            do { try LoginItem.set(x.launchAtLogin) }
            catch {
                throw APIError(.internal, "macOS didn't allow launch at login: \(error.localizedDescription)",
                               fix: "Move MacRec to /Applications, or allow it in System Settings › General › Login Items.")
            }
        }
        if x.recordingsFolder != before.recordingsFolder {
            do { try Paths.setRecordings(x.recordingsFolder) }
            catch {
                if loginChanged { try? LoginItem.set(before.launchAtLogin) }
                throw SettingsMapping.bad("recordingsFolder", "can't be used: \(error.localizedDescription)")
            }
        }
        let retentionChanged = s.deleteRawAfterDays != store.s.deleteRawAfterDays
        store.s = s   // shortcut changes re-register the hotkeys (RecorderController.installHotKeys)
        if retentionChanged { RawRetention.shared.apply() }   // what's already old enough goes now
        return settings()
    }

    static func setS3Secret(_ v: String) throws -> SecretFlags {
        try saveSecrets { $0.s3Secret = v.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    static func setDriveSecret(_ v: String) throws -> SecretFlags {
        try saveSecrets { $0.driveClientSecret = v.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private static func saveSecrets(_ change: (inout Secrets) -> Void) throws -> SecretFlags {
        do { try store.updateSecrets(change) }
        catch { throw APIError(.internal, error.localizedDescription, fix: "Unlock the login keychain and try again.") }
        return SecretFlags(store.secrets)
    }

    /// Starts Google sign-in; the outcome arrives as `settings` (and `driveConnect`) events.
    static func connectDrive(hub: EventHub) throws {
        guard !store.s.driveClientID.isEmpty else {
            throw APIError(.not_configured, "Google Drive needs an OAuth client ID first.", fix: "Enter the client ID (and secret) in Settings › Uploads.")
        }
        guard !pipeline.driveConnecting else { throw APIError.busy("Google sign-in is already open in your browser.") }
        Task { @MainActor in
            do {
                try await pipeline.connectDrive()
                hub.publish("driveConnect", TestResultDTO(ok: true, message: "Connected to Google Drive"))
            } catch {
                hub.publish("driveConnect", TestResultDTO(ok: false, message: error.localizedDescription))
            }
        }
    }

    static func disconnectDrive() throws -> SettingsDTO {
        do { try pipeline.disconnectDrive() }
        catch { throw APIError(.internal, error.localizedDescription, fix: "Unlock the login keychain and try again.") }
        return settings()
    }

    static func test(_ which: String) async throws -> TestResultDTO {
        switch which {
        case "s3": let r = await pipeline.testS3(); return TestResultDTO(ok: r.ok, message: r.message)
        case "drive": let r = await pipeline.testDrive(); return TestResultDTO(ok: r.ok, message: r.message)
        default: throw APIError(.not_found, "No such test.", fix: nil)
        }
    }

    static func storage() async -> StorageDTO {
        let l = StorageReport.local()
        let s = store.s
        var errors: [String: String] = [:]
        var drive: StorageDTO.Drive?, s3: StorageDTO.S3?
        if s.s3On {
            do { let u = try await StorageReport.s3(); s3 = .init(usedBytes: u.usedBytes, count: u.count) }
            catch { errors["s3"] = error.localizedDescription }
        }
        if s.driveOn {
            do {
                let u = try await StorageReport.drive()
                let typical = DiskSpace.typicalUpload(lib.items.map(\.sizeBytes))
                drive = .init(usedBytes: u.usedBytes, limitBytes: u.limitBytes, appBytes: u.appBytes, appCount: u.appCount,
                              level: DiskSpace.cloudLevel(used: u.usedBytes, limit: u.limitBytes, typical: typical).rawValue,
                              typicalBytes: typical)
            }
            catch { errors["drive"] = error.localizedDescription }
        }
        DiskWatch.shared.checkIdle()
        return StorageDTO(local: .init(usedBytes: l.usedBytes, freeBytes: l.freeBytes, count: l.count, disk: DiskWatch.shared.reading.map(DiskDTO.init)),
                          drive: drive, s3: s3, errors: errors)
    }

    // MARK: Free up space

    static func cleanup() async -> CleanupDTO {
        CleanupDTO(await cleanupOffer())
    }

    /// The offer, worked out off the main actor from a snapshot of the library and of what's busy.
    static func cleanupOffer() async -> Cleanup.Offer {
        let items = Library.shared.items
        let busy = Set(items.map(\.id).filter(pipeline.isBusy))
        return await Task.detached(priority: .userInitiated) { Cleanup.offer(items) { busy.contains($0) } }.value
    }

    struct CleanupBody: Decodable { var deleteLocal: [String]?; var deleteRaw: [String]?; var deleteDrive: [String]?; var temp: Bool? }

    static func runCleanup(_ b: CleanupBody) async throws -> CleanupDTO {
        func ids(_ v: [String]?, _ key: String) throws -> [UUID] {
            try (v ?? []).map { s in
                guard let id = UUID(uuidString: s) else { throw SettingsMapping.bad(key, "has an id that isn't a recording: \(s)") }
                return id
            }
        }
        let local = try ids(b.deleteLocal, "deleteLocal"), raw = try ids(b.deleteRaw, "deleteRaw"), drive = try ids(b.deleteDrive, "deleteDrive")
        guard !local.isEmpty || !raw.isEmpty || !drive.isEmpty || b.temp == true else { throw APIError(.bad_request, "Nothing was picked to delete.", fix: nil) }
        // Drive copies: checked before anything is deleted. Never with the local copy too: that could be the last one.
        var driveBytes: [UUID: Int64] = [:]
        for id in drive {
            guard let r = lib.get(id) else { throw APIError.notFound }
            if pipeline.isBusy(id) { throw APIError.busy("Something is still running for “\(r.title)”.") }
            guard Cleanup.canDeleteDriveCopy(r) else { throw APIError(.bad_request, "“\(r.title)” has no Google Drive copy MacRec can delete, or it's the only copy.", fix: nil) }
            if local.contains(id) { throw APIError(.bad_request, "Pick the local copy or the Drive copy of “\(r.title)”, not both.", fix: nil) }
            driveBytes[id] = Cleanup.size(r.bestURL)
        }
        do {
            let freed = try Cleanup.run(deleteLocal: local, deleteRaw: raw, temp: b.temp == true, lib: Library.shared, busy: pipeline.isBusy)
            var freedDrive: Int64 = 0, failures: [String] = []
            for id in drive {
                do { try await pipeline.deleteCloudCopies(id, only: "drive"); freedDrive += driveBytes[id] ?? 0 }
                catch { failures.append("\(lib.get(id)?.title ?? id.apiID): \(error.localizedDescription)") }
            }
            DiskWatch.shared.checkIdle()
            if !failures.isEmpty {
                throw APIError(.internal, "Some Drive copies couldn't be deleted: " + failures.joined(separator: " · "),
                               fix: "Everything else picked was deleted. Try again, or delete them in Google Drive.")
            }
            return CleanupDTO(await cleanupOffer(), freed: freed,
                              freedDrive: drive.isEmpty ? nil : freedDrive)
        } catch let e as Cleanup.Failure {
            switch e {
            case .notFound: throw APIError.notFound
            case .busy(let t): throw APIError.busy("Something is still running for “\(t)”.")
            case .notAllowed(let m): throw APIError(.bad_request, m, fix: nil)
            }
        }
    }

    static func about(port: Int) async -> AboutDTO {
        let ff = await FFmpegInfo.shared.get()
        return AboutDTO(version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev",
                        ffmpeg: ff.map { .init(path: $0.path, version: $0.version) },
                        folders: .init(recordings: Paths.recordings.path, support: Paths.support.path), port: port)
    }

    // MARK: Folders

    struct ChosenFolder: Encodable, Sendable { @Null var path: String? }
    struct OK: Encodable, Sendable { var ok = true }

    static func chooseRecordingsFolder() async throws -> ChosenFolder {
        do { return ChosenFolder(path: try await FolderActions.chooseRecordings()) }
        catch { throw SettingsMapping.bad("recordingsFolder", "can't be used: \(error.localizedDescription)") }
    }

    static func revealFolder(_ which: String) throws -> OK {
        switch which {
        case "recordings": FolderActions.reveal(Paths.recordings)
        case "support": FolderActions.reveal(Paths.support)
        default: throw APIError(.not_found, "No such folder.", fix: nil)
        }
        return OK()
    }

    // MARK: Library

    static func recording(_ id: String) throws -> Recording {
        guard let u = UUID(uuidString: id), let r = lib.get(u) else { throw APIError.notFound }
        return r
    }

    static func library() -> LibraryDTO { LibraryDTO(items: lib.items.sorted { $0.createdAt > $1.createdAt }.map(RecordingDTO.init)) }

    static func get(_ id: String) throws -> RecordingDTO { RecordingDTO(try recording(id)) }

    static func patch(_ id: String, _ body: [String: JSONValue]) throws -> RecordingDTO {
        let r = try recording(id)
        for k in body.keys where !["title", "starred", "trim"].contains(k) {
            throw APIError(.bad_request, "\"\(k)\" can't be changed here.", fix: "Send only title, starred or trim.")
        }
        var title: String?, starred: Bool?, trim: (Double, Double)??
        if let v = body["title"] {
            guard let t = v.string?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { throw SettingsMapping.bad("title", "must be a non-empty string") }
            title = t
        }
        if let v = body["starred"] {
            guard let b = v.bool else { throw SettingsMapping.bad("starred", "must be true or false") }
            starred = b
        }
        if let v = body["trim"] {
            if v.isNull { trim = .some(nil) } else {
                guard let o = v.object, let a = o["start"]?.number, let b = o["end"]?.number,
                      a.isFinite, b.isFinite, a >= 0, b > a, b <= r.duration + 0.05 else {
                    throw SettingsMapping.bad("trim", "must be { start, end } in seconds with 0 ≤ start < end ≤ duration, or null")
                }
                trim = .some((a, min(b, r.duration)))
            }
        }
        if let title { lib.rename(r.id, to: title) }
        if let starred { lib.setStarred(r.id, starred) }
        if let trim {
            if let (a, b) = trim { lib.setTrim(r.id, start: a, end: b) } else { lib.setTrim(r.id, start: nil, end: nil) }
        }
        return try get(id)
    }

    struct ProcessBody: Decodable { var skipRnnoise: Bool?; var profile: String? }

    static func process(_ id: String, _ b: ProcessBody) throws -> RecordingDTO {
        let r = try recording(id)
        var profile: ExportProfile?
        if let p = b.profile {
            guard let v = ExportProfile(slug: p) else { throw SettingsMapping.bad("profile", "must be \"share\", \"web\" or \"archive\"") }
            profile = v
        }
        guard !pipeline.isBusy(r.id) else { throw APIError.busy() }
        guard r.hasRawFile else {
            throw APIError(.bad_request, "The raw capture isn't on this Mac, so it can't be exported again.", fix: nil)
        }
        guard FFmpeg.path != nil else {
            throw APIError(.not_configured, "ffmpeg isn't installed.", fix: "Install it with: brew install ffmpeg")
        }
        pipeline.process(r.id, skipRnnoise: b.skipRnnoise ?? false, profile: profile)
        return try get(id)
    }

    struct UploadBody: Decodable { var destinations: [String]? }

    static func upload(_ id: String, _ b: UploadBody) throws -> RecordingDTO {
        let r = try recording(id)
        let targets = try uploadTargets(r, destinations: b.destinations)
        pipeline.upload(r.id, destinations: b.destinations == nil ? nil : targets)
        return try get(id)
    }

    /// Checks that a recording can be uploaded to `destinations` (nil: every destination turned on), and returns them.
    static func uploadTargets(_ r: Recording, destinations: [String]?) throws -> [UploadTarget] {
        var targets: [UploadTarget]?
        if let d = destinations {
            let t = d.compactMap(UploadTarget.init(destination:))
            guard t.count == d.count, !t.isEmpty else { throw SettingsMapping.bad("destinations", "must list \"drive\" and/or \"s3\"") }
            targets = Array(NSOrderedSet(array: t).array as! [UploadTarget])
        }
        let chosen = targets ?? store.s.targets
        guard !chosen.isEmpty else {
            throw APIError(.not_configured, "No upload destination is turned on.", fix: "Turn on Google Drive or S3 in Settings › Uploads.")
        }
        for t in chosen {
            do { _ = try pipeline.makeUploader(t) }
            catch {
                throw APIError(.not_configured, error.localizedDescription, fix: "Finish setting up \(t == .s3 ? "S3" : "Google Drive") in Settings › Uploads.")
            }
        }
        guard !pipeline.isBusy(r.id) else { throw APIError.busy() }
        guard r.hasLocalFile else { throw APIError(.bad_request, "This recording isn't on this Mac.", fix: "Download it first.") }
        return chosen
    }

    /// "Google Drive", "S3 bucket media".
    static func destinationName(_ t: UploadTarget) -> String {
        switch t {
        case .drive: return "Google Drive"
        case .s3: return store.s.s3Bucket.isEmpty ? "S3" : "S3 bucket \(store.s.s3Bucket)"
        case .none: return "nowhere"
        }
    }

    static func download(_ id: String) throws -> RecordingDTO {
        let r = try recording(id)
        guard r.isStreamable else { throw APIError(.bad_request, "No downloadable cloud copy is recorded for this item.", fix: nil) }
        guard !pipeline.isBusy(r.id) else { throw APIError.busy() }
        pipeline.download(r.id)
        return try get(id)
    }

    static func cancelJob(_ id: String) throws -> RecordingDTO {
        let r = try recording(id)
        pipeline.cancel(r.id)
        return try get(id)
    }

    static func reveal(_ id: String) throws -> RecordingDTO {
        let r = try recording(id)
        do { try RecordingActions.reveal(r.id) } catch { throw APIError(.bad_request, error.localizedDescription, fix: nil) }
        return try get(id)
    }

    static func copyLink(_ id: String) throws -> RecordingDTO {
        let r = try recording(id)
        do { try RecordingActions.copyLink(r.id) } catch { throw APIError(.bad_request, error.localizedDescription, fix: "Upload it first.") }
        return try get(id)
    }

    static func delete(_ id: String, cloud: Bool) async throws {
        let r = try recording(id)
        do { try await pipeline.deleteRecording(r.id, alsoCloud: cloud) }
        catch Pipeline.DeleteError.busy { throw APIError.busy("Something is still running for this recording.") }
        catch Pipeline.DeleteError.notFound { throw APIError.notFound }
        catch {
            throw APIError(.internal, error.localizedDescription, fix: "The recording is still in the library. Try again, or delete the cloud copy by hand.")
        }
    }

    static func deleteCloud(_ id: String) async throws -> RecordingDTO {
        let r = try recording(id)
        do { try await pipeline.deleteCloudCopies(r.id) }
        catch let e as Pipeline.CloudDeleteError {
            switch e {
            case .notFound: throw APIError.notFound
            case .busy: throw APIError.busy(e.localizedDescription)
            case .cloudOnly: throw APIError(.bad_request, e.localizedDescription, fix: "Delete the recording, with its cloud copies.")
            case .notUploaded: throw APIError(.bad_request, e.localizedDescription, fix: nil)
            case .failed(let m): throw APIError(.internal, m, fix: "Try again, or delete the cloud copy by hand.")
            }
        }
        return try get(id)
    }

    // MARK: Media

    enum Media: Sendable {
        case file(URL, contentType: String?)
        case redirect(URL)
        case proxy(URL, headers: [String: String])
    }

    static func mediaFile(_ id: String, _ kind: String) throws -> Media {
        let r = try recording(id)
        switch kind {
        case "final":
            guard r.hasFinalFile, let u = r.processedURL else { throw APIError(.not_found, "There's no exported video on this Mac.", fix: nil) }
            return .file(u, contentType: nil)
        case "raw":
            guard r.hasRawFile else { throw APIError(.not_found, "The raw capture isn't on this Mac.", fix: nil) }
            return .file(r.rawURL, contentType: nil)
        case "log":
            guard FileManager.default.fileExists(atPath: r.logURL.path) else { throw APIError(.not_found, "There's no processing log.", fix: nil) }
            return .file(r.logURL, contentType: "text/plain; charset=utf-8")
        default:
            throw APIError(.not_found, "No such file.", fix: nil)
        }
    }

    static func stream(_ id: String) async throws -> Media {
        let r = try recording(id)
        if let u = pipeline.streamURL(for: r) { return .redirect(u) }
        if r.remoteKeys?["drive"] != nil {
            do {
                let s = try await pipeline.driveStream(for: r)
                return .proxy(s.url, headers: s.headers)
            } catch {
                throw APIError(.not_configured, "Google Drive couldn't be reached: \(error.localizedDescription)", fix: "Check the Google Drive connection in Settings › Uploads.")
            }
        }
        throw APIError(.not_found, "This recording has no cloud copy that can be streamed.", fix: nil)
    }

    static func thumb(_ id: String) async throws -> URL {
        let r = try recording(id)
        do { return try await Thumbs.cachedJPEG(for: r) }
        catch { throw APIError(.not_found, "No thumbnail: \(error.localizedDescription)", fix: nil) }
    }
}

/// `ffmpeg -version`, asked once.
actor FFmpegInfo {
    static let shared = FFmpegInfo()
    private var cached: (path: String, version: String)??

    func get() async -> (path: String, version: String)? {
        if let c = cached { return c }
        guard let path = FFmpeg.path else { return nil }   // not cached: it may be installed while the app runs
        let v = await Task.detached { () -> String in
            let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = ["-hide_banner", "-version"]
            let pipe = Pipe(); p.standardOutput = pipe; p.standardError = Pipe()
            guard (try? p.run()) != nil else { return "unknown" }
            let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            let first = String(decoding: d, as: UTF8.self).split(separator: "\n").first ?? ""
            let parts = first.split(separator: " ")
            if parts.count >= 3, parts[0] == "ffmpeg", parts[1] == "version" { return String(parts[2]) }
            return first.isEmpty ? "unknown" : String(first)
        }.value
        cached = .some((path, v))
        return (path, v)
    }
}
