import Foundation
import AVFoundation
import CoreMedia
import Speech
import Combine

/// Live captions while recording (macOS 26+): the recording's mic (and system audio, as the transcript settings
/// say) goes to Apple's on-device speech engine as it's captured, and the HUD shows the last lines. The result is
/// kept as `transcript.live.json` in the recording's folder, in raw-recording time; after the recording, the
/// transcript made from the raw file replaces it, or it becomes `transcript.json` (`TranscriptStore.handOver`).
///
/// It runs only while capturing: the engine sends no audio during the countdown or while paused.
@MainActor
final class LiveCaptions: ObservableObject {
    static let shared = LiveCaptions()

    /// Whether this Mac can do it at all (macOS 26 with the speech engine). Before that, the switches are hidden.
    static let available = Transcriber.availability == .available

    enum Model: Equatable {
        case unknown
        case checking
        case downloading(Double)   // 0...1
        case ready(String)         // the language, BCP-47
        case failed(String)
    }

    /// The speech model for the chosen language: checked, and downloaded if needed, when captions are turned on or a
    /// recording starts with them on.
    @Published private(set) var model: Model = .unknown
    /// The caption strip under the HUD's controls is open. Remembered.
    @Published var expanded: Bool { didSet { Profile.defaults.set(expanded, forKey: Self.expandedKey) } }
    /// The analyzers are running (captions on, during a recording, model ready).
    @Published private(set) var running = false
    /// The last lines, for the HUD.
    @Published private(set) var lines: [LiveTranscript.Line] = []

    private static let expandedKey = "macrec.hudCaptionsOpen"
    private let store = SettingsStore.shared

    var isOn: Bool { store.s.liveCaptions }

    private var settingWatch: AnyCancellable?

    private init() {
        expanded = Profile.defaults.object(forKey: Self.expandedKey) as? Bool ?? true
        // However the setting changes (the panel, the HUD, the API), captions follow it, also mid-recording.
        settingWatch = store.$s.map(\.liveCaptions).removeDuplicates().dropFirst()
            .sink { on in DispatchQueue.main.async { MainActor.assumeIsolated { LiveCaptions.shared.follow(on) } } }
    }

    // MARK: The recording

    private struct Session {
        var dir: URL
        var hasMic: Bool
        var hasSystem: Bool
        weak var engine: RecordingEngine?
    }
    private var session: Session?
    private var text = LiveTranscript()
    private var language: String?
    private var analyzers: [AnyObject] = []   // [TrackAnalyzer] on macOS 26
    private var startTask: Task<Void, Never>?
    private var generation = 0
    private var saveWork: DispatchWorkItem?
    private var prepareTask: Task<String?, Never>?

    /// The recording's capture started. Captions start too if they're on.
    func begin(dir: URL, engine: RecordingEngine) {
        session = Session(dir: dir, hasMic: engine.hasMicTrack, hasSystem: engine.hasSystemTrack, engine: engine)
        text = LiveTranscript()
        language = nil
        lines = []
        if isOn { startAnalyzers() }
    }

    /// The recording stopped: the analyzers finish what they heard, and `transcript.live.json` is written.
    func end() async {
        await stopAnalyzers()
        saveNow()
        session = nil
        lines = []
    }

    /// The CC switch (panel, HUD, Settings). Mid-recording it starts or stops the captions; what was heard stays.
    func setOn(_ on: Bool) { store.s.liveCaptions = on }

    private func follow(_ on: Bool) {
        guard Self.available else { return }
        if on {
            if session != nil { startAnalyzers() } else { prepare() }
        } else if session != nil {
            Task { await stopAnalyzers(); saveNow() }
        }
    }

    func toggleExpanded() { expanded.toggle() }

    /// Checks the speech model for the chosen language and downloads it if it's missing, so the first recording with
    /// captions doesn't wait for it. Returns the language when it's ready.
    @discardableResult
    func prepare() -> Task<String?, Never> {
        if let t = prepareTask { return t }
        let want = store.s.transcribeLanguage
        let t = Task { @MainActor [weak self] () -> String? in
            guard let self else { return nil }
            defer { self.prepareTask = nil }
            if let why = Transcriber.availability.reason { self.model = .failed(why); return nil }
            if case .ready(let l) = self.model, l == (await Transcriber.resolveLanguage(want)) { return l }
            self.model = .checking
            guard let lang = await Transcriber.resolveLanguage(want) else {
                self.model = .failed(Transcriber.Failure.unsupportedLanguage(want ?? Locale.current.identifier).localizedDescription)
                return nil
            }
            do {
                try await Transcriber.installModel(language: lang) { p in
                    Task { @MainActor in
                        let me = LiveCaptions.shared
                        guard p < 1, me.prepareTask != nil else { return }
                        me.model = .downloading(p)
                    }
                }
                self.model = .ready(lang)
                return lang
            } catch {
                self.model = .failed("Couldn't download the speech model: \(error.localizedDescription)")
                return nil
            }
        }
        prepareTask = t
        return t
    }

