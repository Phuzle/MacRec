import Foundation
import Testing
@testable import MacRec

@Suite struct TimelineTests {
    typealias Seg = Processor.Segment
    // Kept: 2–5 and 8–10 of the raw recording → export 0–3 and 3–5.
    let tl = Timeline(kept: [Seg(start: 2, end: 5), Seg(start: 8, end: 10)])

    @Test func mapsPointsAcrossCuts() {
        #expect(tl.toExport(2) == 0)
        #expect(tl.toExport(4.5) == 2.5)
        #expect(tl.toExport(9) == 4)
        #expect(tl.toExport(1) == nil, "before the trim")
        #expect(tl.toExport(6) == nil, "inside a cut silence")
        #expect(tl.toExport(11) == nil, "after the trim")
        #expect(tl.duration == 5)
        #expect(tl.toRaw(0) == 2)
        #expect(tl.toRaw(4) == 9)
        #expect(tl.toRaw(99) == 10, "past the end clamps to the last kept moment")
    }

    @Test func mapsRangesClippedAndJoined() throws {
        let inside = try #require(tl.mapRange(3, 4))
        #expect(inside.start == 1 && inside.end == 2)
        let clipped = try #require(tl.mapRange(1, 3))
        #expect(clipped.start == 0 && clipped.end == 1, "the part before the trim is dropped")
        let across = try #require(tl.mapRange(4, 9))
        #expect(across.start == 2 && across.end == 4, "a span over a cut stays one span; the cut closes up")
        #expect(tl.mapRange(5.5, 7.5) == nil, "all of it was cut")
        #expect(tl.mapRange(0, 1) == nil)
    }

    @Test func identityIsTheRawCapture() {
        let id = Timeline.identity(duration: 10)
        #expect(id.toExport(7.25) == 7.25)
        #expect(id.mapRange(1, 2)?.start == 1 && id.mapRange(1, 2)?.end == 2)
    }
}

@Suite struct SubtitleTests {
    static func seg(_ a: Double, _ b: Double, _ text: String, _ who: Transcript.Speaker = .you, words: [Transcript.Word]? = nil) -> Transcript.Segment {
        .init(id: UUID().uuidString, start: a, end: b, text: text, speaker: who, language: "en-US", confidence: nil, words: words)
    }
    static func transcript(_ s: [Transcript.Segment]) -> Transcript {
        Transcript(engine: "apple", languages: ["en-US"], createdAt: Date(timeIntervalSince1970: 0), segments: s)
    }

    @Test func cuesFollowTheExport() {
        let t = Self.transcript([Self.seg(0.5, 1.5, "Before the trim"), Self.seg(2.5, 4, "Hello there."), Self.seg(6, 7, "Silence cut"),
                                 Self.seg(8.5, 9.5, "After the cut.")])
        let tl = Timeline(kept: [.init(start: 2, end: 5), .init(start: 8, end: 10)])
        let c = Subtitles.cues(t, timeline: tl)
        #expect(c.map(\.text) == ["Hello there.", "After the cut."])
        #expect(c.map(\.start) == [0.5, 3.5])
        #expect(c.map(\.end) == [2, 4.5])
    }

