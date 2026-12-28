import Foundation

/// The transcript sidecar files in a recording's folder:
/// - `transcript.json`: the source of truth, in raw time;
/// - `transcript.<lang>.vtt` / `.srt`: made from it in export time, rewritten whenever the transcript or the export changes.
enum TranscriptStore {
    static func jsonURL(_ r: Recording) -> URL { r.dir.appendingPathComponent("transcript.json") }
    static func vttURL(_ r: Recording, _ lang: String) -> URL { r.dir.appendingPathComponent("transcript.\(lang).vtt") }
    static func srtURL(_ r: Recording, _ lang: String) -> URL { r.dir.appendingPathComponent("transcript.\(lang).srt") }

    static func load(_ r: Recording) -> Transcript? {
        guard let d = try? Data(contentsOf: jsonURL(r)) else { return nil }
        return try? decoder.decode(Transcript.self, from: d)
    }

    static func save(_ t: Transcript, for r: Recording) throws {
        try encoder.encode(t).write(to: jsonURL(r), options: .atomic)   // the search index sees the new date
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601; return e
    }()
    static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    /// The export's timeline: the parts it kept. An export made before they were stored has only the trim to go by,
    /// which is right unless silences were cut (its process.log says so); then it's unknown (nil) until it's exported
    /// again, rather than captions at the wrong times.
    static func exportTimeline(_ r: Recording) -> Timeline? {
        if let k = r.exportSegments, !k.isEmpty { return Timeline(kept: k) }
        if let log = try? String(contentsOf: r.logURL, encoding: .utf8), log.contains("--- trimming silences:") { return nil }
        return Timeline(kept: [Processor.trimRange(duration: r.duration, trimStart: r.trimStart, trimEnd: r.trimEnd)])
    }

    static let exportAgain = "Export again to line the captions up with the export: it was made by an older MacRec, with silences cut."

    /// Cues for the file the player shows: the export (mapped) or the raw capture (as recorded). Nil when the export's
    /// timeline is unknown.
    static func cues(_ r: Recording, _ t: Transcript, media: String, language: String?) -> [Cue]? {
        if media == "raw" {
            return Subtitles.cues(t, timeline: .identity(duration: max(r.duration, t.segments.map(\.end).max() ?? 0)), language: language)
        }
        return exportTimeline(r).map { Subtitles.cues(t, timeline: $0, language: language) }
    }

    /// Rewrites the `.vtt` / `.srt` files for the export (or, with no export, for the raw capture). Old languages'
    /// files are removed.
    static func writeSubtitleFiles(_ r: Recording) {
        let fm = FileManager.default
        let old = (try? fm.contentsOfDirectory(atPath: r.dir.path)) ?? []
        for f in old where f.hasPrefix("transcript.") && (f.hasSuffix(".vtt") || f.hasSuffix(".srt")) {
            try? fm.removeItem(at: r.dir.appendingPathComponent(f))
        }
        guard let t = load(r) else { return }
        let media = r.hasFinalFile ? "final" : "raw"
        for lang in t.languages {
            guard let c = cues(r, t, media: media, language: t.languages.count > 1 ? lang : nil) else { continue }
            try? Subtitles.vtt(c).write(to: vttURL(r, lang), atomically: true, encoding: .utf8)
            try? Subtitles.srt(c).write(to: srtURL(r, lang), atomically: true, encoding: .utf8)
        }
    }

    /// ISO 639-2 code for the MP4 track's language tag ("en-US" → "eng").
    static func iso639_2(_ bcp47: String) -> String {
        Locale(identifier: bcp47).language.languageCode?.identifier(.alpha3) ?? "und"
    }

    /// The ffmpeg arguments that copy `video` to `out` with one soft `mov_text` subtitle track per `.srt`.
    /// Existing subtitle tracks in `video` are dropped, so running it again replaces them.
    static func embedArgs(video: String, subtitles: [(path: String, language: String)], out: String) -> [String] {
        var args = ["-y", "-hide_banner", "-loglevel", "error", "-i", video]
        for s in subtitles { args += ["-i", s.path] }
        args += ["-map", "0:v", "-map", "0:a?"]
        for i in subtitles.indices { args += ["-map", "\(i + 1):0"] }
        args += ["-c", "copy", "-c:s", "mov_text"]
        for (i, s) in subtitles.enumerated() {
            let name = Locale.current.localizedString(forIdentifier: s.language) ?? s.language
            args += ["-metadata:s:s:\(i)", "language=\(iso639_2(s.language))", "-metadata:s:s:\(i)", "title=\(name)",
                     "-metadata:s:s:\(i)", "handler_name=\(name)"]
        }
        return args + ["-movflags", "+faststart", out]
    }

    /// Puts the transcript into the export as soft subtitles (a copy, so it's quick). Does nothing without an MP4
    /// export or a transcript. The export is replaced only if ffmpeg succeeds.
    static func embed(_ r: Recording) async throws {
        guard let final = r.processedURL, r.hasFinalFile, final.pathExtension.lowercased() == "mp4",
              let t = load(r), !t.segments.isEmpty, let ff = FFmpeg.path else { return }
        guard exportTimeline(r) != nil else { throw ProcessError.failed(exportAgain) }
        writeSubtitleFiles(r)
        let subs = t.languages.map { (srtURL(r, $0).path, $0) }.filter { FileManager.default.fileExists(atPath: $0.0) }
        guard !subs.isEmpty else { return }
        let part = r.dir.appendingPathComponent("final.subs.partial.mp4")
        try? FileManager.default.removeItem(at: part)
        let (status, err) = await FFmpeg.run(ff, embedArgs(video: final.path, subtitles: subs.map { ($0.0, $0.1) }, out: part.path))
        guard status == 0 else {
            try? FileManager.default.removeItem(at: part)
            throw ProcessError.failed("Couldn't add the subtitles to the export: \(err.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300))")
        }
        _ = try FileManager.default.replaceItemAt(final, withItemAt: part)
    }
}

/// Transcript text for the library's search, read from `transcript.json` when first needed and kept until it changes.
@MainActor
final class SearchIndex {
    static let shared = SearchIndex()
    private var cache: [UUID: (stamp: Date, transcript: Transcript)] = [:]

    struct Hit: Sendable { let id: UUID; let at: Double; let snippet: String }

    func search(_ q: String, in items: [Recording]) -> [Hit] {
        items.compactMap { r in
            guard r.transcript?.status == .done, let t = transcript(r), let m = TranscriptSearch.match(t, query: q) else { return nil }
            return Hit(id: r.id, at: m.at, snippet: m.snippet)
        }
    }

    private func transcript(_ r: Recording) -> Transcript? {
        let url = TranscriptStore.jsonURL(r)
        guard let stamp = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else {
            cache[r.id] = nil; return nil
        }
        if let c = cache[r.id], c.stamp == stamp { return c.transcript }
        guard let t = TranscriptStore.load(r) else { return nil }
        cache[r.id] = (stamp, t)
        return t
    }
}