    /// The text for the strip when there are no lines yet, or nil.
    var statusText: String? {
        switch model {
        case .downloading(let p): return "Downloading the speech model… \(Int((p * 100).rounded()))%"
        case .checking: return running ? nil : "Getting the speech model ready…"
        case .failed(let why): return why
        case .unknown, .ready: break
        }
        if !isOn { return "Captions are off" }
        if RecorderController.shared.state == .paused { return "Paused" }
        return lines.isEmpty ? (running ? "Listening…" : "Starting captions…") : nil
    }

    // MARK: Analyzers

    private func startAnalyzers() {
        guard #available(macOS 26, *), let s = session, !running, startTask == nil else { return }
        generation += 1
        let gen = generation
        let which = store.s.transcribeTracks
        var tracks: [Transcript.Speaker] = []
        if s.hasMic, which != .system { tracks.append(.you) }
        if s.hasSystem, which != .voice { tracks.append(.others) }
        guard !tracks.isEmpty else {
            model = .failed(s.hasMic || s.hasSystem ? "The transcript settings leave out this recording's audio." : "This recording has no audio.")
            return
        }
        text.speakers = Set(tracks)
        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if gen == self.generation { self.startTask = nil } }
            guard let lang = await self.prepare().value, gen == self.generation, self.session != nil, self.isOn else { return }
            self.language = lang
            var made: [TrackAnalyzer] = []
            for who in tracks {
                do {
                    made.append(try await TrackAnalyzer.start(speaker: who, language: lang) { [weak self] r in self?.heard(r) })
                } catch {
                    self.model = .failed("Captions couldn't start: \(error.localizedDescription)")
                }
            }
            guard gen == self.generation, self.session != nil, self.isOn else {
                for a in made { await a.finish() }
                return
            }
            self.analyzers = made
            self.running = !made.isEmpty
            let byWho = Dictionary(uniqueKeysWithValues: made.map { ($0.speaker, $0) })
            self.session?.engine?.setAudioTap { who, sb in byWho[who]?.feed(sb) }
        }
    }

    private func stopAnalyzers() async {
        generation += 1
        startTask?.cancel(); startTask = nil
        session?.engine?.setAudioTap(nil)
        let list = analyzers
        analyzers = []
        running = false
        if #available(macOS 26, *) {
            for case let a as TrackAnalyzer in list { await a.finish() }
        }
        lines = text.lines()
    }

    private func heard(_ r: LiveHeard) {
        // Late results from analyzers that were stopped still count: they finish what they heard.
        text.apply(speaker: r.speaker, text: r.text, start: r.start, end: r.end, isFinal: r.isFinal,
                   language: language, words: r.words)
        lines = text.lines()
        if r.isFinal { scheduleSave() }
    }

    // MARK: Saving

    private func scheduleSave() {
        guard saveWork == nil else { return }
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.saveWork = nil; self?.saveNow() } }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: w)
    }

    private func saveNow() {
        saveWork?.cancel(); saveWork = nil
        guard let dir = session?.dir, let lang = language, !text.isEmpty else { return }
        do { try TranscriptStore.saveLive(text.transcript(language: lang), dir: dir) }
        catch { NSLog("MacRec: couldn't save the live captions: \(error.localizedDescription)") }
    }
}

/// Start times for the converted audio. The resampler doesn't hand back exactly as many frames as it was given
/// each time, so the input buffers' own times would make the output overlap, which the analyzer refuses. Each
/// output buffer starts where the last one ended, unless the input jumped ahead (a muted mic sends nothing): then
/// it starts at the input's time.
/// Counted in whole frames at the output rate, so rounding can't make two buffers overlap either.
struct AudioClock: Equatable, Sendable {
    private(set) var next: Int64?   // the frame the next buffer starts at
    static let gap = 0.05           // seconds ahead of where the audio was that count as a gap

    /// The start frame for `frames` frames of output whose input started at `inputStart` seconds.
    mutating func place(_ inputStart: Double, frames: Int, rate: Double) -> Int64 {
        let input = Int64((max(0, inputStart) * rate).rounded(.up))
        var t = next ?? input
        if input > t + Int64(Self.gap * rate) { t = input }
        next = t + Int64(frames)
        return t
    }
}

