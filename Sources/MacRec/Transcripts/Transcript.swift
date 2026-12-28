import Foundation

/// `transcript.json` in a recording's folder: what was said, in raw-recording time. It is the source of truth; the
/// `.vtt` / `.srt` files and the subtitle track in the export are made from it, mapped to export time (`Timeline`).
struct Transcript: Codable, Equatable, Sendable {
    var version = 1
    var engine: String                 // "apple"
    var model: String?
    var languages: [String]            // BCP-47, e.g. "en-US"
    var createdAt: Date
    var edited: Bool?                  // true once the user changed it
    var segments: [Segment]

    struct Segment: Codable, Equatable, Sendable {
        var id: String
        var start: Double              // raw seconds
        var end: Double
        var text: String
        var speaker: Speaker
        var language: String?
        var confidence: Double?
        var words: [Word]?
    }

    struct Word: Codable, Equatable, Sendable {
        var start: Double
        var end: Double
        var text: String
    }

    enum Speaker: String, Codable, Sendable, CaseIterable {
        case you, others
        var label: String { self == .you ? "You" : "Others" }
    }

    /// All the text, for search.
    var plainText: String { segments.map(\.text).joined(separator: " ") }
}

/// What the library keeps about a recording's transcript (the text stays in `transcript.json`).
struct TranscriptInfo: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        case queued, downloading, transcribing, done, failed
    }
    var status: Status
    var progress: Double = 0
    var error: String?
    var languages: [String] = []
    var segmentCount = 0
    var engine: String?
}

// MARK: Raw time ↔ export time

/// The parts of the raw recording that the export kept, in order (the user's trim, minus cut silences). Raw time maps
/// to export time by laying the kept parts end to end.
struct Timeline: Equatable, Sendable {
    let kept: [Processor.Segment]

    /// The whole recording, untouched (what the raw capture plays).
    static func identity(duration: Double) -> Timeline { Timeline(kept: [.init(start: 0, end: max(duration, 0))]) }

    /// Where raw time `t` is in the export, or nil when that moment was cut.
    func toExport(_ t: Double) -> Double? {
        var offset = 0.0
        for k in kept {
            if t >= k.start && t <= k.end { return offset + (t - k.start) }
            offset += k.length
        }
        return nil
    }

    /// Where export time `t` comes from in the raw recording.
    func toRaw(_ t: Double) -> Double {
        var offset = 0.0
        for k in kept {
            if t <= offset + k.length { return k.start + max(0, t - offset) }
            offset += k.length
        }
        return kept.last?.end ?? t
    }

    /// A raw span in export time: from where its first kept moment lands to where its last one does. Nil when all of it
    /// was cut. A span across a cut stays one span (the cut closes up in the export).
    func mapRange(_ start: Double, _ end: Double) -> (start: Double, end: Double)? {
        var first: Double?, last: Double?
        var offset = 0.0
        for k in kept {
            let a = max(start, k.start), b = min(end, k.end)
            if b > a {
                if first == nil { first = offset + (a - k.start) }
                last = offset + (b - k.start)
            }
            offset += k.length
        }
        guard let f = first, let l = last, l - f > 0.01 else { return nil }
        return (f, l)
    }

    var duration: Double { kept.reduce(0) { $0 + $1.length } }
}

// MARK: Cues and subtitle files

/// One subtitle cue, in the time of the file it belongs to.
struct Cue: Equatable, Sendable {
    var start: Double
    var end: Double
    var text: String
}

enum Subtitles {
    /// The transcript's segments as cues on `timeline`: cut parts dropped, long segments split so a cue stays
    /// readable, and "You:" / "Others:" in front when both spoke. Within one speaker a cue ends where their next one
    /// starts. When two people talk at once, the overlap becomes its own cue with both lines, so no one's words are
    /// cut short and the cues never overlap (the export's mov_text track can't hold overlapping cues).
    static func cues(_ t: Transcript, timeline: Timeline, language: String? = nil, maxChars: Int = 84) -> [Cue] {
        let segs = t.segments
            .filter { language == nil || $0.language == nil || $0.language == language }
            .sorted { $0.start < $1.start }
        let bothSpoke = Set(segs.map(\.speaker)).count > 1
        var perSpeaker: [Cue] = []
        for who in Transcript.Speaker.allCases {
            var mine: [Cue] = []
            for s in segs where s.speaker == who {
                let text = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                for piece in split(s, text: text, maxChars: maxChars) {
                    guard let r = timeline.mapRange(piece.start, piece.end) else { continue }
                    let label = bothSpoke ? "\(s.speaker.label): " : ""
                    mine.append(Cue(start: r.start, end: r.end, text: label + piece.text))
                }
            }
            mine.sort { $0.start < $1.start }
            for i in mine.indices.dropLast() where mine[i].end > mine[i + 1].start {
                mine[i].end = max(mine[i].start + 0.01, mine[i + 1].start)
            }
            perSpeaker += mine
        }
        return flatten(perSpeaker)
    }

