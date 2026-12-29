import Foundation

/// Export while recording: the video is encoded in pieces as the raw file grows (`live/0001.mp4`, …), so after the
/// recording stops only the tail is left to encode. The audio is still done in one go after the recording (echo
/// cancellation, RNNoise and loudness work across all of it), and the joined pieces are copied in, not encoded again.
///
/// Pieces are constant frame rate, start and end on 2 s boundaries of the raw time (so the forced keyframes every 2 s
/// line up across pieces), and are cut by frame number from a run that starts a little earlier, so joining them gives
/// the same frames as one run over the whole file.
enum LivePieces {
    static let folder = "live"
    static let manifestName = "manifest.json"
    static let grid: Double = 2          // piece boundaries and keyframes, in seconds
    static let minPiece: Double = 10
    static let maxPiece: Double = 60
    /// How far behind the writer the pieces stay: one 10 s fragment that may not be on disk yet, plus a little.
    static let behind: Double = 12
    /// How much earlier than its start a piece seeks. 0: the seek lands on the keyframe at or before the start (not an
    /// accurate seek), which already holds the frame on screen there; tests compare frames with one run.
    static let preroll: Double = 0

    struct Piece: Codable, Equatable, Sendable {
        var file: String
        var start: Double
        var end: Double
        var frames: Int
    }

    struct Manifest: Codable, Equatable, Sendable {
        var key: String                  // the export settings the pieces were made with
        var fps: Int
        var pieces: [Piece] = []
        var closed = false               // the recording ended normally (not found after a crash)
        var doneUntil: Double { pieces.last?.end ?? 0 }
    }

    // MARK: When

    /// Why the live export can't be used for these settings, or nil when it can. Auto-zoom renders the whole video
    /// after recording (later in the plan). Trims and silence cuts are made on the pieces afterwards (SmartCut).
    static func notUsed(_ s: AppSettings) -> String? {
        if !s.liveExport { return "Export while recording is off" }
        if !s.autoProcess { return "Export automatically is off" }
        if s.autoZoom { return "Auto-zoom is on: it renders the video after recording" }
        return nil
    }

    /// The export settings that change the video: pieces made with other settings can't be used.
    static func key(_ s: AppSettings) -> String {
        ([s.exportProfile.rawValue, "fps=\(s.fps)"] + (Processor.videoFilter(s.exportProfile).map { [$0] } ?? [])
            + Processor.videoCodecArgs(s.exportProfile, hardware: s.hardwareEncode)).joined(separator: " ")
    }

    /// The next piece to encode when the raw file is safely readable up to `available`: from `doneUntil` to the last
    /// 2 s boundary, at most `maxPiece` long; nil until there are `minPiece` seconds (`atEnd`: whatever is left, to
    /// the end of the recording).
    static func nextRange(doneUntil: Double, available: Double, atEnd: Bool = false) -> (start: Double, end: Double)? {
        if atEnd {
            guard available - doneUntil > 0.001 else { return nil }
            return (doneUntil, min(available, doneUntil + maxPiece))
        }
        let end = (min(available, doneUntil + maxPiece) / grid).rounded(.down) * grid
        guard end - doneUntil >= minPiece else { return nil }
        return (doneUntil, end)
    }

    /// Frames of a piece at `fps`: frame boundaries are k / fps, so neighbouring pieces never share or skip one.
    static func frames(_ start: Double, _ end: Double, fps: Int) -> Int {
        Int((end * Double(fps)).rounded()) - Int((start * Double(fps)).rounded())
    }

