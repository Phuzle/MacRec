import Foundation
import AppKit

/// Runs processing and upload jobs for library items, one at a time per kind.
@MainActor
final class Pipeline: ObservableObject {
    static let shared = Pipeline()
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private let lib = Library.shared
    private let store = SettingsStore.shared

    func isBusy(_ id: UUID) -> Bool { tasks[id] != nil }

    /// Called right after a recording finishes.
    func afterRecording(_ id: UUID) {
        let s = store.s
        guard s.autoProcess || (s.autoUpload && s.hasUploadTarget) else { return }
        run(id) { [self] in
            if s.autoProcess { await doProcess(id) }
            if s.autoUpload, s.hasUploadTarget, lib.get(id)?.status != .failed { await doUpload(id) }
        }
    }

    /// Exports a recording again.
    /// - skipRnnoise: leave out arnndn even when RNNoise is on in Settings ("Retry without RNNoise").
    /// - profile: export with this profile instead of the one in Settings, this time only.
    /// Returns false when a job is already running for it.
    @discardableResult
    func process(_ id: UUID, skipRnnoise: Bool = false, profile: ExportProfile? = nil) -> Bool {
        guard !isBusy(id), lib.get(id) != nil else { return false }
        var st = store.s
        if let profile { st.exportProfile = profile }
        lib.update(id) { $0.status = .processing; $0.progress = 0; $0.error = nil }   // shows at once, before the job starts
        run(id) { [self] in await doProcess(id, settings: st, skipRnnoise: skipRnnoise) }
        return true
    }

    /// Uploads to `destinations`, or to every destination turned on in Settings.
    @discardableResult
    func upload(_ id: UUID, destinations: [UploadTarget]? = nil) -> Bool {
        guard !isBusy(id), lib.get(id) != nil else { return false }
        run(id) { [self] in await doUpload(id, destinations: destinations) }
        return true
    }
    func cancel(_ id: UUID) { tasks[id]?.cancel() }

    /// Brings a cloud-only recording back to this Mac.
    @discardableResult
    func download(_ id: UUID) -> Bool {
        guard !isBusy(id), lib.get(id) != nil else { return false }
        run(id) { [self] in await doDownload(id) }
        return true
    }
    /// Deletes the recording from every cloud destination it was uploaded to (asks first).
    func deleteFromCloud(_ id: UUID) { run(id) { [self] in await doDeleteFromCloud(id) } }

    private func run(_ id: UUID, _ work: @escaping @MainActor () async -> Void) {
        guard tasks[id] == nil else { return }
        tasks[id] = Task { await work(); self.tasks[id] = nil }
    }

    private func doProcess(_ id: UUID, settings: AppSettings? = nil, skipRnnoise: Bool = false) async {
        guard let rec = lib.get(id) else { return }
        lib.update(id) { $0.status = .processing; $0.progress = 0; $0.error = nil }
        try? FileManager.default.removeItem(at: rec.dir.appendingPathComponent("process.log"))   // so "Show log" never shows an older run
        do {
            let st = settings ?? store.s
            var zoomed: URL?
            let cursorURL = rec.dir.appendingPathComponent("cursor.json")
            if st.autoZoom, FileManager.default.fileExists(atPath: cursorURL.path) {
                let out = rec.dir.appendingPathComponent("zoomed.mov")
                if try await AutoZoom.render(raw: rec.rawURL, cursor: cursorURL, out: out, fps: st.fps, zoomLevel: st.zoomLevel,
                                             highlight: st.clickHighlight, burstsOnly: st.zoomOnlyBursts, progress: { p in
                    Task { @MainActor in Library.shared.setProgress(id, p * 0.5) }
                }) { zoomed = out }
            }
            defer { if let z = zoomed { try? FileManager.default.removeItem(at: z) } }
            var aec: (url: URL, note: String)?
            if st.echoCancel {
                let zb = zoomed == nil ? 0.0 : 0.5
                aec = try await Processor.cancelEcho(rec: rec) { p in
                    Task { @MainActor in Library.shared.setProgress(id, zb + p * 0.15) }
                }
            }
            defer { if let a = aec { try? FileManager.default.removeItem(at: a.url) } }
            let base = (zoomed == nil ? 0.0 : 0.5) + (aec == nil ? 0 : 0.15)
            let out = try await Processor.run(rec: rec, settings: st, videoSource: zoomed, micOverride: aec?.url, skipRnnoise: skipRnnoise) { p in
                Task { @MainActor in Library.shared.setProgress(id, base + p * (1 - base)) }
            }
            let echo = aec?.note ?? ((rec.hasSystem && rec.hasMic && st.echoCancel) ? "No speaker echo detected (headphones?) — mic left as is" : nil)
            let notes = [echo, out.rnnoiseSkipped ? Processor.rnnoiseSkippedNote : nil].compactMap { $0 }
            let note = notes.isEmpty ? nil : notes.joined(separator: " · ")
            lib.update(id) { $0.processedFile = out.file; $0.status = .processed; $0.progress = 1; $0.note = note }
            Notifier.post("Recording ready", rec.title)
        } catch {
            lib.update(id) { $0.status = .failed; $0.error = error.localizedDescription }
        }
    }

