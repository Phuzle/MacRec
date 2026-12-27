import Foundation
import AVFoundation

enum ProcessError: LocalizedError {
    case noFFmpeg, failed(String)
    var errorDescription: String? {
        switch self {
        case .noFFmpeg: return "ffmpeg not found. Install with: brew install ffmpeg"
        case .failed(let s): return s
        }
    }
}

enum FFmpeg {
    static var path: String? {
        ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// Post-processing: per-track audio cleanup → mix → loudness normalize, and video re-encode to an export profile.
struct Processor {
    /// The arnndn model to use, or nil when RNNoise is off (it is experimental: arnndn with sh.rnnn has produced NaN audio).
    static func rnnoiseModel(_ s: AppSettings) -> String? {
        guard s.cleanAudio, s.rnnoiseEnabled else { return nil }
        // A model path set in Settings wins; otherwise use the one bundled in the app (Resources/rnnoise).
        let model = s.rnnoiseModelPath.isEmpty ? Bundle.main.path(forResource: "sh", ofType: "rnnn") : s.rnnoiseModelPath
        guard let model, FileManager.default.fileExists(atPath: model) else { return nil }
        return model
    }

    /// A value for a filter option inside -filter_complex, escaped for both levels ffmpeg parses: first the option
    /// (`\ ' :`), then the graph (`\ ' [ ] , ;`). Quoting with '…' can't hold a ', and leaves : and \ to the option level.
    static func filterValue(_ s: String) -> String {
        func esc(_ s: String, _ special: Set<Character>) -> String {
            String(s.flatMap { special.contains($0) ? ["\\", $0] : [$0] })
        }
        return esc(esc(s, ["\\", "'", ":"]), ["\\", "'", "[", "]", ",", ";"])
    }

    /// Builds the ffmpeg -filter_complex graph. Exposed for tests. `injectNaN` (debug builds only) breaks the RNNoise chain on purpose.
    static func audioGraph(hasSystem: Bool, hasMic: Bool, s: AppSettings, micInput: String? = nil,
                           skipRnnoise: Bool = false, injectNaN: Bool = false) -> (graph: String, map: String)? {
        guard hasSystem || hasMic else { return nil }
        // Input audio stream order from the recorder: system first (if present), then mic.
        var sysIdx: Int?, micIdx: Int?
        var n = 0
        if hasSystem { sysIdx = n; n += 1 }
        if hasMic { micIdx = n }

        var chains: [String] = []
        var labels: [String] = []

        if let m = micIdx {
            var f = ["aresample=48000"]
            if s.cleanAudio {
                f += ["highpass=f=80", "adeclick"]
                if !skipRnnoise, let model = rnnoiseModel(s) {
                    f.append("arnndn=m=\(filterValue(model))")
                }
                f += ["afftdn=nr=14:nf=-45:tn=1",       // spectral denoise, tracks noise floor
                      "agate=threshold=0.012:ratio=2:attack=5:release=250", // soften between-speech hiss
                      "acompressor=threshold=-20dB:ratio=3:attack=8:release=120:makeup=4",
                      "equalizer=f=3000:t=q:w=1.2:g=2"] // presence
            }
            chains.append("\(micInput ?? "[0:a:\(m)]")\(f.joined(separator: ","))[mic]")
            labels.append("[mic]")
        }
        if let sIdx = sysIdx {
            var f = ["aresample=48000"]
            if s.cleanAudio { f += ["highpass=f=50", "alimiter=limit=0.9"] }
            chains.append("[0:a:\(sIdx)]\(f.joined(separator: ","))[sys]")
            labels.append("[sys]")
        }

        var tail = ""
        // All-NaN samples inside the chain crash ffmpeg, so the debug injection goes last, where the encoder reports it as arnndn's did.
        let nan = injectNaN && !skipRnnoise && micIdx != nil && rnnoiseModel(s) != nil ? ",aeval=exprs=0/0:c=same" : ""
        let norm = s.normalizeLoudness ? ",loudnorm=I=-16:TP=-1.5:LRA=11" : ""
        let trim = s.trimSilence ? ",silenceremove=stop_periods=-1:stop_duration=1.5:stop_threshold=-45dB" : ""
        if labels.count == 2 {
            // Duck system audio under the voice so speech stays intelligible.
            chains.append("[mic]asplit=2[micA][micB]")
            chains.append("[sys][micA]sidechaincompress=threshold=0.03:ratio=6:attack=20:release=300[sysd]")
            chains.append("[micB][sysd]amix=inputs=2:normalize=0:duration=longest\(trim)\(norm),aformat=channel_layouts=stereo\(nan)[aout]")
        } else {
            tail = "[\(labels[0].dropFirst().dropLast())]anull\(trim)\(norm),aformat=channel_layouts=stereo\(nan)[aout]"
            chains.append(tail)
        }
        return (chains.joined(separator: ";"), "[aout]")
    }

    static func videoArgs(_ p: ExportProfile) -> [String] {
        switch p {
        case .share:
            return ["-vf", "scale='min(1920,iw)':'min(1080,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2,format=yuv420p",
                    "-c:v", "libx264", "-preset", "medium", "-crf", "23", "-tune", "stillimage", "-movflags", "+faststart"]
        case .web:
            return ["-vf", "scale='min(2560,iw)':'min(1440,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2,format=yuv420p",
                    "-c:v", "libx264", "-preset", "medium", "-crf", "21", "-movflags", "+faststart"]
        case .archive:
            return ["-c:v", "libx265", "-preset", "medium", "-crf", "22", "-tag:v", "hvc1", "-pix_fmt", "yuv420p10le", "-movflags", "+faststart"]
        }
    }

    struct Output {
        var file: String
        var rnnoiseSkipped = false   // RNNoise was on but produced invalid audio, so the export ran without it
    }
    static let rnnoiseSkippedNote = "RNNoise skipped: it produced invalid audio"

    /// Runs ffmpeg and reports progress 0...1 using `-progress pipe:1`. Writes `final.partial.mp4`, renamed to `final.mp4` only on
    /// success, and the whole ffmpeg log to `process.log`. If RNNoise is on and the log shows NaN, runs once more without it.
    static func run(rec: Recording, settings s: AppSettings, videoSource: URL? = nil, micOverride: URL? = nil, skipRnnoise: Bool = false,
                    onProgress: @escaping @Sendable (Double) -> Void) async throws -> Output {
        guard let ff = FFmpeg.path else { throw ProcessError.noFFmpeg }
        let log = rec.dir.appendingPathComponent("process.log")
        try? FileManager.default.removeItem(at: log)
        let rnnoise = !skipRnnoise && rec.hasMic && rnnoiseModel(s) != nil
        var injectNaN = false
        #if DEBUG
        // Dev check of the fallback: MACREC_FORCE_RNNOISE_NAN=1 makes the first run with arnndn produce NaN audio.
        injectNaN = rnnoise && ProcessInfo.processInfo.environment["MACREC_FORCE_RNNOISE_NAN"] != nil
        #endif
        do {
            return Output(file: try await runOnce(ff: ff, rec: rec, s: s, videoSource: videoSource, micOverride: micOverride,
                                                  skipRnnoise: !rnnoise, injectNaN: injectNaN, log: log, onProgress: onProgress))
        } catch let e as FFmpegFailure where rnnoise && e.log.contains("NaN") {
            appendLog("\n--- ffmpeg produced NaN audio with RNNoise (arnndn); running once more without it ---\n\n", to: log)
            do {
                return Output(file: try await runOnce(ff: ff, rec: rec, s: s, videoSource: videoSource, micOverride: micOverride,
                                                      skipRnnoise: true, injectNaN: false, log: log, onProgress: onProgress),
                              rnnoiseSkipped: true)
            } catch let e as FFmpegFailure { throw ProcessError.failed(e.short) }
        } catch let e as FFmpegFailure { throw ProcessError.failed(e.short) }
    }

    private struct FFmpegFailure: Error { let log: String; let short: String }

    private static func runOnce(ff: String, rec: Recording, s: AppSettings, videoSource: URL?, micOverride: URL?, skipRnnoise: Bool,
                                injectNaN: Bool, log: URL, onProgress: @escaping @Sendable (Double) -> Void) async throws -> String {
        let out = "final.mp4"
        let outURL = rec.dir.appendingPathComponent(out)
        let partURL = rec.dir.appendingPathComponent("final.partial.mp4")
        let fm = FileManager.default
        try? fm.removeItem(at: partURL)

        var args = ["-y", "-hide_banner", "-loglevel", "level+info", "-nostats", "-progress", "pipe:1", "-i", rec.rawURL.path]
        var next = 1
        if let v = videoSource { args += ["-i", v.path]; next += 1 }
        var micLabel: String?
        if let m = micOverride { args += ["-f", "f32le", "-ar", "48000", "-ac", "1", "-i", m.path]; micLabel = "[\(next):a]"; next += 1 }
        args += videoArgs(s.exportProfile)
        args += ["-map", videoSource == nil ? "0:v:0" : "1:v:0"]
        if let a = audioGraph(hasSystem: rec.hasSystem, hasMic: rec.hasMic, s: s, micInput: micLabel, skipRnnoise: skipRnnoise, injectNaN: injectNaN) {
            args += ["-filter_complex", a.graph, "-map", a.map, "-c:a", "aac", "-b:a", "192k"]
        }
        var outDur = rec.duration
        if let a = rec.trimStart, a > 0 { args += ["-ss", String(format: "%.3f", a)]; outDur -= a }
        if let b = rec.trimEnd, b > 0, b < rec.duration { args += ["-to", String(format: "%.3f", b)]; outDur = b - (rec.trimStart ?? 0) }
        args.append(partURL.path)

        let total = max(outDur, 0.1)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ff)
        p.arguments = args
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe; p.standardError = errPipe

        let errBox = LockedBuffer()
        errPipe.fileHandleForReading.readabilityHandler = { h in errBox.append(h.availableData) }
        outPipe.fileHandleForReading.readabilityHandler = { h in
            guard let s = String(data: h.availableData, encoding: .utf8) else { return }
            for line in s.split(separator: "\n") where line.hasPrefix("out_time_us=") {
                if let us = Double(line.dropFirst("out_time_us=".count)) { onProgress(min(0.99, us / 1_000_000 / total)) }
            }
        }
        do { try p.run() } catch { try? fm.removeItem(at: partURL); throw error }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            p.terminationHandler = { _ in c.resume() }
            if !p.isRunning { c.resume() }
        }
        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil
        let stderr = String(decoding: errBox.data, as: UTF8.self)
        let cmd = ([ff] + args).map { a in a.contains(where: { " ;'[]".contains($0) }) ? "\"\(a)\"" : a }.joined(separator: " ")
        appendLog("$ \(cmd)\n\n\(stderr)\nexit status \(p.terminationStatus)\n", to: log)
        guard p.terminationStatus == 0 else {
            try? fm.removeItem(at: partURL)
            throw FFmpegFailure(log: stderr, short: shortError(stderr))
        }
        try? fm.removeItem(at: outURL)
        try fm.moveItem(at: partURL, to: outURL)
        return out
    }