    /// ffmpeg arguments for one piece: video only, the export's filter and encoder, keyframes every 2 s.
    /// `codec` overrides the encoder (tests use lossless x264 to compare frames).
    ///
    /// The raw file is variable frame rate: a still screen writes no frames. So the piece seeks to the keyframe at or
    /// before `start - preroll` (not an accurate seek, which would drop the frame still on screen at the seek point)
    /// and keeps the file's own timestamps (`-copyts`), so `fps` puts frames on the same k / fps grid as one run over
    /// the whole file, and `trim` cuts that grid by frame number (the fps filter's time base is 1 / fps).
    /// - pad: the tail, after the recording: the last frame is repeated up to `end` (the video may stop a little
    ///   before the audio). Pieces made while recording aren't padded: a short read there is an error, not a freeze.
    static func args(raw: URL, start: Double, end: Double, s: AppSettings, out: URL, threads: Int? = nil,
                     codec: [String]? = nil, pad: Bool = false) -> [String] {
        let fps = s.fps
        let from = max(0, start - preroll)
        let first = Int((start * Double(fps)).rounded())
        let n = frames(start, end, fps: fps)
        var vf = ["fps=\(fps):start_time=0", "trim=start_pts=\(first):end_pts=\(first + n)", "setpts=PTS-STARTPTS"]
        vf.append(Processor.videoFilter(s.exportProfile) ?? "format=yuv420p")
        if pad { vf.append("tpad=stop_mode=clone:stop=-1") }
        var enc = (codec ?? Processor.videoCodecArgs(s.exportProfile, hardware: s.hardwareEncode))
            .filter { $0 != "-movflags" && $0 != "+faststart" }
        // x265 starts open GOPs at its keyframes by default: their first frames refer to the block before, so a block
        // copied from a keyframe (SmartCut) couldn't be decoded. x264 and the media engine close them already.
        if enc.contains("libx265") { enc += ["-x265-params", "open-gop=0"] }
        return ["-y", "-hide_banner", "-loglevel", "error", "-nostdin", "-nostats", "-progress", "pipe:1",
                "-noaccurate_seek", "-ss", fmt(from), "-copyts", "-i", raw.path,
                "-map", "0:v:0", "-an", "-sn", "-dn", "-vf", vf.joined(separator: ","), "-frames:v", String(n)]
            + enc + ["-force_key_frames", "expr:gte(t,n_forced*\(Int(grid)))"]
            + (threads.map { ["-threads", String($0)] } ?? [])
            + ["-video_track_timescale", String(fps * 1000), out.path]
    }

    /// The frames ffmpeg wrote, from its `-progress` output (the last `frame=`).
    static func framesWritten(_ progress: String) -> Int? {
        progress.split(separator: "\n").last(where: { $0.hasPrefix("frame=") }).flatMap { Int($0.dropFirst(6)) }
    }

    /// ffmpeg arguments that join the pieces without encoding them again.
    static func joinArgs(list: URL, out: URL) -> [String] {
        ["-y", "-hide_banner", "-loglevel", "error", "-nostdin", "-f", "concat", "-safe", "0", "-i", list.path,
         "-c", "copy", "-movflags", "+faststart", out.path]
    }

    static func listFile(_ pieces: [Piece], in dir: URL) -> String {
        pieces.map { "file '\(dir.appendingPathComponent($0.file).path.replacingOccurrences(of: "'", with: "'\\''"))'" }
            .joined(separator: "\n") + "\n"
    }

    // MARK: Files

    static func dir(_ recording: URL) -> URL { recording.appendingPathComponent(folder) }

    static func load(_ recording: URL) -> Manifest? {
        guard let d = try? Data(contentsOf: dir(recording).appendingPathComponent(manifestName)) else { return nil }
        return try? JSONDecoder().decode(Manifest.self, from: d)
    }

    static func save(_ m: Manifest, _ recording: URL) throws {
        let d = dir(recording)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try JSONEncoder().encode(m).write(to: d.appendingPathComponent(manifestName), options: .atomic)
    }

    static func remove(_ recording: URL) { try? FileManager.default.removeItem(at: dir(recording)) }