    private func doUpload(_ id: UUID, destinations: [UploadTarget]? = nil) async {
        guard let rec = lib.get(id) else { return }
        let s = store.s
        let targets = destinations ?? s.targets
        guard !targets.isEmpty else {
            lib.update(id) { $0.error = "Choose an upload destination in Settings" }; return
        }
        lib.update(id) { $0.status = .uploading; $0.progress = 0; $0.error = nil }
        var links: [String: String] = rec.links ?? [:]
        var keys: [String: String] = rec.remoteKeys ?? [:]
        var failures: [String] = []
        for (i, t) in targets.enumerated() {
            let tag = t == .s3 ? "s3" : "drive"
            // Retrying after a partial failure must not upload the destinations that already worked a second time.
            if rec.status != .uploaded, links[tag] != nil, keys[tag] != nil { continue }
            do {
                let up = try makeUploader(t)
                let name = Self.objectName(rec, prefix: t == .s3 ? s.s3Prefix : "")
                let base = Double(i) / Double(targets.count), span = 1 / Double(targets.count)
                let link = try await up.upload(file: rec.bestURL, name: name) { p in
                    Task { @MainActor in Library.shared.setProgress(id, base + p * span) }
                }
                links[tag] = link
                if t == .s3 { keys[tag] = name } else if let id = (up as? DriveClient)?.lastFileID { keys[tag] = id }
            } catch {
                failures.append("\(t == .s3 ? "S3" : "Drive"): \(error.localizedDescription)")
            }
        }
        let preferred = s.linkToCopy == .s3 ? "s3" : "drive"
        let chosen = links[preferred] ?? links.values.first
        let allOK = failures.isEmpty
        lib.update(id) {
            $0.links = links; $0.remoteKeys = keys; $0.shareLink = chosen
            $0.progress = 1
            if allOK { $0.status = .uploaded }
            else {
                $0.status = $0.processedFile != nil ? .processed : .recorded
                $0.error = "Upload failed: " + failures.joined(separator: " · ")
            }
        }
        if let chosen, s.copyLinkOnUpload {
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(chosen, forType: .string)
        }
        if allOK {
            Notifier.post("Uploaded", s.copyLinkOnUpload ? "Link copied to clipboard" : rec.title)
            await cleanUp(id)
        } else if chosen != nil {
            Notifier.post("Partly uploaded", failures.joined(separator: "\n"))
        }
    }

    /// Remote handle per destination: S3 object key / Drive file id. Older uploads (before ids were stored) may lack one.
    private func remote(_ tag: String) throws -> RemoteStorage {
        guard let r = try makeUploader(tag == "s3" ? .s3 : .drive) as? RemoteStorage else { throw UploadError.config("Not supported") }
        return r
    }

