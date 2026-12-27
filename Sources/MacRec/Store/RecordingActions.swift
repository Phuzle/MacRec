import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// What a recording knows about its files on this Mac. Used by the API and the menu bar menu.
extension Recording {
    var hasFinalFile: Bool { processedURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
    var hasRawFile: Bool { FileManager.default.fileExists(atPath: rawURL.path) }
    var hasLocalFile: Bool { hasFinalFile || hasRawFile }
    var isCloudOnly: Bool { localDeleted == true || (!hasLocalFile && !(links ?? [:]).isEmpty) }
    var isBusy: Bool { status == .processing || status == .uploading || status == .downloading }
    var logURL: URL { dir.appendingPathComponent("process.log") }
    var thumbURL: URL { dir.appendingPathComponent("thumb.jpg") }
    /// Can be played from the cloud: an S3 object key or a Drive file id is recorded.
    var isStreamable: Bool { remoteKeys?["s3"] != nil || remoteKeys?["drive"] != nil }
}

extension Library {
    func setStarred(_ id: UUID, _ on: Bool) { update(id) { $0.starred = on ? true : nil } }

    /// Trim against the full-length raw capture; nil clears it. Near-zero start and near-full end count as no trim.
    func setTrim(_ id: UUID, start: Double?, end: Double?) {
        update(id) { r in
            r.trimStart = start.flatMap { $0 > 0.05 ? $0 : nil }
            r.trimEnd = end.flatMap { $0 < r.duration - 0.05 ? $0 : nil }
        }
    }
}

@MainActor
enum RecordingActions {
    struct Failure: LocalizedError { let errorDescription: String?; init(_ m: String) { errorDescription = m } }

    /// Copies the share link to the clipboard and returns it.
    @discardableResult
    static func copyLink(_ id: UUID) throws -> String {
        guard let rec = Library.shared.get(id) else { throw Failure("There's no such recording.") }
        guard let link = rec.shareLink else { throw Failure("This recording hasn't been uploaded, so there's no link yet.") }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
        return link
    }

    /// Shows the best local file in Finder.
    static func reveal(_ id: UUID) throws {
        guard let rec = Library.shared.get(id) else { throw Failure("There's no such recording.") }
        guard rec.hasLocalFile else { throw Failure("This recording isn't on this Mac.") }
        NSWorkspace.shared.activateFileViewerSelecting([rec.bestURL])
    }

    /// The extra live-cleaned mic track in raw.mov ("Live-clean mic" in Settings), if it has one: its audio track index.
    /// Moved from the old SwiftUI library window. The web UI has no button for it yet.
    static func liveMicTrack(_ rec: Recording) async -> Int? {
        let expected = (rec.hasSystem ? 1 : 0) + (rec.hasMic ? 1 : 0)
        guard rec.hasMic, let tracks = try? await AVURLAsset(url: rec.rawURL).loadTracks(withMediaType: .audio),
              tracks.count > expected else { return nil }
        return tracks.count - 1
    }

    /// Writes the live-cleaned mic track to mic-live-cleaned.m4a next to the recording and returns its URL.
    static func exportLiveMic(_ rec: Recording, track: Int) async throws -> URL {
        guard let ff = FFmpeg.path else { throw Failure("ffmpeg isn't installed. Install it with: brew install ffmpeg") }
        let src = rec.rawURL, dst = rec.dir.appendingPathComponent("mic-live-cleaned.m4a")
        let status: Int32 = try await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ff)
            p.arguments = ["-y", "-hide_banner", "-loglevel", "error", "-i", src.path, "-map", "0:a:\(track)", "-c:a", "aac", "-b:a", "192k", dst.path]
            try p.run(); p.waitUntilExit()
            return p.terminationStatus
        }.value
        guard status == 0 else { throw Failure("Couldn't extract the live-cleaned mic track.") }
        return dst
    }
}

/// The recordings and support folders: choosing and showing them (`/api/folders/...`).
@MainActor
enum FolderActions {
    /// The native folder picker, in front of other apps. Returns the chosen path (already saved as the
    /// recordings folder), or nil if cancelled. Throws if the folder can't be used.
    static func chooseRecordings() async throws -> String? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.allowsMultipleSelection = false
        p.prompt = "Use this folder"; p.message = "Choose where MacRec saves new recordings."
        p.directoryURL = Paths.recordings
        p.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        let response = await withCheckedContinuation { (c: CheckedContinuation<NSApplication.ModalResponse, Never>) in
            p.begin { c.resume(returning: $0) }
            p.makeKeyAndOrderFront(nil)
        }
        guard response == .OK, let u = p.url else { return nil }
        try Paths.setRecordings(u.path)
        return Paths.recordings.path
    }

    static func reveal(_ folder: URL) { NSWorkspace.shared.open(folder) }
}

extension Thumbs {
    /// A JPEG still for the web UI, made once and kept as `thumb.jpg` in the recording's folder
    /// (made again when the video is newer than it, after a re-export).
    static func cachedJPEG(for rec: Recording) async throws -> URL {
        let out = rec.thumbURL
        let fm = FileManager.default
        let src = rec.hasLocalFile ? rec.bestURL : nil
        if fm.fileExists(atPath: out.path) {
            guard let src else { return out }
            let t = (try? fm.attributesOfItem(atPath: out.path)[.modificationDate] as? Date) ?? .distantPast
            let v = (try? fm.attributesOfItem(atPath: src.path)[.modificationDate] as? Date) ?? .distantPast
            if t >= v { return out }
        }
        guard let src else { throw RecordingActions.Failure("No local video to make a thumbnail from.") }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: src))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 640, height: 400)
        let at = CMTime(seconds: min(1, max(rec.duration / 2, 0)), preferredTimescale: 600)
        let cg = try await gen.image(at: at).image
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw RecordingActions.Failure("Couldn't write the thumbnail.")
        }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw RecordingActions.Failure("Couldn't write the thumbnail.") }
        return out
    }
}
