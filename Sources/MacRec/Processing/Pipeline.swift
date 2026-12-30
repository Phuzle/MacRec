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
    /// - skipExport: the recording was stopped for disk space and the export wouldn't fit: leave it, and the
    ///   transcript (its wav files), for later. The upload still runs: it needs no local space.
    func afterRecording(_ id: UUID, skipExport: Bool = false) {
        var s = store.s
        if skipExport { s.autoProcess = false; s.transcribe = false }
        // An agent's recording is uploaded only when the person at the Mac allows that upload (AgentTools.upload).
        if lib.get(id)?.startedBy != nil { s.autoUpload = false }
        // A recording with no audio to transcribe is skipped quietly, not marked as failed.
        let hasAudio = lib.get(id).map { !Transcriber.tracks(hasSystem: $0.hasSystem, hasMic: $0.hasMic, which: s.transcribeTracks).isEmpty } ?? false
        let transcribe = s.transcribe && Transcriber.availability == .available && hasAudio
        // Live captions: the transcript made now replaces them; without one, they become the transcript.
        if let r = lib.get(id), TranscriptStore.handOver(r, transcribeAfter: transcribe) == .promote { promoteLive(r) }
        guard s.autoProcess || (s.autoUpload && s.hasUploadTarget) || transcribe else { return }
        if transcribe { lib.update(id) { $0.transcript = TranscriptInfo(status: .queued, engine: "apple") } }
        run(id) { [self] in
            if s.autoProcess { await doProcess(id) }
            // Before the upload, so the uploaded export carries the subtitles and the captions go up with it.
            if transcribe {
                // Cancelled during the export: no transcript is made, but the live captions, if any, are kept.
                if Task.isCancelled { transcriptNotMade(id, "Cancelled", cancelled: true) } else { await doTranscribe(id) }
            }
            // Cancel stops the whole chain: no upload after a cancelled export or transcript.
            if s.autoUpload, s.hasUploadTarget, !Task.isCancelled, lib.get(id)?.status != .failed { await doUpload(id, automatic: true) }
        }
    }

    /// The live captions become the recording's transcript. The export, if one runs next, embeds them as it would
    /// any transcript; with none, the caption files follow the raw capture.
    private func promoteLive(_ r: Recording) {
        do {
            guard let t = try TranscriptStore.promoteLive(r) else { return }
            lib.update(r.id) {
                $0.transcript = TranscriptInfo(status: .done, progress: 1, languages: t.languages, segmentCount: t.segments.count, engine: t.engine)
            }
            if let r = lib.get(r.id) { TranscriptStore.writeSubtitleFiles(r) }
        } catch {
            NSLog("MacRec: couldn't keep the live captions as the transcript: \(error.localizedDescription)")
        }
    }

    /// Transcribes a recording (again), in `language` (BCP-47) or the one in Settings. Returns false when a job is
    /// already running for it.
    @discardableResult
    func transcribe(_ id: UUID, language: String? = nil, tracks: TranscribeTracks? = nil) -> Bool {
        guard !isBusy(id), lib.get(id) != nil else { return false }
        lib.update(id) { $0.transcript = TranscriptInfo(status: .queued, engine: "apple") }
        run(id) { [self] in await doTranscribe(id, language: language, tracks: tracks) }
        return true
    }

    /// After the transcript was edited: rewrites the caption files and the subtitles in the export, quietly.
    func transcriptChanged(_ id: UUID) {
        guard let rec = lib.get(id) else { return }
        TranscriptStore.writeSubtitleFiles(rec)
        guard !isBusy(id), rec.hasFinalFile else { return }
        run(id) { [self] in
            guard let r = lib.get(id) else { return }
            do { try await TranscriptStore.embed(r) } catch { lib.update(id) { $0.transcript?.error = error.localizedDescription } }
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
            let zooms = st.autoZoom && FileManager.default.fileExists(atPath: cursorURL.path)
            // Each step before the final export takes a share of the progress bar, the export the rest.
            var progressAt = 0.0
            func step(_ w: Double) -> @Sendable (Double) -> Void {
                let b = progressAt
                progressAt += w
                return { p in Task { @MainActor in Library.shared.setProgress(id, b + p * w) } }
            }
            var aec: (url: URL, note: String)?
            if st.echoCancel {
                aec = try await Processor.cancelEcho(rec: rec, progress: step(0.15))
                if aec == nil { progressAt = 0 }   // nothing to cancel: it took no time
            }
            defer { if let a = aec { try? FileManager.default.removeItem(at: a.url) } }
            // Export while recording: the video is mostly encoded already. Encode the rest and join it; on any
            // trouble, the full export below. With cuts (silences or a trim), only when enough of it can be copied.
            var liveVideo: URL?
            var speech: Processor.Speech?
            var liveLog = ""   // added to process.log after the export
            if let m = LivePieces.load(rec.dir) {
                if let why = LivePieces.unusable(m, rec: rec, s: st, zooms: zooms) {
                    liveLog = "--- not using the video exported while recording: \(why) ---\n"
                } else {
                    let sp = await Processor.speech(rec: rec, settings: st, micOverride: aec?.url, log: rec.logURL)
                    speech = sp
                    let range = Processor.trimRange(duration: rec.duration, trimStart: rec.trimStart, trimEnd: rec.trimEnd)
                    let keep = sp.segments ?? (range.start > 0 || range.end < rec.duration ? [range] : nil)
                    if let keep, let why = SmartCut.whyNot(keep, fps: st.fps, frames: LivePieces.frames(0, rec.duration, fps: st.fps)) {
                        liveLog = "--- not using the video exported while recording: \(why) ---\n"
                    } else {
                        do {
                            let t0 = Date()
                            liveVideo = try await LivePieces.finish(rec: rec, manifest: m, s: st, progress: step(0.35))
                            liveLog = String(format: "--- video exported while recording: %.0f s of %.0f s were done; the rest took %.1f s ---\n",
                                             m.doneUntil, rec.duration, Date().timeIntervalSince(t0))
                        } catch {
                            liveLog = "--- the video exported while recording couldn't be finished (\(error.localizedDescription)); exporting it all ---\n"
                        }
                    }
                }
            }
            if liveVideo == nil, zooms {
                let out = rec.dir.appendingPathComponent("zoomed.mov")
                if try await AutoZoom.render(raw: rec.rawURL, cursor: cursorURL, out: out, fps: st.fps, zoomLevel: st.zoomLevel,
                                             highlight: st.clickHighlight, burstsOnly: st.zoomOnlyBursts, progress: step(0.45)) { zoomed = out }
            }
            defer { if let z = zoomed { try? FileManager.default.removeItem(at: z) } }
            let base = progressAt
            let out = try await Processor.run(rec: rec, settings: st, videoSource: liveVideo ?? zoomed, micOverride: aec?.url,
                                              skipRnnoise: skipRnnoise, copyVideo: liveVideo != nil, speech: speech) { p in
                Task { @MainActor in Library.shared.setProgress(id, base + p * (1 - base)) }
            }
            if !liveLog.isEmpty { Processor.appendLog("\n" + liveLog, to: rec.logURL) }
            let echo = aec?.note ?? ((rec.hasSystem && rec.hasMic && st.echoCancel) ? "No speaker echo detected (headphones?) — mic left as is" : nil)
            let notes = [echo, out.rnnoiseSkipped ? Processor.rnnoiseSkippedNote : nil].compactMap { $0 }
            let note = notes.isEmpty ? nil : notes.joined(separator: " · ")
            lib.update(id) { $0.processedFile = out.file; $0.exportSegments = out.kept; $0.status = .processed; $0.progress = 1; $0.note = note }
            LivePieces.remove(rec.dir)   // used, or not usable for any later export
            // A transcript made earlier: its captions move with the new export.
            if let r = lib.get(id), r.transcript?.status == .done {
                TranscriptStore.writeSubtitleFiles(r)
                do { try await TranscriptStore.embed(r) } catch { lib.update(id) { $0.transcript?.error = error.localizedDescription } }
            }
            Notifier.post("Recording ready", rec.title)
        } catch {
            lib.update(id) { $0.status = .failed; $0.error = error.localizedDescription }
        }
    }

    private func doTranscribe(_ id: UUID, language: String? = nil, tracks: TranscribeTracks? = nil) async {
        guard let rec = lib.get(id) else { return }
        let s = store.s
        func fail(_ m: String) { transcriptNotMade(id, m) }
        if let why = Transcriber.availability.reason { return fail(why) }
        guard rec.hasRawFile else { return fail("The raw capture isn't on this Mac, so it can't be transcribed.") }
        let chosen = Transcriber.tracks(hasSystem: rec.hasSystem, hasMic: rec.hasMic, which: tracks ?? s.transcribeTracks)
        guard !chosen.isEmpty else { return fail("This recording has no \((tracks ?? s.transcribeTracks) == .system ? "system audio" : "microphone audio") to transcribe.") }
        lib.update(id) { $0.transcript = TranscriptInfo(status: .transcribing, engine: "apple") }
        do {
            let want = language ?? s.transcribeLanguage
            guard let lang = await Transcriber.resolveLanguage(want) else { throw Transcriber.Failure.unsupportedLanguage(want ?? Locale.current.identifier) }
            try await Transcriber.installModel(language: lang) { p in
                Task { @MainActor in Library.shared.setTranscriptProgress(id, p, status: p < 1 ? .downloading : .transcribing) }
            }
            lib.update(id) { $0.transcript?.status = .transcribing; $0.transcript?.progress = 0 }
            let t = try await Transcriber.transcribe(raw: rec.rawURL, tracks: chosen, language: lang, workDir: rec.dir) { p in
                Task { @MainActor in Library.shared.setTranscriptProgress(id, p, status: .transcribing) }
            }
            try TranscriptStore.save(t, for: rec)
            TranscriptStore.finalSaved(rec)
            lib.update(id) {
                $0.transcript = TranscriptInfo(status: .done, progress: 1, languages: t.languages, segmentCount: t.segments.count, engine: t.engine)
            }
            if let r = lib.get(id) {
                TranscriptStore.writeSubtitleFiles(r)
                do { try await TranscriptStore.embed(r) } catch { lib.update(id) { $0.transcript?.error = error.localizedDescription } }
            }
        } catch is CancellationError {
            transcriptNotMade(id, "Cancelled", cancelled: true)
        } catch {
            fail(error.localizedDescription)
        }
    }

    /// No transcript was made (`m` says why). A transcript made before stays in use: its captions are still right, so
    /// it keeps "done" and the error says what went wrong this time. Without one, the live captions are better than
    /// nothing: they're kept, with the reason. Otherwise the transcript failed.
    private func transcriptNotMade(_ id: UUID, _ m: String, cancelled: Bool = false) {
        guard let r = lib.get(id) else { return }
        switch TranscriptStore.fallback(r) {
        case .earlier(let old):
            lib.update(id) {
                $0.transcript = TranscriptInfo(status: .done, progress: 1,
                                               error: cancelled ? "Transcribing again was cancelled" : "Transcribing again didn't work: \(m)",
                                               languages: old.languages, segmentCount: old.segments.count, engine: old.engine)
            }
        case .live(let live):
            lib.update(id) {
                $0.transcript = TranscriptInfo(status: .done, progress: 1,
                                               error: cancelled ? "Kept the live captions: the transcript was cancelled"
                                                                : "Kept the live captions: transcribing the recording didn't work: \(m)",
                                               languages: live.languages, segmentCount: live.segments.count, engine: live.engine)
            }
            if let r = lib.get(id) { TranscriptStore.writeSubtitleFiles(r) }
        case .none:
            lib.update(id) { $0.transcript = TranscriptInfo(status: .failed, error: m, engine: "apple") }
        }
    }

    /// - automatic: right after a recording; a full Google Drive is then also a notification.
    private func doUpload(_ id: UUID, destinations: [UploadTarget]? = nil, automatic: Bool = false) async {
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
        var sidecars = rec.sidecars ?? []
        for (i, t) in targets.enumerated() {
            let tag = t == .s3 ? "s3" : "drive"
            // Retrying after a partial failure must not upload the destinations that already worked a second time.
            if rec.status != .uploaded, links[tag] != nil, keys[tag] != nil { continue }
            do {
                let up = try makeUploader(t)
                // Drive has a quota: don't start an upload that can't fit.
                if let d = up as? DriveClient {
                    let need = ([rec.bestURL] + Self.captionFiles(rec)).reduce(Int64(0)) { $0 + Cleanup.size($1) }
                    try await d.ensureRoom(need: need)
                }
                let name = Self.objectName(rec, prefix: t == .s3 ? s.s3Prefix : "")
                let base = Double(i) / Double(targets.count), span = 1 / Double(targets.count)
                let link = try await up.upload(file: rec.bestURL, name: name) { p in
                    Task { @MainActor in Library.shared.setProgress(id, base + p * span) }
                }
                links[tag] = link
                if t == .s3 { keys[tag] = name } else if let id = (up as? DriveClient)?.lastFileID { keys[tag] = id }
                let old = sidecars.filter { $0.tag == tag }
                sidecars.removeAll { $0.tag == tag }
                for file in Self.captionFiles(rec) {
                    let side = (name as NSString).deletingPathExtension + "." + file.lastPathComponent.replacingOccurrences(of: "transcript.", with: "")
                    if let l = try? await up.upload(file: file, name: side, progress: { _ in }) {
                        let key = t == .s3 ? side : (up as? DriveClient)?.lastFileID
                        sidecars.append(Sidecar(tag: tag, file: file.lastPathComponent, link: l, key: key))
                    }
                }
                // Drive makes a new file each time (S3 overwrites the same key): remove the ones this upload replaced.
                let kept = Set(sidecars.compactMap(\.key))
                for o in old { if let k = o.key, !kept.contains(k) { try? await (up as? RemoteStorage)?.delete(id: k) } }
            } catch {
                failures.append("\(t == .s3 ? "S3" : "Drive"): \(error.localizedDescription)")
                if automatic, case UploadError.driveFull = error {
                    Notifier.post("Google Drive is full", "“\(rec.title)” wasn't uploaded to Drive. \(error.localizedDescription) It's still on this Mac.", always: true)
                }
            }
        }
        let preferred = s.linkToCopy == .s3 ? "s3" : "drive"
        let chosen = links[preferred] ?? links.values.first
        let allOK = failures.isEmpty
        lib.update(id) {
            $0.links = links; $0.remoteKeys = keys; $0.shareLink = chosen; $0.sidecars = sidecars.isEmpty ? nil : sidecars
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
    /// - only: just this destination ("drive", for Free up space); nil: every one.
    func deleteCloudCopies(_ id: UUID, only: String? = nil) async throws {
        guard let rec = lib.get(id) else { throw CloudDeleteError.notFound }
        guard !isBusy(id) else { throw CloudDeleteError.busy }
        guard !(rec.links ?? [:]).isEmpty, only.map({ rec.links?[$0] != nil }) ?? true else { throw CloudDeleteError.notUploaded }
        guard !rec.isCloudOnly else { throw CloudDeleteError.cloudOnly }
        let t = Task { await doDeleteFromCloud(id, confirmed: true, only: only) }
        tasks[id] = t
        await t.value
        tasks[id] = nil
        if let left = lib.get(id), let l = left.links, only.map({ l[$0] != nil }) ?? !l.isEmpty {
            throw CloudDeleteError.failed(left.error ?? "Some cloud copies couldn't be deleted.")
        }
    }

    private func doDeleteFromCloud(_ id: UUID, confirmed: Bool = false, only: String? = nil) async {
        guard let rec = lib.get(id), let all = rec.links, !all.isEmpty else { return }
        let links = only.map { tag in all.filter { $0.key == tag } } ?? all
        guard !links.isEmpty else { return }
        let names = links.keys.sorted().map { $0 == "s3" ? "S3" : "Google Drive" }.joined(separator: " and ")
        let cloudOnly = rec.localDeleted == true
        guard confirmed || confirmDeletion("Delete “\(rec.title)” from \(names)?",
                              cloudOnly ? "No copy exists on this Mac, so the recording will be gone for good." : "The copy on this Mac is not touched. Shared links will stop working.",
                              force: true) else { return }
        var left = all, failures: [String] = []
        for tag in links.keys.sorted() {
            guard let rid = rec.remoteKeys?[tag] else {
                failures.append("\(tag == "s3" ? "S3" : "Drive"): no stored id (uploaded by an older version); delete it by hand"); continue
            }
            do { try await remote(tag).delete(id: rid); left[tag] = nil }
            catch { failures.append("\(tag == "s3" ? "S3" : "Drive"): \(error.localizedDescription)") }
            if left[tag] == nil {
                for sc in rec.sidecars ?? [] where sc.tag == tag { if let k = sc.key { try? await remote(tag).delete(id: k) } }
            }
        }
        if cloudOnly && left.isEmpty { lib.delete(id); return }
        lib.update(id) {
            $0.links = left.isEmpty ? nil : left
            $0.remoteKeys = $0.remoteKeys?.filter { left[$0.key] != nil }
            $0.sidecars = $0.sidecars?.filter { left[$0.tag] != nil }
            if $0.sidecars?.isEmpty == true { $0.sidecars = nil }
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
        try store.updateSecrets { $0.driveRefreshToken = rt }   // a refused Keychain write fails the sign-in
    }

    /// Forgets the Google sign-in. Files already uploaded stay in Drive.
    func disconnectDrive() throws { try store.updateSecrets { $0.driveRefreshToken = "" } }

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

    /// Drive has no public stream URL: the server proxies it with a short-lived bearer token.
    func driveStream(for rec: Recording) async throws -> (url: URL, headers: [String: String]) {
        guard let id = rec.remoteKeys?["drive"] else { throw UploadError.config("No Drive copy recorded for this item") }
        return try await streamingDriveClient().streamTarget(id: id)
    }

    /// One Drive client for streaming while the sign-in stays the same, so its access token is reused: a seek is a
    /// new Range request, and each used to refresh the token with Google first.
    private var driveStreamClient: (key: String, client: DriveClient)?
    private func streamingDriveClient() throws -> DriveClient {
        let s = store.s, sec = store.secrets
        let key = [s.driveClientID, sec.driveClientSecret, sec.driveRefreshToken].joined(separator: "\u{0}")
        if let c = driveStreamClient, c.key == key { return c.client }
        guard let d = try makeUploader(.drive) as? DriveClient else { throw UploadError.config("Sign in to Google Drive in Settings") }
        driveStreamClient = (key, d)
        return d
    }

    /// The caption files that go up next to the video.
    static func captionFiles(_ r: Recording) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: r.dir.path)) ?? []
        return names.filter { $0.hasPrefix("transcript.") && ($0.hasSuffix(".vtt") || $0.hasSuffix(".srt")) }.sorted()
            .map { r.dir.appendingPathComponent($0) }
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
