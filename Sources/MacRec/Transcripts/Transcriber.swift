import Foundation
import AVFoundation
import Speech

/// Speech to text with Apple's on-device engine (`SpeechAnalyzer` + `SpeechTranscriber`, macOS 26 and newer).
/// MacRec runs on macOS 15; there, `Transcriber.availability` says why it can't, and nothing else here is called.
enum Transcriber {
    enum Availability: Equatable, Sendable {
        case available
        case needsNewerMacOS
        case unavailable(String)

        var reason: String? {
            switch self {
            case .available: return nil
            case .needsNewerMacOS: return "Transcripts need macOS 26 or newer."
            case .unavailable(let why): return why
            }
        }
    }

    static var availability: Availability {
        guard #available(macOS 26, *) else { return .needsNewerMacOS }
        return SpeechTranscriber.isAvailable ? .available : .unavailable("Speech recognition isn't available on this Mac.")
    }

    struct Language: Sendable, Equatable {
        let id: String         // BCP-47, e.g. "en-US"
        let name: String
        let installed: Bool
    }

    /// The languages the engine knows, with whether each one's model is on this Mac already.
    static func languages() async -> [Language] {
        guard #available(macOS 26, *), SpeechTranscriber.isAvailable else { return [] }
        let installed = Set(await SpeechTranscriber.installedLocales.map { bcp47($0) })
        let all = await SpeechTranscriber.supportedLocales.map { bcp47($0) }
        let names = Locale.current
        return Set(all).sorted().map { id in
            Language(id: id, name: names.localizedString(forIdentifier: id) ?? id, installed: installed.contains(id))
        }.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    static func bcp47(_ l: Locale) -> String { l.identifier(.bcp47) }

    /// The language to transcribe in: the one chosen in Settings, or the Mac's own when "Automatic" (the engine can't
    /// detect it). Nil when the engine doesn't know it.
    static func resolveLanguage(_ chosen: String?) async -> String? {
        guard #available(macOS 26, *) else { return nil }
        let want = Locale(identifier: chosen ?? Locale.current.identifier)
        if let l = await SpeechTranscriber.supportedLocale(equivalentTo: want) { return bcp47(l) }
        if chosen == nil { return await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")).map(bcp47) }
        return nil
    }

    enum Failure: LocalizedError {
        case unavailable(String), unsupportedLanguage(String), noAudio, extract(String)
        var errorDescription: String? {
            switch self {
            case .unavailable(let why): return why
            case .unsupportedLanguage(let l): return "Apple's speech engine doesn't support \(Locale.current.localizedString(forIdentifier: l) ?? l)."
            case .noAudio: return "This recording has no audio to transcribe."
            case .extract(let why): return "Couldn't read the audio: \(why)"
            }
        }
    }

    /// Downloads the language's model if macOS doesn't have it yet. `progress` gets 0...1.
    static func installModel(language: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard #available(macOS 26, *) else { throw Failure.unavailable(Availability.needsNewerMacOS.reason!) }
        let t = SpeechTranscriber(locale: Locale(identifier: language), preset: .transcription)
        guard let req = try await AssetInventory.assetInstallationRequest(supporting: [t]) else { return }
        let watch = req.progress.observe(\.fractionCompleted, options: [.initial, .new]) { p, _ in progress(p.fractionCompleted) }
        defer { watch.invalidate() }
        try await req.downloadAndInstall()
    }

    struct Track: Sendable {
        let index: Int            // audio stream index in raw.mov (0:a:N)
        let speaker: Transcript.Speaker
    }

    /// The raw recording's audio tracks to transcribe: system audio is the first track when there is one, the
    /// microphone the next (a live-cleaned mic, if any, comes last and is left out).
    static func tracks(hasSystem: Bool, hasMic: Bool, which: TranscribeTracks) -> [Track] {
        var out: [Track] = []
        if hasMic, which != .system { out.append(Track(index: hasSystem ? 1 : 0, speaker: .you)) }
        if hasSystem, which != .voice { out.append(Track(index: 0, speaker: .others)) }
        return out
    }

    /// Transcribes the chosen tracks of `raw` (each pulled out with ffmpeg as 16 kHz mono) and merges them in time.
    /// `progress` gets 0...1 across all tracks.
    static func transcribe(raw: URL, tracks: [Track], language: String, workDir: URL,
                           progress: @escaping @Sendable (Double) -> Void) async throws -> Transcript {
        guard #available(macOS 26, *) else { throw Failure.unavailable(Availability.needsNewerMacOS.reason!) }
        guard !tracks.isEmpty else { throw Failure.noAudio }
        var segments: [Transcript.Segment] = []
        for (i, tr) in tracks.enumerated() {
            try Task.checkCancellation()
            let wav = workDir.appendingPathComponent("transcribe-\(tr.index).wav")
            defer { try? FileManager.default.removeItem(at: wav) }
            try await extract(raw: raw, stream: tr.index, to: wav)
            let base = Double(i) / Double(tracks.count), span = 1 / Double(tracks.count)
            let found = try await AppleEngine.run(file: wav, language: language, speaker: tr.speaker) { p in progress(base + p * span) }
            segments += found
        }
        segments.sort { $0.start < $1.start }
        for i in segments.indices { segments[i].id = "s\(i + 1)" }
        return Transcript(engine: "apple", model: "SpeechTranscriber", languages: [language], createdAt: Date(), segments: segments)
    }

    /// One audio stream of the recording as a 16 kHz mono WAV, padded at the start so its time matches the video's.
    static func extract(raw: URL, stream: Int, to out: URL) async throws {
        guard let ff = FFmpeg.path else { throw ProcessError.noFFmpeg }
        let args = ["-y", "-hide_banner", "-loglevel", "error", "-i", raw.path, "-map", "0:a:\(stream)",
                    "-af", "aresample=async=1:first_pts=0", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", out.path]
        let (status, err) = await FFmpeg.run(ff, args)
        guard status == 0 else { throw Failure.extract(err.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300).description) }
    }
}

/// How to show the transcribed tracks in Settings and the API.
enum TranscribeTracks: String, Codable, CaseIterable, Sendable {
    case both, voice, system
}

@available(macOS 26, *)
private enum AppleEngine {
    static func run(file: URL, language: String, speaker: Transcript.Speaker,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> [Transcript.Segment] {
        let audio = try AVAudioFile(forReading: file)
        let total = Double(audio.length) / audio.processingFormat.sampleRate
        let t = SpeechTranscriber(locale: Locale(identifier: language), transcriptionOptions: [], reportingOptions: [],
                                  attributeOptions: [.audioTimeRange, .transcriptionConfidence])
        if let req = try await AssetInventory.assetInstallationRequest(supporting: [t]) { try await req.downloadAndInstall() }
        let reader = Task { () -> [Transcript.Segment] in
            var out: [Transcript.Segment] = []
            for try await r in t.results {
                let text = String(r.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                var words: [Transcript.Word] = []
                var conf: [Double] = []
                for run in r.text.runs {
                    let w = String(r.text[run.range].characters)
                    if let tr = run.audioTimeRange, !w.trimmingCharacters(in: .whitespaces).isEmpty {
                        words.append(.init(start: tr.start.seconds, end: tr.end.seconds, text: w.trimmingCharacters(in: .whitespaces)))
                    }
                    if let c = run.transcriptionConfidence { conf.append(c) }
                }
                let end = r.range.end.seconds
                if total > 0 { progress(min(0.99, end / total)) }
                out.append(.init(id: "", start: r.range.start.seconds, end: end, text: text, speaker: speaker, language: language,
                                 confidence: conf.isEmpty ? nil : conf.reduce(0, +) / Double(conf.count), words: words.isEmpty ? nil : words))
            }
            return out
        }
        let analyzer = SpeechAnalyzer(modules: [t])
        do {
            if let last = try await analyzer.analyzeSequence(from: audio) { try await analyzer.finalizeAndFinish(through: last) }
            else { await analyzer.cancelAndFinishNow() }
        } catch {
            await analyzer.cancelAndFinishNow()
            reader.cancel()
            throw error
        }
        return try await withTaskCancellationHandler {
            try await reader.value
        } onCancel: { reader.cancel() }
    }
}

extension FFmpeg {
    /// Runs ffmpeg to the end; returns its exit status and stderr.
    static func run(_ ff: String, _ args: [String]) async -> (Int32, String) {
        await withCheckedContinuation { (c: CheckedContinuation<(Int32, String), Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: ff)
                p.arguments = args
                let err = Pipe()
                p.standardOutput = FileHandle.nullDevice; p.standardError = err
                do { try p.run() } catch { c.resume(returning: (-1, "\(error)")); return }
                let d = err.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                c.resume(returning: (p.terminationStatus, String(decoding: d, as: UTF8.self)))
            }
        }
    }
}
