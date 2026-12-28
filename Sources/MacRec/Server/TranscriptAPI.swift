import Foundation

// Transcripts over the API (docs/api.md, "Transcripts").

struct TranscriptInfoDTO: Encodable, Sendable, Equatable {
    let status: String
    let progress: Double
    @Null var error: String?
    let languages: [String]
    let segmentCount: Int
    @Null var engine: String?

    init(_ t: TranscriptInfo) {
        status = t.status.rawValue; progress = min(max(t.progress, 0), 1); error = t.error
        languages = t.languages; segmentCount = t.segmentCount; engine = t.engine
    }
}

struct TranscriptDTO: Encodable, Sendable {
    struct Word: Encodable, Sendable { let start: Double; let end: Double; let text: String }
    struct Segment: Encodable, Sendable {
        let id: String
        let start: Double
        let end: Double
        let text: String
        let speaker: String
        @Null var language: String?
        @Null var confidence: Double?
        let words: [Word]
    }
    let engine: String
    @Null var model: String?
    let languages: [String]
    let createdAt: Date
    let edited: Bool
    let segments: [Segment]
    /// The raw parts the export kept, in order: lay them end to end to go from raw time to export time.
    @Null var exportKept: [Processor.Segment]?

    init(_ t: Transcript, exportKept: [Processor.Segment]? = nil) {
        engine = t.engine; model = t.model; languages = t.languages; createdAt = t.createdAt; edited = t.edited == true
        self.exportKept = exportKept
        segments = t.segments.map {
            Segment(id: $0.id, start: $0.start, end: $0.end, text: $0.text, speaker: $0.speaker.rawValue, language: $0.language,
                    confidence: $0.confidence, words: ($0.words ?? []).map { Word(start: $0.start, end: $0.end, text: $0.text) })
        }
    }
}

struct TranscriptionDTO: Encodable, Sendable {
    struct Language: Encodable, Sendable { let id: String; let name: String; let installed: Bool }
    let available: Bool
    @Null var reason: String?
    @Null var automatic: String?       // what "Automatic" means on this Mac
    let languages: [Language]
}

struct SearchDTO: Encodable, Sendable {
    struct Hit: Encodable, Sendable { let id: String; let at: Double; let snippet: String }
    let hits: [Hit]
}

extension Backend {
    static func transcription() async -> TranscriptionDTO {
        let a = Transcriber.availability
        guard a == .available else { return TranscriptionDTO(available: false, reason: a.reason, automatic: nil, languages: []) }
        let langs = await Transcriber.languages()
        return TranscriptionDTO(available: true, reason: nil, automatic: await Transcriber.resolveLanguage(nil),
                                languages: langs.map { .init(id: $0.id, name: $0.name, installed: $0.installed) })
    }

    static func transcript(_ id: String) throws -> TranscriptDTO {
        let r = try recording(id)
        guard let t = TranscriptStore.load(r) else {
            throw APIError(.not_found, "This recording has no transcript.", fix: "Transcribe it first.")
        }
        return TranscriptDTO(t, exportKept: exportKept(r))
    }

    /// The export's kept parts, whenever the player can show the export (on this Mac, or streamed from the cloud).
    static func exportKept(_ r: Recording) -> [Processor.Segment]? {
        guard r.hasFinalFile || r.isCloudOnly else { return nil }
        return TranscriptStore.exportTimeline(r)?.kept
    }

    struct TranscribeBody: Decodable { var language: String?; var tracks: String? }

    static func startTranscript(_ id: String, _ b: TranscribeBody) throws -> RecordingDTO {
        let r = try recording(id)
        if let why = Transcriber.availability.reason { throw APIError(.not_configured, why, fix: nil) }
        var tracks: TranscribeTracks?
        if let t = b.tracks {
            guard let v = TranscribeTracks(rawValue: t) else { throw SettingsMapping.bad("tracks", "must be \"both\", \"voice\" or \"system\"") }
            tracks = v
        }
        if let l = b.language, !SettingsMapping.isLanguageTag(l) { throw SettingsMapping.bad("language", "must be a language tag such as \"en-US\"") }
        guard r.hasRawFile else { throw APIError(.bad_request, "The raw capture isn't on this Mac, so it can't be transcribed.", fix: nil) }
        let which = tracks ?? store.s.transcribeTracks
        guard !Transcriber.tracks(hasSystem: r.hasSystem, hasMic: r.hasMic, which: which).isEmpty else {
            throw APIError(.bad_request, "This recording has no \(which == .system ? "system audio" : which == .voice ? "microphone audio" : "audio") to transcribe.", fix: nil)
        }
        guard FFmpeg.path != nil else { throw APIError(.not_configured, "ffmpeg isn't installed.", fix: "Install it with: brew install ffmpeg") }
        guard pipeline.transcribe(r.id, language: b.language, tracks: tracks) else { throw APIError.busy() }
        return try get(id)
    }

