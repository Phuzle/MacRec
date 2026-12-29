import Foundation

/// Trims and "Trim long silences" on the video exported while recording, without encoding it all again ("smart
/// cut"). The joined pieces (`live/video.mp4`) are constant frame rate with a keyframe every 2 s that starts a closed
/// GOP. For each part of the recording that's kept, the 2 s blocks that lie wholly inside it are copied, and only the
/// frames at its two edges (under 2 s each) are encoded again, from the raw capture, the way the pieces were. The cuts
/// stay exact to the frame, and their cost is a few seconds of encoding each.
///
/// Checked on a real Retina recording (Share x264, Web with the media engine, Archive x265 with closed GOPs): the
/// re-encoded edges have the same stream headers as the pieces, the joined file decodes without errors, and the
/// copied blocks are bit-identical to the uncut video.
enum SmartCut {
    /// A run of frames on the export's grid (frame k is at k / fps), copied or encoded again.
    struct Part: Equatable, Sendable {
        enum Kind: String, Sendable { case copy, encode }
        var kind: Kind
        var first: Int       // first frame
        var end: Int         // one past the last frame
        var count: Int { end - first }
    }

    /// The frames of a kept stretch, as the full export's trim has them: those at or after `start` and before `end`.
    /// Times are rounded to the millisecond first, as the export graph writes them.
    static func frameRange(_ seg: Processor.Segment, fps: Int) -> (first: Int, end: Int) {
        let f = Double(fps)
        let a = (seg.start * 1000).rounded() / 1000, b = (seg.end * 1000).rounded() / 1000
        return (Int(ceil(a * f - 1e-9)), Int(ceil(b * f - 1e-9)))
    }

    /// The kept stretches as they come out: whole frames, from the first kept frame. The audio is cut to these, so it
    /// stays on the picture, and the captions are moved by them.
    static func exactSegments(_ keep: [Processor.Segment], fps: Int, frames total: Int) -> [Processor.Segment] {
        keep.compactMap { seg in
            let r = frameRange(seg, fps: fps)
            let a = min(r.first, total), b = min(r.end, total)
            return b > a ? Processor.Segment(start: Double(a) / Double(fps), end: Double(b) / Double(fps)) : nil
        }
    }

    /// The parts that make the kept stretches from a video of `total` frames with a keyframe every `gop` frames.
    static func plan(_ keep: [Processor.Segment], fps: Int, frames total: Int, gop: Int) -> [Part] {
        var parts: [Part] = []
        for seg in keep {
            let r = frameRange(seg, fps: fps)
            let a = min(r.first, total), b = min(r.end, total)
            guard b > a else { continue }
            let ka = (a + gop - 1) / gop * gop, kb = b / gop * gop   // first keyframe at or after a, last at or before b
            if ka < kb {
                if a < ka { parts.append(Part(kind: .encode, first: a, end: ka)) }
                parts.append(Part(kind: .copy, first: ka, end: kb))
                if kb < b { parts.append(Part(kind: .encode, first: kb, end: b)) }
            } else {
                parts.append(Part(kind: .encode, first: a, end: b))
            }
        }
        return parts
    }

    /// Smart cut is used only when at least this share of the kept frames can be copied. Each edge is a separate ffmpeg
    /// run that decodes from the raw capture's last keyframe before it, while a full export does it all in one run. On
    /// a real recording with 19 kept stretches and 26% of the frames copyable, both took the same time after stop
    /// (13.9 s and 14.2 s), so below about a third a full export is as fast and simpler.
    static let minCopyShare = 1.0 / 3

    /// Why a full export is the better choice for these cuts, or nil to smart cut. `total`: frames in the recording.
    static func whyNot(_ keep: [Processor.Segment], fps: Int, frames total: Int) -> String? {
        let parts = plan(keep, fps: fps, frames: total, gop: Int(LivePieces.grid) * fps)
        let kept = parts.reduce(0) { $0 + $1.count }
        guard kept > 0 else { return "nothing is kept" }
        let copied = parts.filter { $0.kind == .copy }.reduce(0) { $0 + $1.count }
        let share = Double(copied) / Double(kept)
        if share < minCopyShare {
            return String(format: "with %d cut(s), only %.0f%% of the kept video could be copied; a full export is as fast",
                          keep.count, share * 100)
        }
        return nil
    }