    @Test func talkingOverEachOtherKeepsBothLines() {
        // You 10–20 s; Others say "yeah" at 10.2–11 s. Your line must not end at 10.2 s.
        let t = Self.transcript([Self.seg(10, 20, "My long point", .you), Self.seg(10.2, 11, "yeah", .others)])
        let c = Subtitles.cues(t, timeline: .identity(duration: 30))
        #expect(c.map(\.text) == ["You: My long point", "You: My long point\nOthers: yeah", "You: My long point"])
        #expect(c.map(\.start) == [10, 10.2, 11])
        #expect(c.last?.end == 20, "your line runs to its end")
        for (a, b) in zip(c, c.dropFirst()) { #expect(a.end <= b.start + 1e-9, "cues never overlap (mov_text can't hold that)") }
        let solo = Subtitles.cues(Self.transcript([Self.seg(0, 1, "Only me")]), timeline: .identity(duration: 2))
        #expect(solo[0].text == "Only me", "one speaker: no label")
    }

    @Test func oneSpeakersOverlapStillEndsAtTheirNextLine() {
        let t = Self.transcript([Self.seg(0, 3, "First", .you), Self.seg(2, 4, "Second", .you)])
        let c = Subtitles.cues(t, timeline: .identity(duration: 10))
        #expect(c.map(\.text) == ["First", "Second"])
        #expect(c[0].end == 2)
    }

    @Test func srtKeepsAngleBrackets() {
        let srt = Subtitles.srt([Cue(start: 0, end: 1, text: "a & b <c> --> d")])
        #expect(srt.contains("a & b ‹c› --› d"))
        #expect(!srt.contains("<"))
    }

    @Test func silenceCutPiecesAreAsLongAsTheExportMakesThem() {
        // At 60 fps a piece is whole frames: 0.033–1.017 s keeps the frames at 2/60 … 61/60, 60 frames = 1 s,
        // longer than the 0.984 s cut, and concat waits for the video.
        let out = Processor.exportedLengths([.init(start: 0.033, end: 1.017), .init(start: 2, end: 3)], fps: 60)
        #expect(out[0].start == 0.033)
        #expect(abs(out[0].length - 1.0) < 1e-9)
        #expect(out[1] == .init(start: 2, end: 3), "already whole frames")
        // When the frames come out shorter, the audio sets the length: never shorter than cut.
        let short = Processor.exportedLengths([.init(start: 0.137, end: 0.5)], fps: 60)
        #expect(abs(short[0].length - 0.363) < 1e-9)
    }

    @Test func ifRangeOnlyHoldsForTheSameFile() {
        #expect(FileResponder.ifRangeHolds(nil, etag: "\"1-2\"", lastModified: "x"))
        #expect(FileResponder.ifRangeHolds("\"1-2\"", etag: "\"1-2\"", lastModified: "x"))
        #expect(FileResponder.ifRangeHolds("x", etag: "\"1-2\"", lastModified: "x"))
        #expect(!FileResponder.ifRangeHolds("\"1-1\"", etag: "\"1-2\"", lastModified: "x"), "the file changed: send it all")
    }

    @Test func oldExportsWithCutSilencesHaveNoKnownTimeline() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-tl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var r = Recording(title: "t", folder: dir.lastPathComponent, rawFile: "raw.mov", duration: 20)
        r.base = dir.deletingLastPathComponent().path
        r.trimStart = 2
        #expect(TranscriptStore.exportTimeline(r)?.kept == [.init(start: 2, end: 20)], "no silence cut: the trim is the timeline")
        try "--- trimming silences: keeping 3 segments ---".write(to: r.logURL, atomically: true, encoding: .utf8)
        #expect(TranscriptStore.exportTimeline(r) == nil, "silences were cut, and the parts weren't stored")
        r.exportSegments = [.init(start: 1, end: 4)]
        #expect(TranscriptStore.exportTimeline(r)?.kept == [.init(start: 1, end: 4)], "stored parts win")
    }

    @Test func longSegmentsSplitAtWords() {
        let words = (0..<20).map { Transcript.Word(start: Double($0) * 0.5, end: Double($0) * 0.5 + 0.4, text: "word\($0)") }
        let text = words.map(\.text).joined(separator: " ")
        let c = Subtitles.cues(Self.transcript([Self.seg(0, 10, text, words: words)]), timeline: .identity(duration: 20), maxChars: 40)
        #expect(c.count > 1)
        #expect(c.allSatisfy { $0.text.count <= 40 })
        #expect(c.map(\.text).joined(separator: " ") == text, "no words lost or doubled")
        #expect(c.first?.start == 0 && c.last?.end == 10)
        // Without word timings, time is shared out by length.
        let plain = Subtitles.cues(Self.transcript([Self.seg(0, 10, text)]), timeline: .identity(duration: 20), maxChars: 40)
        #expect(plain.count == c.count)
        #expect(abs((plain.last?.end ?? 0) - 10) < 1e-9)
    }