    private func doDownload(_ id: UUID) async {
        guard let rec = lib.get(id) else { return }
        guard let (tag, rid) = ["s3", "drive"].compactMap({ t in rec.remoteKeys?[t].map { (t, $0) } }).first else {
            lib.update(id) { $0.error = "No downloadable cloud copy is recorded for this item" }; return
        }
        let file = rec.processedFile ?? "final.mp4"
        let prev = rec.status
        lib.update(id) { $0.status = .downloading; $0.progress = 0; $0.error = nil }
        do {
            try FileManager.default.createDirectory(at: rec.dir, withIntermediateDirectories: true)
            try await remote(tag).download(id: rid, to: rec.dir.appendingPathComponent(file)) { p in
                Task { @MainActor in Library.shared.setProgress(id, p) }
            }
            lib.update(id) { $0.processedFile = file; $0.localDeleted = nil; $0.status = .uploaded; $0.progress = 1 }
            Notifier.post("Downloaded", rec.title)
        } catch {
            lib.update(id) { $0.status = prev; $0.error = "Download failed: \(error.localizedDescription)" }
        }
    }

    /// Trash button: one prompt, with a checkbox to remove the cloud copies too (ticked when this Mac has no copy).
    func deleteRecording(_ id: UUID) {
        guard let rec = lib.get(id) else { return }
        let cloud = !(rec.links ?? [:]).isEmpty
        let cloudOnly = rec.localDeleted == true
        let a = NSAlert()
        a.messageText = cloudOnly ? "Delete “\(rec.title)” from the cloud?" : "Move “\(rec.title)” to the Trash?"
        a.informativeText = cloudOnly ? "No copy exists on this Mac, so it will be gone for good." : "The recording and its files go to the Trash."
        a.alertStyle = .warning
        a.addButton(withTitle: cloudOnly ? "Delete" : "Move to Trash"); a.addButton(withTitle: "Cancel")
        a.buttons[0].hasDestructiveAction = true
        if cloud && !cloudOnly {
            a.showsSuppressionButton = true
            a.suppressionButton?.title = "Also delete the uploaded copies (links stop working)"
        }
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let alsoCloud = cloud && (cloudOnly || a.suppressionButton?.state == .on)
        if alsoCloud { run(id) { [self] in await doDeleteFromCloud(id, confirmed: true); if lib.get(id)?.links == nil || lib.get(id)?.links?.isEmpty == true { lib.delete(id) } } }
        else { lib.delete(id) }
    }

    enum DeleteError: LocalizedError {
        case notFound, busy, cloud(String)
        var errorDescription: String? {
            switch self {
            case .notFound: return "There's no such recording."
            case .busy: return "Something is still running for this recording."
            case .cloud(let m): return m
            }
        }
    }

    /// Deletes without asking (the web UI asks). The local files go to the Trash.
    /// - alsoCloud: also delete the uploaded copies first. If any of those fails, the recording stays in the
    ///   library with the error, and this throws.
    /// Without `alsoCloud` the cloud copies are left alone, even for a cloud-only recording.
    func deleteRecording(_ id: UUID, alsoCloud: Bool) async throws {
        guard let rec = lib.get(id) else { throw DeleteError.notFound }
        guard !isBusy(id) else { throw DeleteError.busy }
        if alsoCloud, !(rec.links ?? [:]).isEmpty {
            let t = Task { await doDeleteFromCloud(id, confirmed: true) }
            tasks[id] = t
            await t.value
            tasks[id] = nil
            if let left = lib.get(id), !(left.links ?? [:]).isEmpty {
                throw DeleteError.cloud(left.error ?? "Some cloud copies couldn't be deleted.")
            }
        }
        if lib.get(id) != nil { lib.delete(id) }
    }

    enum CloudDeleteError: LocalizedError {
        case notFound, busy, cloudOnly, notUploaded, failed(String)
        var errorDescription: String? {
            switch self {
            case .notFound: return "There's no such recording."
            case .busy: return "Something is still running for this recording."
            case .cloudOnly: return "This recording is only in the cloud, so deleting the cloud copies would delete it. Delete the recording instead."
            case .notUploaded: return "This recording has no uploaded copies."
            case .failed(let m): return m
            }
        }
    }