    /// Why these pieces can't make the export of `rec` with `s`, or nil when they can.
    static func unusable(_ m: Manifest?, rec: Recording, s: AppSettings, zooms: Bool) -> String? {
        guard let m else { return "no pieces were made while recording" }
        if !m.closed { return "the recording didn't end normally" }
        if zooms { return "auto-zoom is on" }
        if m.key != key(s) { return "the export settings changed since the recording" }
        var t = 0.0
        for p in m.pieces {
            if abs(p.start - t) > 0.0005 { return "a piece is missing at \(fmt(t)) s" }
            let f = dir(rec.dir).appendingPathComponent(p.file)
            if ((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) == 0 { return "\(p.file) is missing" }
            t = p.end
        }
        if t > rec.duration + 0.5 { return "the pieces are longer than the recording" }
        return nil
    }

    static func fmt(_ t: Double) -> String { String(format: "%.3f", t) }

    // MARK: Running ffmpeg

    /// Runs ffmpeg; `gentle` runs it at lower priority with half the cores (the recording comes first). Cancelling the task stops it.
    /// Utility, not background: on Apple silicon background work only gets the efficiency cores, and pieces ran
    /// slower than real time there (107 s Retina recording on an M5: 94 s of video took 112 s at background, 19 s at
    /// utility with half the cores). The capture runs at user-interactive, and the gate backs off on dropped frames.
    static let gentleQoS: QualityOfService = .utility

    /// Returns what ffmpeg wrote to stdout (the `-progress` lines, when asked for).
    @discardableResult
    static func run(_ args: [String], gentle: Bool) async throws -> String {
        guard let ff = FFmpeg.path else { throw ProcessError.noFFmpeg }
        try Task.checkCancellation()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ff)
        p.arguments = args
        if gentle { p.qualityOfService = gentleQoS }
        let err = Pipe(), out = Pipe()
        p.standardError = err
        p.standardOutput = out
        let buf = LockedBuffer(), outBuf = LockedBuffer()
        err.fileHandleForReading.readabilityHandler = { buf.append($0.availableData) }
        out.fileHandleForReading.readabilityHandler = { outBuf.append($0.availableData) }
        // A cancel can land before ffmpeg starts: whichever of the two comes second stops it.
        let gate = CancelGate()
        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Int32, Error>) in
                p.terminationHandler = { c.resume(returning: $0.terminationStatus) }
                do {
                    try p.run()
                    if gate.started() { p.terminate() }
                } catch { c.resume(throwing: error) }
            }
        } onCancel: {
            if gate.cancel() { p.terminate() }
        }
        err.fileHandleForReading.readabilityHandler = nil
        out.fileHandleForReading.readabilityHandler = nil
        outBuf.append(out.fileHandleForReading.readDataToEndOfFile())
        try Task.checkCancellation()
        guard status == 0 else {
            let log = String(decoding: buf.data, as: UTF8.self)
            throw ProcessError.failed("ffmpeg: " + (log.split(separator: "\n").last.map(String.init) ?? "exit \(status)"))
        }
        return String(decoding: outBuf.data, as: UTF8.self)
    }

    /// Cancel before or after start: `started()` says whether a cancel already came, `cancel()` whether it started.
    final class CancelGate: @unchecked Sendable {
        private let lock = NSLock()
        private var isStarted = false, isCancelled = false
        func started() -> Bool { lock.withLock { isStarted = true; return isCancelled } }
        func cancel() -> Bool { lock.withLock { isCancelled = true; return isStarted } }
    }

    enum PieceError: Error, LocalizedError {
        case short(got: Int, want: Int)
        var errorDescription: String? {
            switch self { case .short(let g, let w): return "the raw file wasn't written that far yet (\(g) of \(w) frames)" }
        }
    }

    /// Encodes one piece into `live/` and returns it (written to a partial file, renamed when done).
    /// - tail: the last piece, after the recording (padded to `end`; see `args`).
    static func encode(raw: URL, recording: URL, index: Int, start: Double, end: Double, s: AppSettings,
                       gentle: Bool, tail: Bool = false) async throws -> Piece {
        let d = dir(recording)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let name = String(format: "%04d.mp4", index)
        // Its own partial file per run: a cancelled run still flushing can't delete or overwrite the next one's.
        let part = d.appendingPathComponent("\(name).\(UUID().uuidString.prefix(8)).partial.mp4")
        let out = d.appendingPathComponent(name)
        let threads = gentle ? max(1, ProcessInfo.processInfo.activeProcessorCount / 2) : nil
        let want = frames(start, end, fps: s.fps)
        do {
            let progress = try await run(args(raw: raw, start: start, end: end, s: s, out: part, threads: threads, pad: tail),
                                         gentle: gentle)
            // Read short (the fragment holding `end` wasn't on disk yet): not a piece; it's made again later.
            if let got = framesWritten(progress), got < want { throw PieceError.short(got: got, want: want) }
        } catch { try? FileManager.default.removeItem(at: part); throw error }
        try? FileManager.default.removeItem(at: out)
        try FileManager.default.moveItem(at: part, to: out)
        return Piece(file: name, start: start, end: end, frames: frames(start, end, fps: s.fps))
    }

    /// After the recording: encodes whatever the pieces don't cover yet, then joins them into one video file.
    static func finish(rec: Recording, manifest: Manifest, s: AppSettings, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        var m = manifest
        let total = max(rec.duration - m.doneUntil, 0.001)
        let from = m.doneUntil
        while let r = nextRange(doneUntil: m.doneUntil, available: rec.duration, atEnd: true) {
            if r.end - r.start < 0.5 / Double(s.fps) { break }
            m.pieces.append(try await encode(raw: rec.rawURL, recording: rec.dir, index: m.pieces.count + 1,
                                             start: r.start, end: r.end, s: s, gentle: false, tail: true))
            try save(m, rec.dir)
            progress((m.doneUntil - from) / total * 0.9)
        }
        let d = dir(rec.dir)
        let list = d.appendingPathComponent("list.txt"), out = d.appendingPathComponent("video.mp4")
        try listFile(m.pieces, in: d).write(to: list, atomically: true, encoding: .utf8)
        try await run(joinArgs(list: list, out: out), gentle: false)
        // The pieces are in video.mp4 now: delete them before the export writes its own copy (disk space).
        for p in m.pieces { try? FileManager.default.removeItem(at: d.appendingPathComponent(p.file)) }
        try? FileManager.default.removeItem(at: list)
        progress(1)
        return out
    }
}