    @Test func writesVTTAndSRT() {
        let cues = [Cue(start: 0, end: 1.5, text: "Tom & Jerry <3"), Cue(start: 3661.25, end: 3662, text: "line one\n\nline two")]
        let vtt = Subtitles.vtt(cues)
        #expect(vtt.hasPrefix("WEBVTT\n\n"))
        #expect(vtt.contains("00:00:00.000 --> 00:00:01.500\nTom &amp; Jerry &lt;3\n"))
        #expect(vtt.contains("01:01:01.250 --> 01:01:02.000\nline one\nline two\n\n"), "no blank line inside a cue")
        let srt = Subtitles.srt(cues)
        #expect(srt.hasPrefix("1\n00:00:00,000 --> 00:00:01,500\nTom & Jerry ‹3\n\n2\n"))
        #expect(Subtitles.stamp(-1, sep: ".") == "00:00:00.000")
        #expect(Subtitles.vtt([]) == "WEBVTT\n\n")
    }

    @Test func emptyTextIsSkipped() {
        let c = Subtitles.cues(Self.transcript([Self.seg(0, 1, "   "), Self.seg(1, 2, "Hi")]), timeline: .identity(duration: 3))
        #expect(c.map(\.text) == ["Hi"])
    }

    @Test func picksTracksInRecorderOrder() {
        let both = Transcriber.tracks(hasSystem: true, hasMic: true, which: .both)
        #expect(both.map(\.index) == [1, 0])
        #expect(both.map(\.speaker) == [.you, .others])
        #expect(Transcriber.tracks(hasSystem: false, hasMic: true, which: .both).map(\.index) == [0])
        #expect(Transcriber.tracks(hasSystem: true, hasMic: true, which: .voice).map(\.speaker) == [.you])
        #expect(Transcriber.tracks(hasSystem: true, hasMic: false, which: .voice).isEmpty)
    }

    @Test func searchMatchesEveryWordAndGivesASnippet() throws {
        let t = Self.transcript([Self.seg(0, 2, "Welcome to the demo."), Self.seg(4, 6, "Now open Réglages and pick the microphone.")])
        let m = try #require(TranscriptSearch.match(t, query: "reglages MICRO"))
        #expect(m.at == 4)
        #expect(m.snippet.contains("Réglages"))
        #expect(TranscriptSearch.match(t, query: "demo camera") == nil, "every word must be there")
        #expect(TranscriptSearch.match(t, query: "  ") == nil)
    }

    @Test func embedArgsMapEverySubtitle() {
        let a = TranscriptStore.embedArgs(video: "/v/final.mp4", subtitles: [("/v/transcript.en-US.srt", "en-US"), ("/v/transcript.de-DE.srt", "de-DE")],
                                          out: "/v/out.mp4")
        #expect(a.contains("mov_text"))
        #expect(a.contains("1:0") && a.contains("2:0"), "each .srt input is mapped")
        #expect(!a.contains("0:s"), "the export's old subtitle tracks are left out")
        #expect(a.contains("language=eng"))
        #expect(a.contains("language=deu"))
        #expect(a.last == "/v/out.mp4")
    }

    @Test func transcriptRoundTripsThroughJSON() throws {
        var t = Self.transcript([Self.seg(1, 2, "Hi", words: [.init(start: 1, end: 1.4, text: "Hi")])])
        t.edited = true
        let back = try TranscriptStore.decoder.decode(Transcript.self, from: TranscriptStore.encoder.encode(t))
        #expect(back == t)
    }
}