    /// Deletes the uploaded copies without asking (the web UI asks) and keeps the files on this Mac.
    /// Copies that fail to delete stay in `links`, with `error` set, and this throws.
    func deleteCloudCopies(_ id: UUID) async throws {
        guard let rec = lib.get(id) else { throw CloudDeleteError.notFound }
        guard !isBusy(id) else { throw CloudDeleteError.busy }
        guard !(rec.links ?? [:]).isEmpty else { throw CloudDeleteError.notUploaded }
        guard !rec.isCloudOnly else { throw CloudDeleteError.cloudOnly }
        let t = Task { await doDeleteFromCloud(id, confirmed: true) }
        tasks[id] = t
        await t.value
        tasks[id] = nil
        if let left = lib.get(id), !(left.links ?? [:]).isEmpty {
            throw CloudDeleteError.failed(left.error ?? "Some cloud copies couldn't be deleted.")
        }
    }

    private func doDeleteFromCloud(_ id: UUID, confirmed: Bool = false) async {
        guard let rec = lib.get(id), let links = rec.links, !links.isEmpty else { return }
        let names = links.keys.sorted().map { $0 == "s3" ? "S3" : "Google Drive" }.joined(separator: " and ")
        let cloudOnly = rec.localDeleted == true
        guard confirmed || confirmDeletion("Delete “\(rec.title)” from \(names)?",
                              cloudOnly ? "No copy exists on this Mac, so the recording will be gone for good." : "The copy on this Mac is not touched. Shared links will stop working.",
                              force: true) else { return }
        var left = links, failures: [String] = []
        for tag in links.keys.sorted() {
            guard let rid = rec.remoteKeys?[tag] else {
                failures.append("\(tag == "s3" ? "S3" : "Drive"): no stored id (uploaded by an older version); delete it by hand"); continue
            }
            do { try await remote(tag).delete(id: rid); left[tag] = nil }
            catch { failures.append("\(tag == "s3" ? "S3" : "Drive"): \(error.localizedDescription)") }
        }
        if cloudOnly && left.isEmpty { lib.delete(id); return }
        lib.update(id) {
            $0.links = left.isEmpty ? nil : left
            $0.remoteKeys = $0.remoteKeys?.filter { left[$0.key] != nil }
            if left.isEmpty { $0.shareLink = nil; if $0.status == .uploaded { $0.status = $0.processedFile != nil ? .processed : .recorded } }
            else if let l = $0.shareLink, !left.values.contains(l) { $0.shareLink = left.values.first }
            $0.error = failures.isEmpty ? nil : "Cloud delete failed: " + failures.joined(separator: " · ")
        }
    }

    /// Applies the "after upload" choice. Only runs when every selected destination succeeded.
    private func cleanUp(_ id: UUID) async {
        guard let rec = lib.get(id) else { return }
        let mode = store.s.afterUploadMode
        let fm = FileManager.default
        switch mode {
        case .keep: return
        case .deleteRaw:
            guard rec.processedURL != nil, fm.fileExists(atPath: rec.processedURL!.path), fm.fileExists(atPath: rec.rawURL.path) else { return }
            guard confirmDeletion("Delete the raw capture of “\(rec.title)”?",
                                  "The exported video stays on this Mac. The original, unprocessed recording can't be restored.") else { return }
            try? fm.removeItem(at: rec.rawURL)
        case .deleteLocal:
            guard rec.links?.isEmpty == false else { return }
            guard confirmDeletion("Delete the local copy of “\(rec.title)”?",
                                  "It stays in the cloud and plays from there in the Library. This can't be undone on this Mac.") else { return }
            if let p = rec.processedURL { try? fm.removeItem(at: p) }
            try? fm.removeItem(at: rec.rawURL)
            lib.update(id) { $0.localDeleted = true }
        }
    }

    /// Dev self-test only: answer "Delete" to every confirmation.
    var autoConfirmForTests = false

    private func confirmDeletion(_ title: String, _ detail: String, force: Bool = false) -> Bool {
        if autoConfirmForTests { return true }
        guard force || store.s.askBeforeDelete else { return true }
        let a = NSAlert()
        a.messageText = title; a.informativeText = detail; a.alertStyle = .warning
        a.addButton(withTitle: force ? "Cancel" : "Keep files"); a.addButton(withTitle: "Delete")
        a.buttons[1].hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal() == .alertSecondButtonReturn
    }

    // MARK: Connections (Settings › Uploads)