    /// The error lines of an ffmpeg log (run with `-loglevel level+info`), for the library row; the whole log is in process.log.
    static func shortError(_ log: String) -> String {
        let errs = log.split(separator: "\n").filter { $0.contains("[error]") || $0.contains("[fatal]") }
            .map { $0.replacingOccurrences(of: " [error]", with: "").replacingOccurrences(of: " [fatal]", with: "")
                     .replacingOccurrences(of: "[error] ", with: "").replacingOccurrences(of: "[fatal] ", with: "") }
        let text = errs.isEmpty ? log : errs.joined(separator: "\n")
        let t = String(text.trimmingCharacters(in: .whitespacesAndNewlines).suffix(600))
        return t.isEmpty ? "ffmpeg failed" : t
    }

    private static func appendLog(_ text: String, to url: URL) {
        let d = Data(text.utf8)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(d); try? h.close() }
        else { try? d.write(to: url) }
    }
}

final class LockedBuffer: @unchecked Sendable {
    private let l = NSLock(); private var d = Data()
    func append(_ x: Data) { l.lock(); d.append(x); l.unlock() }
    var data: Data { l.lock(); defer { l.unlock() }; return d }
}

extension Processor {
    /// Echo cancellation pre-step for meeting recordings (system + mic present). Returns the cleaned mic track (raw f32 mono 48 kHz) and a note.
    static func cancelEcho(rec: Recording, progress: @escaping @Sendable (Double) -> Void) async throws -> (url: URL, note: String)? {
        guard rec.hasSystem && rec.hasMic, let ff = FFmpeg.path else { return nil }
        let ref = rec.dir.appendingPathComponent("ref.f32"), mic = rec.dir.appendingPathComponent("mic.f32")
        let out = rec.dir.appendingPathComponent("mic_aec.f32")
        defer { try? FileManager.default.removeItem(at: ref); try? FileManager.default.removeItem(at: mic) }
        for (idx, dst) in [(0, ref), (1, mic)] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ff)
            p.arguments = ["-y", "-hide_banner", "-loglevel", "error", "-i", rec.rawURL.path, "-map", "0:a:\(idx)", "-ac", "1", "-ar", "48000", "-f", "f32le", dst.path]
            try p.run(); p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw ProcessError.failed("Could not extract audio for echo cancellation") }
        }
        let r = try await Task.detached(priority: .userInitiated) {
            try EchoCanceller.process(refURL: ref, micURL: mic, outURL: out, progress: progress)
        }.value
        if !r.applied {
            try? FileManager.default.removeItem(at: out)
            return nil   // no echo detected (headphones) — leave the mic untouched
        }
        return (out, String(format: "Echo reduced (speaker→mic delay %.0f ms)", r.delayMs))
    }
}
