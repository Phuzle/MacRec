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
    /// Builds the ffmpeg -filter_complex graph. Exposed for tests.
    static func audioGraph(hasSystem: Bool, hasMic: Bool, s: AppSettings, micInput: String? = nil) -> (graph: String, map: String)? {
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
                // A model path set in Settings wins; otherwise use the one bundled in the app (Resources/rnnoise).
                let model = s.rnnoiseModelPath.isEmpty ? Bundle.main.path(forResource: "sh", ofType: "rnnn") : s.rnnoiseModelPath
                if let model, FileManager.default.fileExists(atPath: model) {
                    f.append("arnndn=m='\(model)'")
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
        let norm = s.normalizeLoudness ? ",loudnorm=I=-16:TP=-1.5:LRA=11" : ""
        let trim = s.trimSilence ? ",silenceremove=stop_periods=-1:stop_duration=1.5:stop_threshold=-45dB" : ""
        if labels.count == 2 {
            // Duck system audio under the voice so speech stays intelligible.
            chains.append("[mic]asplit=2[micA][micB]")
            chains.append("[sys][micA]sidechaincompress=threshold=0.03:ratio=6:attack=20:release=300[sysd]")
            chains.append("[micB][sysd]amix=inputs=2:normalize=0:duration=longest\(trim)\(norm),aformat=channel_layouts=stereo[aout]")
        } else {
            tail = "[\(labels[0].dropFirst().dropLast())]anull\(trim)\(norm),aformat=channel_layouts=stereo[aout]"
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

    /// Runs ffmpeg and reports progress 0...1 using `-progress pipe:1`.
    static func run(rec: Recording, settings s: AppSettings, videoSource: URL? = nil, micOverride: URL? = nil, onProgress: @escaping @Sendable (Double) -> Void) async throws -> String {
        guard let ff = FFmpeg.path else { throw ProcessError.noFFmpeg }
        let out = "final.mp4"
        let outURL = rec.dir.appendingPathComponent(out)
        try? FileManager.default.removeItem(at: outURL)

        var args = ["-y", "-hide_banner", "-loglevel", "error", "-nostats", "-progress", "pipe:1", "-i", rec.rawURL.path]
        var next = 1
        if let v = videoSource { args += ["-i", v.path]; next += 1 }
        var micLabel: String?
        if let m = micOverride { args += ["-f", "f32le", "-ar", "48000", "-ac", "1", "-i", m.path]; micLabel = "[\(next):a]"; next += 1 }
        args += videoArgs(s.exportProfile)
        args += ["-map", videoSource == nil ? "0:v:0" : "1:v:0"]
        if let a = audioGraph(hasSystem: rec.hasSystem, hasMic: rec.hasMic, s: s, micInput: micLabel) {
            args += ["-filter_complex", a.graph, "-map", a.map, "-c:a", "aac", "-b:a", "192k"]
        }
        var outDur = rec.duration
        if let a = rec.trimStart, a > 0 { args += ["-ss", String(format: "%.3f", a)]; outDur -= a }
        if let b = rec.trimEnd, b > 0, b < rec.duration { args += ["-to", String(format: "%.3f", b)]; outDur = b - (rec.trimStart ?? 0) }
        args.append(outURL.path)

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
        try p.run()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            p.terminationHandler = { _ in c.resume() }
            if !p.isRunning { c.resume() }
        }
        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil
        guard p.terminationStatus == 0 else {
            throw ProcessError.failed(String(data: errBox.data, encoding: .utf8)?.suffix(600).description ?? "ffmpeg failed")
        }
        return out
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