    /// Cues that may overlap as cues that don't: the time is cut at every start and end, and each piece shows every
    /// cue running then, one per line, earliest first. Neighbouring pieces with the same text are joined again.
    static func flatten(_ cues: [Cue]) -> [Cue] {
        let sorted = cues.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        let cuts = Array(Set(sorted.flatMap { [$0.start, $0.end] })).sorted()
        var out: [Cue] = []
        for (a, b) in zip(cuts, cuts.dropFirst()) where b - a > 0.0005 {
            let on = sorted.filter { $0.start <= a + 1e-9 && $0.end >= b - 1e-9 }
            guard !on.isEmpty else { continue }
            let text = on.map(\.text).joined(separator: "\n")
            if let last = out.last, last.text == text, abs(last.end - a) < 1e-6 { out[out.count - 1].end = b }
            else { out.append(Cue(start: a, end: b, text: text)) }
        }
        return out
    }

    /// A long segment in pieces of at most `maxChars`, at word boundaries, timed by its words (or shared out by length
    /// when it has none).
    static func split(_ s: Transcript.Segment, text: String, maxChars: Int) -> [Cue] {
        guard text.count > maxChars else { return [Cue(start: s.start, end: s.end, text: text)] }
        if let words = s.words, !words.isEmpty, words.map(\.text).joined().filter({ !$0.isWhitespace }).count > 0 {
            var out: [Cue] = [], cur: [Transcript.Word] = []
            func flush() {
                guard let a = cur.first, let b = cur.last else { return }
                let t = cur.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
                out.append(Cue(start: a.start, end: b.end, text: t)); cur = []
            }
            for w in words {
                let len = cur.map { $0.text.trimmingCharacters(in: .whitespaces).count + 1 }.reduce(0, +)
                if !cur.isEmpty, len + w.text.count > maxChars { flush() }
                cur.append(w)
            }
            flush()
            if let first = out.first, first.start > s.start { out[0].start = s.start }
            if let last = out.indices.last, out[last].end < s.end { out[last].end = s.end }
            return out
        }
        var lines: [String] = [], cur = ""
        for w in text.split(separator: " ") {
            if !cur.isEmpty, cur.count + 1 + w.count > maxChars { lines.append(cur); cur = "" }
            cur += cur.isEmpty ? String(w) : " " + w
        }
        if !cur.isEmpty { lines.append(cur) }
        let total = Double(lines.reduce(0) { $0 + $1.count })
        var t = s.start, out: [Cue] = []
        for l in lines {
            let d = (s.end - s.start) * Double(l.count) / max(total, 1)
            out.append(Cue(start: t, end: t + d, text: l)); t += d
        }
        return out
    }

    static func vtt(_ cues: [Cue]) -> String {
        var s = "WEBVTT\n\n"
        for (i, c) in cues.enumerated() {
            s += "\(i + 1)\n\(stamp(c.start, sep: ".")) --> \(stamp(c.end, sep: "."))\n\(escapeVTT(c.text))\n\n"
        }
        return s
    }

    static func srt(_ cues: [Cue]) -> String {
        var s = ""
        for (i, c) in cues.enumerated() {
            s += "\(i + 1)\n\(stamp(c.start, sep: ",")) --> \(stamp(c.end, sep: ","))\n\(escapeSRT(c.text))\n\n"
        }
        return s
    }

    /// `HH:MM:SS.mmm` (VTT) or `HH:MM:SS,mmm` (SRT).
    static func stamp(_ t: Double, sep: String) -> String {
        let ms = Int((max(0, t) * 1000).rounded())
        return String(format: "%02d:%02d:%02d%@%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, sep, ms % 1000)
    }

    /// No blank lines inside a cue (a blank line ends it in both formats).
    private static func oneBlock(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// SRT has no escapes, and readers (ffmpeg's among them) take `<…>` as a tag and drop it: angle brackets become
    /// the look-alike ‹ ›.
    static func escapeSRT(_ s: String) -> String {
        oneBlock(s).replacingOccurrences(of: "<", with: "‹").replacingOccurrences(of: ">", with: "›")
    }

    /// `&`, `<` and `>` are markup in VTT; `-->` would end the timing line's meaning.
    static func escapeVTT(_ s: String) -> String {
        oneBlock(s).replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

// MARK: Search

enum TranscriptSearch {
    /// Folded for matching: case and accents ignored.
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Whether every word of `query` is in the transcript, and a snippet around the first one with its raw time.
    static func match(_ t: Transcript, query: String) -> (at: Double, snippet: String)? {
        let words = fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return nil }
        let all = fold(t.plainText)
        guard words.allSatisfy({ all.contains($0) }) else { return nil }
        for s in t.segments where fold(s.text).contains(words[0]) {
            return (s.start, snippet(s.text, around: words[0]))
        }
        return (t.segments.first?.start ?? 0, snippet(t.segments.first?.text ?? "", around: words[0]))
    }

    static func snippet(_ text: String, around word: String, radius: Int = 60) -> String {
        let f = fold(text)
        guard let r = f.range(of: word) else { return String(text.prefix(radius * 2)) }
        // fold keeps the length of plain text; when it doesn't (rare ligatures), fall back to the start.
        guard f.count == text.count else { return String(text.prefix(radius * 2)) }
        let i = f.distance(from: f.startIndex, to: r.lowerBound)
        let a = max(0, i - radius), b = min(text.count, i + word.count + radius)
        let start = text.index(text.startIndex, offsetBy: a), end = text.index(text.startIndex, offsetBy: b)
        return (a > 0 ? "…" : "") + text[start..<end].trimmingCharacters(in: .whitespaces) + (b < text.count ? "…" : "")
    }
}
