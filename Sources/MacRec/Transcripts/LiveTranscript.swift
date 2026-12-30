import Foundation

/// What the live captions heard so far, built from the speech engine's results as they come: settled lines
/// (`final`) and, per speaker, the line still being spoken (`volatile`, replaced by every new result until it
/// settles). Times are raw-recording seconds, as in `transcript.json`. No Speech framework here, so it's testable.
struct LiveTranscript: Equatable, Sendable {
    private(set) var final: [Transcript.Segment] = []
    private(set) var volatile: [Transcript.Speaker: Transcript.Segment] = [:]
    /// The speakers being transcribed: with more than one, the captions say who's speaking.
    var speakers: Set<Transcript.Speaker> = [.you]

    /// One result from the engine. A final one settles the speaker's current line; a volatile one replaces it.
    /// Empty text clears the line being spoken (the engine took it back).
    mutating func apply(speaker: Transcript.Speaker, text: String, start: Double, end: Double, isFinal: Bool,
                        language: String?, words: [Transcript.Word]? = nil) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, end.isFinite, start.isFinite else {
            if isFinal || t.isEmpty { volatile[speaker] = nil }
            return
        }
        let seg = Transcript.Segment(id: "", start: max(0, start), end: max(start, end), text: t, speaker: speaker,
                                     language: language, confidence: nil, words: words?.isEmpty == true ? nil : words)
        if isFinal {
            final.append(seg)
            volatile[speaker] = nil
        } else {
            volatile[speaker] = seg
        }
    }

    /// Everything so far as a transcript (the lines still being spoken included), in time order, ids s1, s2…
    func transcript(language: String, createdAt: Date = Date()) -> Transcript {
        var segs = (final + volatile.values).sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        for i in segs.indices { segs[i].id = "s\(i + 1)" }
        return Transcript(engine: "apple", model: LiveTranscript.model, languages: [language], createdAt: createdAt, segments: segs)
    }

    static let model = "SpeechTranscriber (live)"

    struct Line: Equatable, Identifiable, Sendable {
        var id: String           // stable while a line is being spoken, so the HUD updates it in place
        var speaker: Transcript.Speaker?   // nil when only one track is transcribed
        var text: String
        var settled: Bool
    }

    /// The last `count` lines for the HUD, oldest first: the settled ones and the ones being spoken, by start time.
    func lines(_ count: Int = 2) -> [Line] {
        let label = speakers.count > 1
        var all: [(Transcript.Segment, Bool, String)] = final.enumerated().map { ($0.element, true, "f\($0.offset)") }
        for (who, seg) in volatile { all.append((seg, false, "v-\(who.rawValue)-\(final.count)")) }
        all.sort { ($0.0.start, $0.1 ? 0 : 1) < ($1.0.start, $1.1 ? 0 : 1) }
        return all.suffix(count).map { Line(id: $0.2, speaker: label ? $0.0.speaker : nil, text: $0.0.text, settled: $0.1) }
    }

    var isEmpty: Bool { final.isEmpty && volatile.isEmpty }
}

// MARK: The live result on disk, and its hand-over after the recording

extension TranscriptStore {
    static let liveName = "transcript.live.json"
    static func liveURL(dir: URL) -> URL { dir.appendingPathComponent(liveName) }
    static func liveURL(_ r: Recording) -> URL { liveURL(dir: r.dir) }

    static func saveLive(_ t: Transcript, dir: URL) throws {
        try encoder.encode(t).write(to: liveURL(dir: dir), options: .atomic)
    }

    static func loadLive(_ r: Recording) -> Transcript? {
        guard let d = try? Data(contentsOf: liveURL(r)) else { return nil }
        return try? decoder.decode(Transcript.self, from: d)
    }

    /// What happens to `transcript.live.json` once a recording is done.
    enum HandOver: Equatable {
        case none            // no live captions were kept
        case waitForFinal    // the transcript made after the recording replaces it (see `finalSaved`)
        case promote         // it becomes `transcript.json`
    }

    /// The transcript after the recording wins when it will run. Otherwise the live one is used, if there is one and
    /// the recording has no transcript yet.
    static func handOver(_ r: Recording, transcribeAfter: Bool) -> HandOver {
        guard FileManager.default.fileExists(atPath: liveURL(r).path) else { return .none }
        if transcribeAfter { return .waitForFinal }
        return FileManager.default.fileExists(atPath: jsonURL(r).path) ? .none : .promote
    }

    /// The live transcript becomes `transcript.json` (raw time, so it maps through the export's timeline like any
    /// other). Returns it, or nil when there's none, or it's empty (then it's just removed).
    @discardableResult
    static func promoteLive(_ r: Recording) throws -> Transcript? {
        guard let live = loadLive(r) else { try? FileManager.default.removeItem(at: liveURL(r)); return nil }
        guard !live.segments.isEmpty else { try? FileManager.default.removeItem(at: liveURL(r)); return nil }
        try save(live, for: r)
        try? FileManager.default.removeItem(at: liveURL(r))
        return live
    }

    /// What stands in for a transcript that wasn't made (it failed, or was cancelled with the export before it ran).
    enum Fallback: Equatable {
        case earlier(Transcript)   // the recording already had one: it stays
        case live(Transcript)      // the live captions, now `transcript.json`
        case none
    }

    /// The transcript the recording already has, or else the live captions, promoted. Never both: live captions
    /// don't replace a transcript.
    static func fallback(_ r: Recording) -> Fallback {
        if let old = load(r) { return .earlier(old) }
        if let live = try? promoteLive(r) { return .live(live) }
        return .none
    }

    /// The transcript made after the recording was saved: the live one is no longer needed.
    static func finalSaved(_ r: Recording) {
        try? FileManager.default.removeItem(at: liveURL(r))
    }
}