/// Runs the real ffmpeg, as the silence-trim tests do: skipped when it isn't installed.
@Suite(.enabled(if: FFmpeg.path != nil)) struct EmbedTests {
    @Test func addsASubtitleTrackToTheExport() async throws {
        let ff = try #require(FFmpeg.path)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-embed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let video = dir.appendingPathComponent("final.mp4")
        let (s1, e1) = await FFmpeg.run(ff, ["-y", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=black:s=320x240:d=4:r=10",
                                             "-f", "lavfi", "-i", "sine=f=440:d=4", "-c:v", "libx264", "-c:a", "aac", "-shortest", video.path])
        try #require(s1 == 0, Comment(rawValue: e1))
        let srt = dir.appendingPathComponent("transcript.en-US.srt")
        try Subtitles.srt([Cue(start: 0.5, end: 1.5, text: "First"), Cue(start: 2, end: 3, text: "Second")]).write(to: srt, atomically: true, encoding: .utf8)
        let out = dir.appendingPathComponent("out.mp4")
        let (s2, e2) = await FFmpeg.run(ff, TranscriptStore.embedArgs(video: video.path, subtitles: [(srt.path, "en-US")], out: out.path))
        try #require(s2 == 0, Comment(rawValue: e2))
        // Read the subtitles back out: both cues, at their times.
        let back = dir.appendingPathComponent("back.srt")
        let (s3, e3) = await FFmpeg.run(ff, ["-y", "-hide_banner", "-loglevel", "error", "-i", out.path, "-map", "0:s:0", back.path])
        try #require(s3 == 0, Comment(rawValue: e3))
        let text = try String(contentsOf: back, encoding: .utf8)
        #expect(text.contains("00:00:00,500 --> 00:00:01,500"))
        #expect(text.contains("First") && text.contains("Second"))
        // Running it again on its own output replaces the track rather than adding a second one.
        let again = dir.appendingPathComponent("again.mp4")
        let (s4, _) = await FFmpeg.run(ff, TranscriptStore.embedArgs(video: out.path, subtitles: [(srt.path, "en-US")], out: again.path))
        try #require(s4 == 0)
        let (_, probe) = await FFmpeg.run(ff, ["-hide_banner", "-i", again.path])
        #expect(probe.components(separatedBy: "Subtitle: mov_text").count - 1 == 1)
    }
}

/// The whole Apple path on a real file: a spoken sentence (`say`) in a .mov, pulled out by ffmpeg and transcribed.
/// Runs only on macOS 26+ with ffmpeg and the speech engine available.
@Suite(.enabled(if: FFmpeg.path != nil && Transcriber.availability == .available)) struct AppleEngineTests {
    @Test func transcribesARecordingTrack() async throws {
        let ff = try #require(FFmpeg.path)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-stt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let speech = dir.appendingPathComponent("speech.aiff")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "Samantha", "-o", speech.path, "Now click Settings and choose the microphone."]
        try say.run(); say.waitUntilExit()
        try #require(say.terminationStatus == 0)
        // Two seconds of silence first, so the times show the padding is kept.
        let mov = dir.appendingPathComponent("raw.mov")
        let (s, e) = await FFmpeg.run(ff, ["-y", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=black:s=160x120:d=7:r=10",
                                           "-i", speech.path, "-filter_complex", "[1:a]adelay=2000|2000,apad[a]", "-map", "0:v", "-map", "[a]",
                                           "-c:v", "libx264", "-c:a", "aac", "-t", "7", mov.path])
        try #require(s == 0, Comment(rawValue: e))
        let lang = try #require(await Transcriber.resolveLanguage("en-US"))
        let t = try await Transcriber.transcribe(raw: mov, tracks: [.init(index: 0, speaker: .you)], language: lang, workDir: dir) { _ in }
        let text = t.plainText.lowercased()
        #expect(text.contains("settings") && text.contains("microphone"), Comment(rawValue: t.plainText))
        let first = try #require(t.segments.first)
        #expect(first.start > 1.5 && first.start < 3, "starts after the two seconds of silence: \(first.start)")
        #expect(first.speaker == .you)
        #expect(first.words?.isEmpty == false)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("transcribe-0.wav").path), "the work file is removed")
    }
}