    struct SegmentEdit: Decodable { let id: String?; let start: Double; let end: Double; let text: String; let speaker: String }
    struct TranscriptEdit: Decodable { let segments: [SegmentEdit] }

    /// Replaces the segments with the edited ones. Word timings stay with a segment whose text and times didn't change.
    static func putTranscript(_ id: String, _ body: TranscriptEdit) throws -> TranscriptDTO {
        let r = try recording(id)
        guard var t = TranscriptStore.load(r) else {
            throw APIError(.not_found, "This recording has no transcript.", fix: "Transcribe it first.")
        }
        guard !pipeline.isBusy(r.id) else { throw APIError.busy() }
        let old = Dictionary(t.segments.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var segs: [Transcript.Segment] = []
        for (i, e) in body.segments.enumerated() {
            guard e.start.isFinite, e.end.isFinite, e.start >= 0, e.end > e.start else {
                throw SettingsMapping.bad("segments[\(i)]", "needs 0 ≤ start < end")
            }
            guard let who = Transcript.Speaker(rawValue: e.speaker) else {
                throw SettingsMapping.bad("segments[\(i)].speaker", "must be \"you\" or \"others\"")
            }
            let text = e.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count <= 2000 else { throw SettingsMapping.bad("segments[\(i)].text", "is too long (2000 characters at most)") }
            let prev = e.id.flatMap { old[$0] }
            let same = prev.map { $0.text == text && $0.start == e.start && $0.end == e.end } ?? false
            segs.append(.init(id: e.id ?? "e\(i + 1)", start: e.start, end: e.end, text: text, speaker: who,
                              language: prev?.language ?? t.languages.first, confidence: same ? prev?.confidence : nil,
                              words: same ? prev?.words : nil))
        }
        t.segments = segs.filter { !$0.text.isEmpty }.sorted { $0.start < $1.start }
        t.edited = true
        do { try TranscriptStore.save(t, for: r) }
        catch { throw APIError(.internal, "Couldn't save the transcript: \(error.localizedDescription)", fix: nil) }
        lib.update(r.id) { $0.transcript?.segmentCount = t.segments.count; $0.transcript?.error = nil }
        pipeline.transcriptChanged(r.id)
        return TranscriptDTO(t, exportKept: exportKept(r))
    }

    /// The captions as WebVTT for the player: `media` "final" (the export, mapped through its cuts) or "raw".
    static func captions(_ id: String, media: String?, language: String?) throws -> String {
        let r = try recording(id)
        guard let t = TranscriptStore.load(r) else { throw APIError(.not_found, "This recording has no transcript.", fix: nil) }
        let m = media ?? (r.hasFinalFile || r.isCloudOnly ? "final" : "raw")
        guard m == "final" || m == "raw" else { throw SettingsMapping.bad("media", "must be \"final\" or \"raw\"") }
        let lang = t.languages.count > 1 ? (language ?? t.languages.first) : nil
        guard let cues = TranscriptStore.cues(r, t, media: m, language: lang) else {
            throw APIError(.not_configured, TranscriptStore.exportAgain, fix: nil)
        }
        return Subtitles.vtt(cues)
    }

    static func search(_ q: String) -> SearchDTO {
        let hits = SearchIndex.shared.search(q, in: lib.items)
        return SearchDTO(hits: hits.map { .init(id: $0.id.apiID, at: $0.at, snippet: $0.snippet) })
    }
}

extension SettingsMapping {
    /// "en", "en-US", "zh-Hans-CN": letters and digits in parts of up to 8, joined by "-" (or "_").
    static func isLanguageTag(_ s: String) -> Bool {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false).flatMap { $0.split(separator: "_", omittingEmptySubsequences: false) }
        return !s.isEmpty && s.count <= 35 && parts.allSatisfy { !$0.isEmpty && $0.count <= 8 && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }
            && parts[0].count >= 2 && parts[0].allSatisfy(\.isLetter)
    }
}
