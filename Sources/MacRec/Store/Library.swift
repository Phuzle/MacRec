import Foundation
import AVFoundation
import AppKit

enum RecStatus: String, Codable {
    case recorded, processing, processed, uploading, uploaded, failed, downloading
    var label: String {
        switch self {
        case .recorded: return "Recorded"
        case .processing: return "Processing…"
        case .processed: return "Ready"
        case .uploading: return "Uploading…"
        case .uploaded: return "Uploaded"
        case .failed: return "Failed"
        case .downloading: return "Downloading…"
        }
    }
}

struct Recording: Codable, Identifiable, Equatable {
    var id = UUID()
    var createdAt = Date()
    var title: String
    var folder: String                 // folder name inside Paths.recordings
    var rawFile: String                // original capture
    var processedFile: String?
    var duration: Double = 0
    var status: RecStatus = .recorded
    var progress: Double = 0           // 0...1 for processing/upload
    var shareLink: String?             // the link that gets copied
    var links: [String: String]?       // every destination: "drive" / "s3" → link
    var remoteKeys: [String: String]?  // object names, so links can be re-signed for streaming
    var starred: Bool?                 // pinned to the Starred filter
    var localDeleted: Bool?            // local files removed after upload (cloud-only)
    var error: String?
    var trimStart: Double?
    var trimEnd: Double?
    var note: String?                  // e.g. echo-cancellation summary
    var hasMic = false
    var hasSystem = false
    var transcript: TranscriptInfo?    // nil = never transcribed; the text is in transcript.json
    var exportSegments: [Processor.Segment]?   // the raw parts the export kept, in order (for mapping captions)
    var sidecars: [Sidecar]?           // caption files uploaded next to the video
    var startedBy: AgentRef?           // an AI agent asked for this recording (Agents/)

    var base: String?                  // parent folder at recording time; nil = the default ~/Movies/MacRec
    var dir: URL { (base.map { URL(fileURLWithPath: $0) } ?? Paths.defaultRecordings).appendingPathComponent(folder) }
    var rawURL: URL { dir.appendingPathComponent(rawFile) }
    var processedURL: URL? { processedFile.map { dir.appendingPathComponent($0) } }
    /// Best file to play/upload.
    var bestURL: URL {
        if let p = processedURL, FileManager.default.fileExists(atPath: p.path) { return p }
        return rawURL
    }
    var sizeBytes: Int64 {
        (try? FileManager.default.attributesOfItem(atPath: bestURL.path)[.size] as? Int64) ?? 0
    }
}

/// A file uploaded next to a recording's video (a caption file).
struct Sidecar: Codable, Equatable, Sendable {
    var tag: String        // "s3" / "drive"
    var file: String       // e.g. transcript.en-US.vtt
    var link: String
    var key: String?       // S3 object key / Drive file id, for deleting it
}

@MainActor
final class Library: ObservableObject {
    static let shared = Library()
    @Published private(set) var items: [Recording] = []
    private var url: URL { Paths.support.appendingPathComponent("library.json") }

    private init() {
        let data = try? Data(contentsOf: url)
        if let d = data, (try? JSONDecoder().decode([Recording].self, from: d)) == nil {
            // Unreadable library: keep a copy so the next save can't destroy it.
            try? d.write(to: url.deletingLastPathComponent().appendingPathComponent("library.corrupt-\(Int(Date().timeIntervalSince1970)).json"))
        }
        if let d = data, let v = try? JSONDecoder().decode([Recording].self, from: d) {
            items = v.sorted { $0.createdAt > $1.createdAt }
            // anything left mid-flight by a crash/quit becomes retryable
            for i in items.indices where items[i].status == .processing || items[i].status == .uploading || items[i].status == .downloading {
                items[i].status = .failed; items[i].error = "Interrupted"
            }
            for i in items.indices where [.queued, .downloading, .transcribing].contains(items[i].transcript?.status) {
                items[i].transcript = TranscriptInfo(status: .failed, error: "Interrupted", engine: items[i].transcript?.engine)
            }
        }
    }

    /// Recordings whose app crashed or quit mid-capture have a raw.mov (fragmented, so playable) but no library entry. Adds them back.
    func recoverOrphans() async {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: Paths.recordings, includingPropertiesForKeys: nil) else { return }
        let known = Set(items.map { $0.dir.standardizedFileURL.path })
        for d in dirs where !known.contains(d.standardizedFileURL.path) {
            let raw = d.appendingPathComponent("raw.mov")
            guard let size = (try? fm.attributesOfItem(atPath: raw.path)[.size] as? Int64), size > 0 else { continue }
            let asset = AVURLAsset(url: raw)
            let dur = (try? await asset.load(.duration).seconds) ?? 0
            guard dur.isFinite, dur > 0 else { continue }
            let audio = ((try? await asset.loadTracks(withMediaType: .audio)) ?? []).count
            var r = Recording(title: "Recovered " + d.lastPathComponent, folder: d.lastPathComponent, rawFile: "raw.mov", duration: dur,
                              status: .recorded, hasMic: audio >= 1, hasSystem: audio >= 2)
            r.base = Paths.recordings.path
            r.createdAt = (try? d.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            add(r)
        }
        items.sort { $0.createdAt > $1.createdAt }
    }

    func add(_ r: Recording) { items.insert(r, at: 0); persist() }
    func update(_ id: UUID, _ f: (inout Recording) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        f(&items[i]); persist()
    }
    /// Progress ticks are frequent; skip disk write.
    func setProgress(_ id: UUID, _ p: Double) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].progress = p
    }
    /// Transcription progress ticks: no disk write either.
    func setTranscriptProgress(_ id: UUID, _ p: Double, status: TranscriptInfo.Status) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].transcript != nil else { return }
        items[i].transcript?.progress = min(max(p, 0), 1)
        items[i].transcript?.status = status
    }
    func rename(_ id: UUID, to t: String) { let v = t.trimmingCharacters(in: .whitespaces); if !v.isEmpty { update(id) { $0.title = v } } }
    func get(_ id: UUID) -> Recording? { items.first { $0.id == id } }
    func delete(_ id: UUID) {
        guard let r = get(id) else { return }
        try? FileManager.default.trashItem(at: r.dir, resultingItemURL: nil)
        items.removeAll { $0.id == id }; persist()
    }
    private func persist() {
        if let d = try? JSONEncoder().encode(items) { try? d.write(to: url, options: .atomic) }
    }
}

enum Thumbs {
    static func make(for url: URL) async -> NSImage? {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 480, height: 300)
        guard let cg = try? await gen.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image else { return nil }
        return NSImage(cgImage: cg, size: .zero)
    }
}