/// One result from a track's analyzer, in raw-recording seconds.
struct LiveHeard: Sendable {
    var speaker: Transcript.Speaker
    var text: String
    var start: Double
    var end: Double
    var isFinal: Bool
    var words: [Transcript.Word]?
}

/// One audio track's analyzer. `feed` is called on the capture queue with the engine's retimed buffers, whose times
/// are the raw file's; they go to the analyzer with those times, so its results are in raw-recording time.
@available(macOS 26, *)
final class TrackAnalyzer: @unchecked Sendable {
    let speaker: Transcript.Speaker
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let format: AVAudioFormat
    private var converter: AVAudioConverter?   // these two: touched only on the capture queue
    private var clock = AudioClock()
    private var reader: Task<Void, Never>?

    private init(speaker: Transcript.Speaker, analyzer: SpeechAnalyzer, input: AsyncStream<AnalyzerInput>.Continuation, format: AVAudioFormat) {
        self.speaker = speaker; self.analyzer = analyzer; self.input = input; self.format = format
    }

    static func start(speaker: Transcript.Speaker, language: String,
                      onResult: @escaping @MainActor (LiveHeard) -> Void) async throws -> TrackAnalyzer {
        let t = SpeechTranscriber(locale: Locale(identifier: language), transcriptionOptions: [],
                                  reportingOptions: [.volatileResults, .fastResults], attributeOptions: [.audioTimeRange])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else {
            throw Transcriber.Failure.unavailable("The speech engine has no audio format to take.")
        }
        let analyzer = SpeechAnalyzer(modules: [t])
        try await analyzer.prepareToAnalyze(in: format)
        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(200))
        let a = TrackAnalyzer(speaker: speaker, analyzer: analyzer, input: cont, format: format)
        a.reader = Task {
            do {
                for try await r in t.results {
                    var words: [Transcript.Word] = []
                    if r.isFinal {
                        for run in r.text.runs {
                            let w = String(r.text[run.range].characters).trimmingCharacters(in: .whitespaces)
                            if let tr = run.audioTimeRange, !w.isEmpty { words.append(.init(start: tr.start.seconds, end: tr.end.seconds, text: w)) }
                        }
                    }
                    // Delivered before the next is read, so once `finish` returns, every result has been applied.
                    let heard = LiveHeard(speaker: speaker, text: String(r.text.characters), start: r.range.start.seconds,
                                          end: r.range.end.seconds, isFinal: r.isFinal, words: words.isEmpty ? nil : words)
                    await MainActor.run { onResult(heard) }
                }
            } catch {
                NSLog("MacRec: live captions stopped: \(error.localizedDescription)")
            }
        }
        try await analyzer.start(inputSequence: stream)
        return a
    }

    /// One buffer from the capture queue, converted to the analyzer's format and passed on with its raw time.
    func feed(_ sb: CMSampleBuffer) {
        guard let src = Self.pcm(sb) else { return }
        feed(src, at: sb.presentationTimeStamp)
    }

    /// PCM audio that starts at raw time `start`. Calls must come from one queue at a time, in time order.
    func feed(_ src: AVAudioPCMBuffer, at start: CMTime) {
        if converter == nil || converter?.inputFormat != src.format { converter = AVAudioConverter(from: src.format, to: format) }
        guard let conv = converter else { return }
        let cap = AVAudioFrameCount(Double(src.frameLength) * format.sampleRate / src.format.sampleRate) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: cap) else { return }
        var given = false
        var err: NSError?
        let status = conv.convert(to: out, error: &err) { _, s in
            if given { s.pointee = .noDataNow; return nil }
            given = true; s.pointee = .haveData; return src
        }
        guard status != .error, out.frameLength > 0 else { return }
        let at = clock.place(start.seconds, frames: Int(out.frameLength), rate: format.sampleRate)
        input.yield(AnalyzerInput(buffer: out, bufferStartTime: CMTime(value: at, timescale: CMTimeScale(format.sampleRate))))
    }

    /// Finishes what it heard (its last lines become final), then stops.
    func finish() async {
        input.finish()
        do { try await analyzer.finalizeAndFinishThroughEndOfInput() } catch { await analyzer.cancelAndFinishNow() }
        await reader?.value
    }

    /// The sample buffer's audio as a PCM buffer in its own format.
    static func pcm(_ sb: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let fd = sb.formatDescription, CMAudioFormatDescriptionGetStreamBasicDescription(fd) != nil else { return nil }
        let fmt = AVAudioFormat(cmAudioFormatDescription: fd)
        let n = sb.numSamples
        guard n > 0, let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)) else { return nil }
        buf.frameLength = AVAudioFrameCount(n)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(n), into: buf.mutableAudioBufferList) == noErr else { return nil }
        return buf
    }
}