    /// "Test" button for S3: lists the bucket with the saved settings.
    func testS3() async -> (ok: Bool, message: String) {
        do {
            guard let c = try makeUploader(.s3) as? S3Client else { return (false, "S3 isn't set up") }
            try await c.test()
            return (true, "Connected to \(store.s.s3Bucket.isEmpty ? "S3" : store.s.s3Bucket)")
        } catch { return (false, error.localizedDescription) }
    }

    /// "Test" button for Google Drive: refreshes the sign-in and reads the account.
    func testDrive() async -> (ok: Bool, message: String) {
        do {
            guard let d = try makeUploader(.drive) as? DriveClient else { return (false, "Google Drive isn't set up") }
            let who = try await d.test()
            return (true, who.map { "Connected as \($0)" } ?? "Connected")
        } catch { return (false, error.localizedDescription) }
    }

    private(set) var driveConnecting = false

    /// Google sign-in in the browser (loopback OAuth). Stores the refresh token in the Keychain.
    func connectDrive() async throws {
        let s = store.s
        guard !s.driveClientID.isEmpty else { throw UploadError.config("Enter the OAuth client ID first") }
        guard !driveConnecting else { throw UploadError.config("Google sign-in is already open in your browser") }
        driveConnecting = true
        defer { driveConnecting = false }
        let rt = try await DriveClient.authorize(clientID: s.driveClientID, clientSecret: store.secrets.driveClientSecret)
        store.secrets.driveRefreshToken = rt
    }

    /// Forgets the Google sign-in. Files already uploaded stay in Drive.
    func disconnectDrive() { store.secrets.driveRefreshToken = "" }

    func makeUploader(_ target: UploadTarget) throws -> Uploader {
        let s = store.s, sec = store.secrets
        switch target {
        case .none: throw UploadError.config("Choose an upload destination in Settings")
        case .s3:
            guard !s.s3AccessKey.isEmpty, !sec.s3Secret.isEmpty else { throw UploadError.config("S3 credentials missing") }
            return S3Client(cfg: s3Config())
        case .drive:
            guard !s.driveClientID.isEmpty, !sec.driveRefreshToken.isEmpty else { throw UploadError.config("Sign in to Google Drive in Settings") }
            return DriveClient(clientID: s.driveClientID, clientSecret: sec.driveClientSecret, refreshToken: sec.driveRefreshToken,
                               folderID: s.driveFolderID, shareAnyone: s.driveShareAnyone) { _ in }
        }
    }

    func s3Config() -> S3Config {
        let s = store.s, sec = store.secrets
        return S3Config(endpoint: s.s3Endpoint.trimmingCharacters(in: .whitespaces), region: s.s3Region, bucket: s.s3Bucket,
                        accessKey: s.s3AccessKey, secret: sec.s3Secret, pathStyle: s.s3PathStyle || !s.s3Endpoint.isEmpty,
                        publicBase: s.s3PublicBase, presignHours: s.s3PresignHours)
    }

    /// A playable URL for a recording that lives in S3 (fresh signature each time). Drive items have no direct stream URL.
    func streamURL(for rec: Recording) -> URL? {
        guard let key = rec.remoteKeys?["s3"] else { return nil }
        let cfg = s3Config()
        if !cfg.publicBase.isEmpty {
            let path = key.split(separator: "/").map { S3Client.enc(String($0)) }.joined(separator: "/")
            return URL(string: cfg.publicBase.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + path)
        }
        return try? S3Client(cfg: cfg).presignedGET(key: key, expires: 3600)
    }

    /// Drive has no public stream URL, so hand the player a short-lived bearer token instead.
    func driveStream(for rec: Recording) async throws -> StreamItem {
        guard let id = rec.remoteKeys?["drive"], let d = try makeUploader(.drive) as? DriveClient else { throw UploadError.config("No Drive copy recorded for this item") }
        let t = try await d.streamTarget(id: id)
        return StreamItem(url: t.url, headers: t.headers)
    }

    static func objectName(_ r: Recording, prefix: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy/MM"
        let slug = r.title.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.map(String.init).joined()
            .replacingOccurrences(of: "--", with: "-").trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let short = r.id.uuidString.prefix(8).lowercased()
        let ext = r.bestURL.pathExtension
        return "\(prefix)\(f.string(from: r.createdAt))/\(slug)-\(short).\(ext)"
    }
}