    /// ffmpeg arguments that copy `part` out of `video`: it starts on a keyframe, so the seek lands on it exactly.
    static func copyArgs(video: URL, part: Part, fps: Int, out: URL) -> [String] {
        ["-y", "-hide_banner", "-loglevel", "error", "-nostdin", "-nostats", "-progress", "pipe:1",
         "-ss", String(format: "%.6f", Double(part.first) / Double(fps)), "-i", video.path,
         "-map", "0:v:0", "-c", "copy", "-frames:v", String(part.count), "-avoid_negative_ts", "make_zero", out.path]
    }

    /// ffmpeg runs at once for the parts.
    static let parallelRuns = 4

    final class LockedCounter: @unchecked Sendable {
        private let lock = NSLock(); private var n = 0
        func add(_ k: Int) -> Int { lock.withLock { n += k; return n } }
    }

    enum CutError: Error, LocalizedError {
        case short(String, got: Int, want: Int)
        var errorDescription: String? {
            switch self { case .short(let p, let g, let w): return "\(p) came out short (\(g) of \(w) frames)" }
        }
    }

    /// Cuts `video` (the joined pieces of `rec`) to `keep`, into `live/cut.mp4`, and returns it with the stretches as
    /// they came out. `video` is deleted once its parts are out, so at most two copies of the video are on disk.
    /// `codec` overrides the encoder for the edges (tests use lossless x264 to compare frames).
    static func cut(rec: Recording, video: URL, keep: [Processor.Segment], s: AppSettings, codec: [String]? = nil,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> (url: URL, kept: [Processor.Segment]) {
        let fps = s.fps
        let total = LivePieces.frames(0, rec.duration, fps: fps)
        let parts = plan(keep, fps: fps, frames: total, gop: Int(LivePieces.grid) * fps)
        let kept = exactSegments(keep, fps: fps, frames: total)
        let d = LivePieces.dir(rec.dir).appendingPathComponent("cut")
        let fm = FileManager.default
        try? fm.removeItem(at: d)
        try fm.createDirectory(at: d, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: d) }
        let files = parts.indices.map { d.appendingPathComponent(String(format: "%04d-%@.mp4", $0 + 1, parts[$0].kind.rawValue)) }
        let encodeFrames = max(1, parts.filter { $0.kind == .encode }.reduce(0) { $0 + $1.count })
        // The parts are short, so most of each run is starting ffmpeg and decoding up to the cut: several run at once,
        // each with a share of the cores. The recording is over, so the export may use the whole Mac.
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let lanes = max(1, min(parallelRuns, parts.count)), threads = max(1, cores / lanes)
        let raw = rec.rawURL
        let done = LockedCounter()
        try await withThrowingTaskGroup(of: Void.self) { group in
            var next = 0
            func add() {
                guard next < parts.count else { return }
                let p = parts[next], out = files[next]
                next += 1
                let args = p.kind == .copy
                    ? copyArgs(video: video, part: p, fps: fps, out: out)
                    : LivePieces.args(raw: raw, start: Double(p.first) / Double(fps), end: Double(p.end) / Double(fps),
                                      s: s, out: out, threads: threads, codec: codec, pad: p.end == total)
                group.addTask {
                    let log = try await LivePieces.run(args, gentle: false)
                    if let got = LivePieces.framesWritten(log), got != p.count {
                        throw CutError.short("frames \(p.first)–\(p.end) (\(p.kind.rawValue))", got: got, want: p.count)
                    }
                    if p.kind == .encode { progress(Double(done.add(p.count)) / Double(encodeFrames) * 0.9) }
                }
            }
            for _ in 0..<lanes { add() }
            while try await group.next() != nil { add() }
        }
        try? fm.removeItem(at: video)   // every part is out of it
        let list = d.appendingPathComponent("list.txt"), out = LivePieces.dir(rec.dir).appendingPathComponent("cut.mp4")
        try LivePieces.listFile(files.map { LivePieces.Piece(file: $0.lastPathComponent, start: 0, end: 0, frames: 0) }, in: d)
            .write(to: list, atomically: true, encoding: .utf8)
        try await LivePieces.run(LivePieces.joinArgs(list: list, out: out), gentle: false)
        progress(1)
        return (out, kept)
    }
}
