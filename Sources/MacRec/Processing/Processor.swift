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
    /// The arnndn model to use, or nil when RNNoise is off. arnndn's NaN output at the end of the audio is
    /// cleared by `dropNaN`; if NaN still reaches the encoder, the export runs again without RNNoise.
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

    /// Per-track cleanup chains, ending in `[mic]` and/or `[sys]`. Input audio order from the recorder: system first (if present),
    /// then mic. `micInput` replaces the raw mic stream (the echo-cancelled mic).
    static func trackChains(hasSystem: Bool, hasMic: Bool, s: AppSettings, micInput: String? = nil, skipRnnoise: Bool = false) -> [String] {
        var sysIdx: Int?, micIdx: Int?
        var n = 0
        if hasSystem { sysIdx = n; n += 1 }
        if hasMic { micIdx = n }

        var chains: [String] = []
        if let m = micIdx {
            var f = ["aresample=48000"]
            if s.cleanAudio {
                f += ["highpass=f=80", "adeclick"]
                if !skipRnnoise, let model = rnnoiseModel(s) {
                    f += ["arnndn=m=\(filterValue(model))", dropNaN]
                }
                f += ["afftdn=nr=14:nf=-45:tn=1",       // spectral denoise, tracks noise floor
                      "agate=threshold=0.012:ratio=2:attack=5:release=250", // soften between-speech hiss
                      "acompressor=threshold=-20dB:ratio=3:attack=8:release=120:makeup=4",
                      "equalizer=f=3000:t=q:w=1.2:g=2"] // presence
            }
            chains.append("\(micInput ?? "[0:a:\(m)]")\(f.joined(separator: ","))[mic]")
        }
        if let sIdx = sysIdx {
            var f = ["aresample=48000"]
            if s.cleanAudio { f += ["highpass=f=50", "alimiter=limit=0.9"] }
            chains.append("[0:a:\(sIdx)]\(f.joined(separator: ","))[sys]")
        }
        return chains
    }

    /// The ffmpeg -filter_complex graph and the `-map`s for its outputs, in order. Exposed for tests.
    /// With both mic and system audio, the audio is one mixed track (`[aout]`, the voice ducking the system audio), or with
    /// "Mix into one track" off two tracks: `[aout]` the voice and `[asys]` the system audio.
    /// - segments: the parts of the source to keep ("Trim long silences"). Then the video goes through the graph too: the same
    ///   segments are cut from the video and every audio track and joined with concat, which keeps them in sync, and `videoFilter`
    ///   (the profile's scale) is applied after the join. The first map is then `[vout]`. Without segments the graph is audio only.
    /// - videoFPS: with segments, the video is first made constant-rate at this rate. Screen recordings only have frames when the
    ///   screen changes, and cutting such a video would move frames against the sound.
    /// - injectNaN (debug builds only) breaks the RNNoise chain on purpose.
    static func filterGraph(hasSystem: Bool, hasMic: Bool, s: AppSettings, micInput: String? = nil, video: String = "[0:v:0]",
                            videoFilter: String? = nil, videoFPS: Int? = nil, segments: [Segment]? = nil,
                            cutVideo: Bool = true, skipRnnoise: Bool = false, injectNaN: Bool = false) -> (graph: String, maps: [String])? {
        let segments = segments.flatMap { $0.isEmpty ? nil : $0 }
        guard hasSystem || hasMic || (segments != nil && cutVideo) else { return nil }
        var chains = trackChains(hasSystem: hasSystem, hasMic: hasMic, s: s, micInput: micInput, skipRnnoise: skipRnnoise)
        var mic = hasMic ? "[mic]" : nil, sys = hasSystem ? "[sys]" : nil
        var maps: [String] = []

        if let segs = segments, !cutVideo {
            // The video is already cut (smart cut, see SmartCut): cut each audio track to the same stretches. They're whole
            // frames, so each is cut to the microsecond and padded to its exact length; the audio stays on the picture.
            for (input, tag) in [(mic ?? "", "m"), (sys ?? "", "s")] where !input.isEmpty {
                let parts = segs.indices.map { "[\(tag)\($0)]" }
                if segs.count > 1 { chains.append("\(input)asplit=\(segs.count)\(parts.joined())") }
                for (i, seg) in segs.enumerated() {
                    let src = segs.count > 1 ? parts[i] : input
                    chains.append("\(src)atrim=start=\(fmt6(seg.start)):end=\(fmt6(seg.end)),asetpts=PTS-STARTPTS,apad=whole_dur=\(fmt6(seg.length))[\(tag)\(i)c]")
                }
                chains.append(segs.indices.map { "[\(tag)\($0)c]" }.joined() + "concat=n=\(segs.count):v=0:a=1[\(tag)cat]")
            }
            if mic != nil { mic = "[mcat]" }
            if sys != nil { sys = "[scat]" }
        } else if let segs = segments {
            // Cut the same segments from the video and each audio track, then join them all in one concat so they stay in sync.
            let v = videoFPS.map { "\(video)fps=\($0)[vcfr]" }
            if let v { chains.append(v) }
            let streams = [(v == nil ? video : "[vcfr]", "v", "trim", "setpts"), (mic ?? "", "m", "atrim", "asetpts"), (sys ?? "", "s", "atrim", "asetpts")]
                .filter { !$0.0.isEmpty }
            for (input, tag, trim, setpts) in streams {
                let split = tag == "v" ? "split" : "asplit"
                let parts = segs.indices.map { "[\(tag)\($0)]" }
                if segs.count > 1 { chains.append("\(input)\(split)=\(segs.count)\(parts.joined())") }
                for (i, seg) in segs.enumerated() {
                    let src = segs.count > 1 ? parts[i] : input
                    chains.append("\(src)\(trim)=start=\(fmt(seg.start)):end=\(fmt(seg.end)),\(setpts)=PTS-STARTPTS[\(tag)\(i)c]")
                }
            }
            let ins = segs.indices.map { i in streams.map { "[\($0.1)\(i)c]" }.joined() }.joined()
            let audioOuts = streams.dropFirst().map { "[\($0.1)cat]" }
            chains.append("\(ins)concat=n=\(segs.count):v=1:a=\(streams.count - 1)[vcat]\(audioOuts.joined())")
            if let vf = videoFilter { chains.append("[vcat]\(vf)[vout]") } else { chains.append("[vcat]null[vout]") }
            maps.append("[vout]")
            if mic != nil { mic = "[mcat]" }
            if sys != nil { sys = "[scat]" }
        }

        // All-NaN samples inside the chain crash ffmpeg, so the debug injection goes last, where the encoder reports it as arnndn's did.
        let nan = injectNaN && !skipRnnoise && hasMic && rnnoiseModel(s) != nil ? ",aeval=exprs=0/0:c=same" : ""
        let norm = s.normalizeLoudness ? ",loudnorm=I=-16:TP=-1.5:LRA=11" : ""
        // Back to 48 kHz: loudnorm works (and outputs) at 192 kHz, which AAC would otherwise keep as 96 kHz.
        let outFormat = "aformat=sample_rates=48000:channel_layouts=stereo"
        if let m = mic, let y = sys, !s.mixToSingleTrack {
            // "Mix into one track" off: two tracks, the cleaned voice first, then the system audio, each normalized on its own.
            chains.append("\(m)anull\(norm),\(outFormat)\(nan)[aout]")
            chains.append("\(y)anull\(norm),\(outFormat)[asys]")
            maps += ["[aout]", "[asys]"]
        } else if let m = mic, let y = sys {
            // Duck system audio under the voice so speech stays intelligible.
            chains.append("\(m)asplit=2[micA][micB]")
            chains.append("\(y)[micA]sidechaincompress=threshold=0.03:ratio=6:attack=20:release=300[sysd]")
            chains.append("[micB][sysd]amix=inputs=2:normalize=0:duration=longest\(norm),\(outFormat)\(nan)[aout]")
            maps.append("[aout]")
        } else if let only = mic ?? sys {
            chains.append("\(only)anull\(norm),\(outFormat)\(nan)[aout]")
            maps.append("[aout]")
        }
        return (chains.joined(separator: ";"), maps)
    }

    private static func fmt(_ t: Double) -> String { String(format: "%.3f", t) }
    private static func fmt6(_ t: Double) -> String { String(format: "%.6f", t) }

    /// The segments as long as they come out of the silence-cut export. The video is made constant-rate at `fps` and
    /// each piece trimmed to whole frames, and concat starts the next piece after the longer of its video and audio,
    /// so a piece can come out up to a frame longer than cut. Over many cuts that adds up, and captions would drift
    /// late; this lengthens each piece's end to match.
    static func exportedLengths(_ segments: [Segment], fps: Int) -> [Segment] {
        guard fps > 0 else { return segments }
        let f = Double(fps)
        return segments.map { s in
            let a = (s.start * 1000).rounded() / 1000, b = (s.end * 1000).rounded() / 1000   // as the graph has them (%.3f)
            let frames = (ceil(b * f - 1e-9) - ceil(a * f - 1e-9)) / f
            return Segment(start: a, end: a + max(frames, b - a))
        }
    }

    /// Names for the audio tracks of the export, so players and editors can tell them apart. Only when there are two.
    static func audioTrackMetadata(_ audioMaps: [String]) -> [String] {
        guard audioMaps == ["[aout]", "[asys]"] else { return [] }
        return [("0", "Voice"), ("1", "System audio")].flatMap { i, name in
            ["-metadata:s:a:\(i)", "title=\(name)", "-metadata:s:a:\(i)", "handler_name=\(name)"]
        }
    }

    // MARK: Trim long silences

    /// A stretch of the source, in source seconds.
    struct Segment: Equatable, Codable, Sendable {
        var start: Double, end: Double
        var length: Double { end - start }
    }

    /// "Trim long silences": audio quieter than `silenceNoise` for at least `silenceMinLength` seconds is a pause. Speech keeps
    /// `silencePadding` seconds on each side, so words aren't clipped.
    static let silenceNoise = "-45dB", silenceMinLength = 1.5, silencePadding = 0.3

    /// The silent stretches in an ffmpeg silencedetect log. A silence still open at the end of the log runs to `duration`.
    static func parseSilences(_ log: String, duration: Double) -> [Segment] {
        var out: [Segment] = []
        var open: Double?
        for line in log.split(whereSeparator: \.isNewline) {
            if let t = number(after: "silence_start:", in: line) {
                open = max(0, t)
            } else if let t = number(after: "silence_end:", in: line) {
                out.append(Segment(start: open ?? 0, end: t)); open = nil
            }
        }
        if let o = open, duration > o { out.append(Segment(start: o, end: duration)) }
        return out.filter { $0.end > $0.start }
    }

    private static func number(after key: String, in line: Substring) -> Double? {
        guard let r = line.range(of: key) else { return nil }
        let rest = line[r.upperBound...].drop { $0 == " " }
        return Double(rest.prefix { !$0.isWhitespace && $0 != "|" })
    }

    /// The part of the source the export covers: the user's trim, clamped as `run` applies it.
    static func trimRange(duration: Double, trimStart: Double?, trimEnd: Double?) -> Segment {
        let a = max(0, trimStart ?? 0)
        var b = duration
        if let e = trimEnd, e > 0, e < duration { b = e }
        return Segment(start: a, end: max(a, b))
    }

    /// The segments to keep when silences are cut: the trim range minus each silence, less `padding` on any side next to sound
    /// (a silence at the very start or end of the range is cut whole). Overlapping cuts are merged. Returns nil when nothing
    /// would be cut, or everything would be, so the export runs as without silence trimming.
    static func keepSegments(silences: [Segment], duration: Double, trimStart: Double? = nil, trimEnd: Double? = nil,
                             padding: Double = silencePadding) -> [Segment]? {
        let range = trimRange(duration: duration, trimStart: trimStart, trimEnd: trimEnd)
        let cuts = silences.compactMap { s -> Segment? in
            let a = s.start <= range.start ? range.start : max(range.start, s.start + padding)
            let b = s.end >= range.end ? range.end : min(range.end, s.end - padding)
            return b - a > 0.01 ? Segment(start: a, end: b) : nil
        }.sorted { $0.start < $1.start }
        var merged: [Segment] = []
        for c in cuts {
            if let last = merged.last, c.start <= last.end { merged[merged.count - 1].end = max(last.end, c.end) }
            else { merged.append(c) }
        }
        guard !merged.isEmpty else { return nil }
        let minKeep = 0.02
        var keep: [Segment] = []
        var t = range.start
        for c in merged {
            if c.start - t > minKeep { keep.append(Segment(start: t, end: c.start)) }
            t = max(t, c.end)
        }
        if range.end - t > minKeep { keep.append(Segment(start: t, end: range.end)) }
        return keep.isEmpty ? nil : keep
    }

    /// The ffmpeg arguments of the quick silence-detection pass: the cleaned voice and system audio mixed, as in the export
    /// (a pause is where both are quiet, so other people talking in a call are never cut), through silencedetect.
    static func silenceDetectArgs(rec: Recording, s: AppSettings, micOverride: URL?) -> [String]? {
        guard rec.hasMic || rec.hasSystem else { return nil }
        var args = ["-hide_banner", "-nostats", "-i", rec.rawURL.path]
        var micLabel: String?
        if let m = micOverride, rec.hasMic { args += ["-f", "f32le", "-ar", "48000", "-ac", "1", "-i", m.path]; micLabel = "[1:a]" }
        var chains = trackChains(hasSystem: rec.hasSystem, hasMic: rec.hasMic, s: s, micInput: micLabel, skipRnnoise: true)
        let detect = "silencedetect=n=\(silenceNoise):d=\(silenceMinLength)"
        if rec.hasMic && rec.hasSystem {
            chains.append("[mic][sys]amix=inputs=2:normalize=0:duration=longest,\(detect)[sd]")
        } else {
            chains.append("\(rec.hasMic ? "[mic]" : "[sys]")\(detect)[sd]")
        }
        return args + ["-filter_complex", chains.joined(separator: ";"), "-map", "[sd]", "-f", "null", "-"]
    }

    /// What "Trim long silences" found, when it was looked for before the export (the pipeline does, to choose between
    /// smart cut and a full export before finishing the live export). `segments` nil: nothing to cut.
    struct Speech: Sendable { var segments: [Segment]? }

    /// `detectSpeech` for callers outside: the segments to keep, or nil. Notes what it did in `log`.
    static func speech(rec: Recording, settings s: AppSettings, micOverride: URL?, log: URL) async -> Speech {
        guard s.trimSilence, let ff = FFmpeg.path else { return Speech(segments: nil) }
        return Speech(segments: await detectSpeech(ff: ff, rec: rec, s: s, micOverride: micOverride, log: log))
    }

    /// Finds the segments to keep for "Trim long silences". Nil when there are no long silences or detection failed; the export
    /// then runs without silence trimming. Notes what it did in process.log.
    private static func detectSpeech(ff: String, rec: Recording, s: AppSettings, micOverride: URL?, log: URL) async -> [Segment]? {
        guard let args = silenceDetectArgs(rec: rec, s: s, micOverride: micOverride) else { return nil }
        let (status, stderr) = await runQuiet(ff: ff, args: args)
        let found = stderr.split(whereSeparator: \.isNewline).filter { $0.contains("silence_") }.joined(separator: "\n")
        appendLog("$ \(commandLine(ff, args))\n\n\(found)\nexit status \(status)\n", to: log)
        guard status == 0 else {
            appendLog("--- silence detection failed; exporting without trimming silences ---\n\n", to: log)
            return nil
        }
        let silences = parseSilences(stderr, duration: rec.duration)
        guard let keep = keepSegments(silences: silences, duration: rec.duration, trimStart: rec.trimStart, trimEnd: rec.trimEnd) else {
            appendLog("--- no long silences to cut ---\n\n", to: log)
            return nil
        }
        let range = trimRange(duration: rec.duration, trimStart: rec.trimStart, trimEnd: rec.trimEnd)
        let kept = keep.reduce(0) { $0 + $1.length }
        appendLog(String(format: "--- trimming silences: keeping %d segments, %.1f s of %.1f s ---\n\n", keep.count, kept, range.length), to: log)
        return keep
    }

    /// Runs ffmpeg to the end and returns its exit status and stderr.
    private static func runQuiet(ff: String, args: [String]) async -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ff)
        p.arguments = args
        let errPipe = Pipe()
        p.standardOutput = FileHandle.nullDevice; p.standardError = errPipe
        let errBox = LockedBuffer()
        errPipe.fileHandleForReading.readabilityHandler = { h in errBox.append(h.availableData) }
        do { try p.run() } catch { return (-1, "\(error)") }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            p.terminationHandler = { _ in c.resume() }
            if !p.isRunning { c.resume() }
        }
        errPipe.fileHandleForReading.readabilityHandler = nil
        errBox.append(errPipe.fileHandleForReading.readDataToEndOfFile())
        return (p.terminationStatus, String(decoding: errBox.data, as: UTF8.self))
    }

    private static func commandLine(_ ff: String, _ args: [String]) -> String {
        ([ff] + args).map { a in a.contains(where: { " ;'[]".contains($0) }) ? "\"\(a)\"" : a }.joined(separator: " ")
    }

    /// The profile's video filter (scaling), if it has one.
    static func videoFilter(_ p: ExportProfile) -> String? {
        switch p {
        case .share: return "scale='min(1920,iw)':'min(1080,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2,format=yuv420p"
        case .web: return "scale='min(2560,iw)':'min(1440,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2,format=yuv420p"
        case .archive: return nil
        }
    }

    /// The profile's video encoder arguments, without the filter. `hardware`: Share and Web with the media engine
    /// (VideoToolbox) instead of x264. Measured on a 107 s Retina screen recording (M5): about a third of the CPU
    /// time, no quicker (decoding the capture sets the pace), and about 7× the file size at the same VMAF (q 75 ≈
    /// CRF 23/21). So it's an option, off by default. Archive stays x265.
    static func videoCodecArgs(_ p: ExportProfile, hardware: Bool = false) -> [String] {
        if hardware, p != .archive {
            #if arch(arm64)
            let quality = ["-q:v", "75"]
            #else
            let quality = ["-b:v", p == .share ? "8M" : "16M"]   // constant quality is Apple silicon only
            #endif
            return ["-c:v", "h264_videotoolbox"] + quality + ["-profile:v", "high", "-movflags", "+faststart"]
        }
        switch p {
        case .share: return ["-c:v", "libx264", "-preset", "medium", "-crf", "23", "-tune", "stillimage", "-movflags", "+faststart"]
        case .web: return ["-c:v", "libx264", "-preset", "medium", "-crf", "21", "-movflags", "+faststart"]
        case .archive: return ["-c:v", "libx265", "-preset", "medium", "-crf", "22", "-tag:v", "hvc1", "-pix_fmt", "yuv420p10le", "-movflags", "+faststart"]
        }
    }

    static func videoArgs(_ p: ExportProfile, hardware: Bool = false) -> [String] {
        (videoFilter(p).map { ["-vf", $0] } ?? []) + videoCodecArgs(p, hardware: hardware)
    }

    /// The export's ffmpeg arguments (without the -progress options) and the length of the output, for progress. Exposed for tests.
    /// With `segments` (silence trimming) the user's trim is already in the segments, so no -ss/-to is added.
    /// `copyVideo`: `videoSource` is already the finished video (the live export's joined pieces, cut by SmartCut when
    /// there are `segments`): it's copied in, not encoded again, and only the audio is cut to `segments`.
    static func exportArgs(rec: Recording, s: AppSettings, videoSource: URL? = nil, micOverride: URL? = nil, segments: [Segment]? = nil,
                           skipRnnoise: Bool = false, injectNaN: Bool = false, copyVideo: Bool = false,
                           output: String) -> (args: [String], duration: Double) {
        var args = ["-i", rec.rawURL.path]
        var next = 1
        if let v = videoSource { args += ["-i", v.path]; next += 1 }
        var micLabel: String?
        if let m = micOverride { args += ["-f", "f32le", "-ar", "48000", "-ac", "1", "-i", m.path]; micLabel = "[\(next):a]"; next += 1 }
        let audio = ["-c:a", "aac", "-b:a", "192k"]
        let segments = segments.flatMap { $0.isEmpty ? nil : $0 }
        var outDur = rec.duration
        if copyVideo, videoSource != nil, let segs = segments {
            args += ["-map", "1:v:0", "-c:v", "copy", "-movflags", "+faststart"]
            if let g = filterGraph(hasSystem: rec.hasSystem, hasMic: rec.hasMic, s: s, micInput: micLabel, segments: segs,
                                   cutVideo: false, skipRnnoise: skipRnnoise, injectNaN: injectNaN) {
                args += ["-filter_complex", g.graph] + g.maps.flatMap { ["-map", $0] } + audio + audioTrackMetadata(g.maps)
            }
            outDur = segs.reduce(0) { $0 + $1.length }
        } else if let segs = segments, let g = filterGraph(hasSystem: rec.hasSystem, hasMic: rec.hasMic, s: s, micInput: micLabel,
                                                    video: videoSource == nil ? "[0:v:0]" : "[1:v:0]",
                                                    videoFilter: videoFilter(s.exportProfile), videoFPS: s.fps, segments: segs,
                                                    skipRnnoise: skipRnnoise, injectNaN: injectNaN) {
            args += ["-filter_complex", g.graph] + g.maps.flatMap { ["-map", $0] } + videoCodecArgs(s.exportProfile, hardware: s.hardwareEncode)
            if g.maps.count > 1 { args += audio + audioTrackMetadata(Array(g.maps.dropFirst())) }
            outDur = segs.reduce(0) { $0 + $1.length }
        } else {
            args += copyVideo && videoSource != nil ? ["-c:v", "copy", "-movflags", "+faststart"]
                : videoArgs(s.exportProfile, hardware: s.hardwareEncode)
            args += ["-map", videoSource == nil ? "0:v:0" : "1:v:0"]
            if let g = filterGraph(hasSystem: rec.hasSystem, hasMic: rec.hasMic, s: s, micInput: micLabel,
                                   skipRnnoise: skipRnnoise, injectNaN: injectNaN) {
                args += ["-filter_complex", g.graph] + g.maps.flatMap { ["-map", $0] } + audio + audioTrackMetadata(g.maps)
            }
            if let a = rec.trimStart, a > 0 { args += ["-ss", fmt(a)]; outDur -= a }
            if let b = rec.trimEnd, b > 0, b < rec.duration { args += ["-to", fmt(b)]; outDur = b - (rec.trimStart ?? 0) }
        }
        return (args + [output], max(outDur, 0.1))
    }

    struct Output {
        var file: String
        var rnnoiseSkipped = false   // RNNoise was on but produced invalid audio, so the export ran without it
        var kept: [Segment] = []     // the raw parts in the export, in order
    }
    static let rnnoiseSkippedNote = "RNNoise skipped: it produced invalid audio"

    /// Runs ffmpeg and reports progress 0...1 using `-progress pipe:1`. Writes `final.partial.mp4`, renamed to `final.mp4` only on
    /// success, and the whole ffmpeg log to `process.log`. If RNNoise is on and the log shows NaN, runs once more without it.
    /// `speech`: the silences were looked for already (see `speech(rec:settings:micOverride:log:)`).
    static func run(rec: Recording, settings s: AppSettings, videoSource: URL? = nil, micOverride: URL? = nil, skipRnnoise: Bool = false,
                    copyVideo: Bool = false, speech: Speech? = nil,
                    onProgress: @escaping @Sendable (Double) -> Void) async throws -> Output {
        guard let ff = FFmpeg.path else { throw ProcessError.noFFmpeg }
        let log = rec.dir.appendingPathComponent("process.log")
        if speech == nil { try? FileManager.default.removeItem(at: log) }   // else it starts with the silence detection
        let rnnoise = !skipRnnoise && rec.hasMic && rnnoiseModel(s) != nil
        var injectNaN = false
        #if DEBUG
        // Dev check of the fallback: MACREC_FORCE_RNNOISE_NAN=1 makes the first run with arnndn produce NaN audio.
        injectNaN = rnnoise && ProcessInfo.processInfo.environment["MACREC_FORCE_RNNOISE_NAN"] != nil
        #endif
        var segments = if let speech { speech.segments }
            else { s.trimSilence ? await detectSpeech(ff: ff, rec: rec, s: s, micOverride: micOverride, log: log) : nil }
        var kept = segments.map { exportedLengths($0, fps: s.fps) }
            ?? [trimRange(duration: rec.duration, trimStart: rec.trimStart, trimEnd: rec.trimEnd)]
        var videoSource = videoSource, copyVideo = copyVideo
        // The live export's video with cuts (silences or the user's trim): cut it without encoding it all again. On any
        // trouble, the full export from the raw capture.
        let range = trimRange(duration: rec.duration, trimStart: rec.trimStart, trimEnd: rec.trimEnd)
        let trimmed = range.start > 0 || range.end < rec.duration
        if copyVideo, let live = videoSource, segments != nil || trimmed {
            do {
                let t0 = Date()
                let c = try await SmartCut.cut(rec: rec, video: live, keep: segments ?? [range], s: s) { p in onProgress(p * 0.5) }
                videoSource = c.url; segments = c.kept; kept = c.kept
                appendLog(String(format: "--- smart cut: %d kept part(s); the edges were encoded again, the rest copied (%.1f s) ---\n\n",
                                 c.kept.count, Date().timeIntervalSince(t0)), to: log)
            } catch {
                appendLog("--- smart cut failed (\(error.localizedDescription)); exporting it all ---\n\n", to: log)
                videoSource = nil; copyVideo = false
            }
        }
        let progressBase = copyVideo && (segments != nil || trimmed) ? 0.5 : 0.0
        let onProgress: @Sendable (Double) -> Void = { [onProgress] p in onProgress(progressBase + p * (1 - progressBase)) }
        do {
            return Output(file: try await runOnce(ff: ff, rec: rec, s: s, videoSource: videoSource, micOverride: micOverride,
                                                  segments: segments, skipRnnoise: !rnnoise, injectNaN: injectNaN, copyVideo: copyVideo, log: log, onProgress: onProgress),
                          kept: kept)
        } catch let e as FFmpegFailure where rnnoise && e.log.contains("NaN") {
            appendLog("\n--- ffmpeg produced NaN audio with RNNoise (arnndn); running once more without it ---\n\n", to: log)
            do {
                return Output(file: try await runOnce(ff: ff, rec: rec, s: s, videoSource: videoSource, micOverride: micOverride,
                                                      segments: segments, skipRnnoise: true, injectNaN: false, copyVideo: copyVideo, log: log, onProgress: onProgress),
                              rnnoiseSkipped: true, kept: kept)
            } catch let e as FFmpegFailure { throw ProcessError.failed(e.short) }
        } catch let e as FFmpegFailure { throw ProcessError.failed(e.short) }
    }

    private struct FFmpegFailure: Error { let log: String; let short: String }

    /// What ffmpeg's AAC encoder logs when its input has NaN samples. It stops encoding audio, but the video goes on.
    static let nanAudioError = "contains (near) NaN"

    /// Runs right after arnndn and turns NaN samples into silence. arnndn works in 10 ms blocks, and its output for
    /// the last, partial block is garbage (often NaN) when the audio doesn't end on a block boundary: one 10 ms
    /// block, which the denoise and loudness steps then spread until the AAC encoder rejects the whole export.
    /// The aresample after it (a no-op at 48 kHz) is needed: ffmpeg 9.1 crashes (SIGSEGV) when aeval's `c=same`
    /// meets the stereo aformat at the end of the chain without a format boundary in between.
    static let dropNaN = "aeval=exprs='if(isnan(val(ch)),0,val(ch))':c=same,aresample=48000"

    private static func runOnce(ff: String, rec: Recording, s: AppSettings, videoSource: URL?, micOverride: URL?, segments: [Segment]?,
                                skipRnnoise: Bool, injectNaN: Bool, copyVideo: Bool = false, log: URL,
                                onProgress: @escaping @Sendable (Double) -> Void) async throws -> String {
        let out = "final.mp4"
        let outURL = rec.dir.appendingPathComponent(out)
        let partURL = rec.dir.appendingPathComponent("final.partial.mp4")
        let fm = FileManager.default
        try? fm.removeItem(at: partURL)

        let built = exportArgs(rec: rec, s: s, videoSource: videoSource, micOverride: micOverride, segments: segments,
                               skipRnnoise: skipRnnoise, injectNaN: injectNaN, copyVideo: copyVideo, output: partURL.path)
        let args = ["-y", "-hide_banner", "-loglevel", "level+info", "-nostats", "-progress", "pipe:1"] + built.args
        let total = built.duration
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ff)
        p.arguments = args
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe; p.standardError = errPipe

        let errBox = LockedBuffer()
        let stoppedForNaN = StopOnce()
        errPipe.fileHandleForReading.readabilityHandler = { h in
            errBox.append(h.availableData)
            // The audio encoder gave up on NaN samples (RNNoise can make them). ffmpeg would still encode the whole
            // video before it fails, hours on a long recording, so stop it now: `run` tries again without RNNoise.
            if errBox.tailContains(Self.nanAudioError), stoppedForNaN.first() { p.terminate() }
        }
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
        let stopNote = stoppedForNaN.happened ? "\n--- stopped early: the audio encoder got NaN samples, so the rest wasn't encoded ---\n" : ""
        appendLog("$ \(commandLine(ff, args))\n\n\(stderr)\(stopNote)\nexit status \(p.terminationStatus)\n", to: log)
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

    static func appendLog(_ text: String, to url: URL) {
        let d = Data(text.utf8)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(d); try? h.close() }
        else { try? d.write(to: url) }
    }
}

final class LockedBuffer: @unchecked Sendable {
    private let l = NSLock(); private var d = Data()
    func append(_ x: Data) { l.lock(); d.append(x); l.unlock() }
    var data: Data { l.lock(); defer { l.unlock() }; return d }
    /// Whether the last `window` bytes contain `text` (a line can arrive split across two reads).
    func tailContains(_ text: String, window: Int = 512) -> Bool {
        l.lock(); defer { l.unlock() }
        return String(decoding: d.suffix(window), as: UTF8.self).contains(text)
    }
}

/// True for the first caller only.
final class StopOnce: @unchecked Sendable {
    private let l = NSLock(); private var done = false
    func first() -> Bool { l.lock(); defer { l.unlock() }; if done { return false }; done = true; return true }
    var happened: Bool { l.lock(); defer { l.unlock() }; return done }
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
