import Foundation
import Testing
import CoreMedia
import AppKit
@testable import MacRec

@Suite struct LiveTranscriptTests {
    @Test func volatileLinesUpdateInPlaceThenSettle() {
        var t = LiveTranscript()
        t.apply(speaker: .you, text: "hello", start: 1, end: 1.4, isFinal: false, language: "en-US")
        let first = t.lines()
        #expect(first.map(\.text) == ["hello"] && first[0].settled == false)
        t.apply(speaker: .you, text: "hello there", start: 1, end: 2, isFinal: false, language: "en-US")
        let second = t.lines()
        #expect(second.map(\.text) == ["hello there"], "the line being spoken is replaced, not added")
        #expect(second[0].id == first[0].id, "same line, so the HUD updates it in place")
        t.apply(speaker: .you, text: "Hello there.", start: 1, end: 2.1, isFinal: true, language: "en-US")
        t.apply(speaker: .you, text: "how are", start: 2.5, end: 3, isFinal: false, language: "en-US")
        t.apply(speaker: .you, text: "how are you", start: 2.5, end: 3.4, isFinal: false, language: "en-US")
        #expect(t.lines().map(\.text) == ["Hello there.", "how are you"])
        #expect(t.lines().map(\.settled) == [true, false])
        #expect(t.lines().allSatisfy { $0.speaker == nil }, "one track: no speaker labels")
    }

    @Test func lastTwoLinesAcrossSpeakersInTimeOrder() {
        var t = LiveTranscript()
        t.speakers = [.you, .others]
        t.apply(speaker: .you, text: "One.", start: 0, end: 1, isFinal: true, language: nil)
        t.apply(speaker: .others, text: "Two.", start: 1.5, end: 2, isFinal: true, language: nil)
        t.apply(speaker: .you, text: "three", start: 3, end: 3.5, isFinal: false, language: nil)
        t.apply(speaker: .others, text: "overlapping", start: 2.8, end: 3.6, isFinal: false, language: nil)
        let l = t.lines()
        #expect(l.map(\.text) == ["overlapping", "three"], "the newest two, by when they started")
        #expect(l.map(\.speaker) == [.others, .you], "both tracks: who's speaking")
        #expect(t.lines(3).first?.text == "Two.")
    }

    @Test func emptyOrTakenBackResultsClearTheLineBeingSpoken() {
        var t = LiveTranscript()
        t.apply(speaker: .you, text: "uh", start: 0, end: 0.3, isFinal: false, language: nil)
        t.apply(speaker: .you, text: "  ", start: 0, end: 0.3, isFinal: true, language: nil)
        #expect(t.isEmpty, "a final empty result settles nothing and drops the guess")
        t.apply(speaker: .you, text: "ok", start: .nan, end: 1, isFinal: true, language: nil)
        #expect(t.isEmpty, "no times, no line")
    }

    @Test func transcriptIncludesLinesStillBeingSpoken() {
        var t = LiveTranscript()
        t.speakers = [.you, .others]
        t.apply(speaker: .others, text: "Later.", start: 5, end: 6, isFinal: true, language: "en-US")
        t.apply(speaker: .you, text: "First.", start: 1, end: 2, isFinal: true, language: "en-US",
                words: [.init(start: 1, end: 2, text: "First.")])
        t.apply(speaker: .you, text: "still talking", start: 7, end: 8, isFinal: false, language: "en-US")
        let tr = t.transcript(language: "en-US", createdAt: Date(timeIntervalSince1970: 0))
        #expect(tr.segments.map(\.text) == ["First.", "Later.", "still talking"])
        #expect(tr.segments.map(\.id) == ["s1", "s2", "s3"])
        #expect(tr.segments.map(\.speaker) == [.you, .others, .you])
        #expect(tr.segments[0].words?.count == 1)
        #expect(tr.model == LiveTranscript.model && tr.languages == ["en-US"] && tr.engine == "apple")
    }
}

@Suite struct LiveHandOverTests {
    static func recording() throws -> (Recording, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var r = Recording(title: "t", folder: dir.lastPathComponent, rawFile: "raw.mov", duration: 30)
        r.base = dir.deletingLastPathComponent().path
        return (r, dir)
    }

    static func live(_ segs: [(Double, Double, String)]) -> Transcript {
        var t = LiveTranscript()
        for s in segs { t.apply(speaker: .you, text: s.2, start: s.0, end: s.1, isFinal: true, language: "en-US") }
        return t.transcript(language: "en-US")
    }

    @Test func noLiveCaptionsNothingToHandOver() throws {
        let (r, dir) = try Self.recording(); defer { try? FileManager.default.removeItem(at: dir) }
        #expect(TranscriptStore.handOver(r, transcribeAfter: true) == .none)
        #expect(TranscriptStore.handOver(r, transcribeAfter: false) == .none)
        #expect(try TranscriptStore.promoteLive(r) == nil)
    }

    @Test func theTranscriptAfterTheRecordingReplacesTheLiveOne() throws {
        let (r, dir) = try Self.recording(); defer { try? FileManager.default.removeItem(at: dir) }
        try TranscriptStore.saveLive(Self.live([(1, 2, "live words")]), dir: dir)
        #expect(TranscriptStore.handOver(r, transcribeAfter: true) == .waitForFinal)
        #expect(!FileManager.default.fileExists(atPath: TranscriptStore.jsonURL(r).path), "nothing promoted while waiting")
        // The pipeline saves the final transcript, then lets the live one go.
        var final = Self.live([(1, 2, "final words")]); final.model = "SpeechTranscriber"
        try TranscriptStore.save(final, for: r)
        TranscriptStore.finalSaved(r)
        #expect(TranscriptStore.load(r)?.segments.first?.text == "final words")
        #expect(!FileManager.default.fileExists(atPath: TranscriptStore.liveURL(r).path), "transcript.live.json is gone")
    }

    @Test func withoutTranscriptsAfterRecordingTheLiveOneBecomesTheTranscript() throws {
        let (r, dir) = try Self.recording(); defer { try? FileManager.default.removeItem(at: dir) }
        let live = Self.live([(1, 2, "Hello."), (4, 5, "Bye.")])
        try TranscriptStore.saveLive(live, dir: dir)
        #expect(TranscriptStore.handOver(r, transcribeAfter: false) == .promote)
        let promoted = try #require(try TranscriptStore.promoteLive(r))
        #expect(promoted.segments.map(\.text) == ["Hello.", "Bye."])
        #expect(TranscriptStore.load(r) == promoted, "it is transcript.json now, in the same format")
        #expect(TranscriptStore.loadLive(r) == nil)
        #expect(TranscriptStore.handOver(r, transcribeAfter: false) == .none)
    }

    @Test func anExistingTranscriptIsNeverReplacedByLiveCaptions() throws {
        let (r, dir) = try Self.recording(); defer { try? FileManager.default.removeItem(at: dir) }
        try TranscriptStore.save(Self.live([(0, 1, "edited")]), for: r)
        try TranscriptStore.saveLive(Self.live([(0, 1, "live")]), dir: dir)
        #expect(TranscriptStore.handOver(r, transcribeAfter: false) == .none)
    }

    /// The transcript after the recording wasn't made (it failed, or was cancelled with the export before it ran):
    /// the live captions become the transcript, so what was heard isn't left unused in transcript.live.json.
    @Test func whenNoTranscriptIsMadeTheLiveCaptionsAreKept() throws {
        let (r, dir) = try Self.recording(); defer { try? FileManager.default.removeItem(at: dir) }
        try TranscriptStore.saveLive(Self.live([(1, 2, "heard live")]), dir: dir)
        #expect(TranscriptStore.handOver(r, transcribeAfter: true) == .waitForFinal)
        guard case .live(let t) = TranscriptStore.fallback(r) else { Issue.record("expected the live captions"); return }
        #expect(t.segments.map(\.text) == ["heard live"])
        #expect(TranscriptStore.load(r) == t)
        #expect(TranscriptStore.loadLive(r) == nil)
    }

    @Test func whenNoTranscriptIsMadeAnEarlierOneStays() throws {
        let (r, dir) = try Self.recording(); defer { try? FileManager.default.removeItem(at: dir) }
        try TranscriptStore.save(Self.live([(0, 1, "edited")]), for: r)
        try TranscriptStore.saveLive(Self.live([(0, 1, "live")]), dir: dir)
        guard case .earlier(let t) = TranscriptStore.fallback(r) else { Issue.record("expected the earlier transcript"); return }
        #expect(t.segments.map(\.text) == ["edited"])
        #expect(TranscriptStore.load(r)?.segments.first?.text == "edited", "live captions never replace a transcript")
    }

    @Test func whenNoTranscriptIsMadeAndNothingWasHeardThereIsNoFallback() throws {
        let (r, dir) = try Self.recording(); defer { try? FileManager.default.removeItem(at: dir) }
        #expect(TranscriptStore.fallback(r) == .none)
        try TranscriptStore.saveLive(Self.live([]), dir: dir)
        #expect(TranscriptStore.fallback(r) == .none)
        #expect(!FileManager.default.fileExists(atPath: TranscriptStore.jsonURL(r).path))
    }

    @Test func emptyLiveCaptionsAreDroppedNotPromoted() throws {
        let (r, dir) = try Self.recording(); defer { try? FileManager.default.removeItem(at: dir) }
        try TranscriptStore.saveLive(Self.live([]), dir: dir)
        #expect(try TranscriptStore.promoteLive(r) == nil)
        #expect(!FileManager.default.fileExists(atPath: TranscriptStore.jsonURL(r).path))
        #expect(!FileManager.default.fileExists(atPath: TranscriptStore.liveURL(r).path))
    }
}

@Suite struct LiveTimelineTests {
    @Test func captureTimesBecomeRawTimesWithPausesTakenOut() {
        let start = CMTime(seconds: 1000, preferredTimescale: 48000)
        let paused = CMTime(seconds: 3, preferredTimescale: 48000)   // one pause of 3 s so far
        let t = RecordingEngine.fileTime(CMTime(seconds: 1012.5, preferredTimescale: 48000), start: start, paused: paused)
        #expect(abs(t.seconds - 9.5) < 1e-6, "12.5 s after the first frame, less the 3 s paused")
        #expect(RecordingEngine.fileTime(start, start: start, paused: .zero).seconds == 0)
    }

    /// Live captions in raw time, a trim and cut silences on the live export (smart cut's frame-exact stretches):
    /// the promoted transcript's cues land where those moments are in the export, and cut moments drop out.
    @Test func promotedLiveCaptionsMapThroughTheExportsKeptStretches() throws {
        let (base, dir) = try LiveHandOverTests.recording(); defer { try? FileManager.default.removeItem(at: dir) }
        var r = base
        let fps = 30
        let keep: [Processor.Segment] = [.init(start: 1.01, end: 4.02), .init(start: 9.5, end: 12)]
        r.exportSegments = SmartCut.exactSegments(keep, fps: fps, frames: Int(r.duration) * fps)
        #expect(r.exportSegments == [.init(start: 31.0 / 30, end: 121.0 / 30), .init(start: 9.5, end: 12)])
        try TranscriptStore.saveLive(LiveHandOverTests.live([(2, 3, "kept"), (5, 8, "in a cut silence"), (10, 11, "after the cut")]), dir: dir)
        let t = try #require(try TranscriptStore.promoteLive(r))
        let cues = try #require(TranscriptStore.cues(r, t, media: "final", language: nil))
        #expect(cues.map(\.text) == ["kept", "after the cut"])
        let first = 31.0 / 30, len1 = 121.0 / 30 - first
        #expect(abs(cues[0].start - (2 - first)) < 1e-9 && abs(cues[0].end - (3 - first)) < 1e-9)
        #expect(abs(cues[1].start - (len1 + 0.5)) < 1e-9 && abs(cues[1].end - (len1 + 1.5)) < 1e-9)
        // The raw capture plays them at the time they were said.
        let raw = try #require(TranscriptStore.cues(r, t, media: "raw", language: nil))
        #expect(raw.map(\.start) == [2, 5, 10])
        // And back: a cue's export time maps to the raw moment it came from.
        let tl = Timeline(kept: try #require(r.exportSegments))
        #expect(abs(tl.toRaw(cues[1].start) - 10) < 1e-9)
    }
}

@MainActor @Suite struct HUDPlacementTests {
    let screen = NSRect(x: 0, y: 0, width: 1440, height: 875)   // visibleFrame: menu bar and Dock left out

    @Test func theGrownHUDStaysClearOfTheMenuBarAndDock() {
        // At the top, just under the menu bar, the strip grows downwards: the top edge stays.
        let top = NSRect(x: 460, y: 875 - 6 - 114, width: 556, height: 114)
        #expect(HUDPanel.clamped(top, in: screen) == top.origin)
        // Near the Dock, growing would go under it: it moves up instead.
        let low = NSRect(x: 460, y: 6 - 50, width: 556, height: 114)
        #expect(HUDPanel.clamped(low, in: screen).y == 6)
        // Off the right edge: back in.
        let x: CGFloat = HUDPanel.clamped(NSRect(x: 1200, y: 300, width: 556, height: 114), in: screen).x
        #expect(abs(x - 878) < 0.001)
    }

    @Test func theStripShowsOnlyWhileCapturingWithCaptionsOnAndOpen() {
        guard LiveCaptions.available else {
            #expect(!HUDPanel.wantsStrip(on: true, open: true, state: .recording), "never before macOS 26")
            return
        }
        #expect(HUDPanel.wantsStrip(on: true, open: true, state: .recording))
        #expect(HUDPanel.wantsStrip(on: true, open: true, state: .paused))
        #expect(!HUDPanel.wantsStrip(on: true, open: true, state: .countdown(2)), "not during the countdown")
        #expect(!HUDPanel.wantsStrip(on: true, open: false, state: .recording))
        #expect(!HUDPanel.wantsStrip(on: false, open: true, state: .recording))
    }
}

@Suite struct AudioClockTests {
    @Test func convertedBuffersFollowOnWithoutOverlapAndJumpAtGaps() {
        var c = AudioClock()
        // 1024 frames at 48 kHz in; the resampler gives 336, then 344, then 341 frames at 16 kHz.
        #expect(c.place(10, frames: 336, rate: 16000) == 160_000)
        #expect(c.place(10 + 1024.0 / 48000, frames: 344, rate: 16000) == 160_336, "follows on from the last buffer, not the input's own time")
        #expect(c.place(10 + 2048.0 / 48000, frames: 341, rate: 16000) == 160_680)
        // The mic was muted for 2 s: nothing came, then the input jumps ahead.
        #expect(c.place(12.1, frames: 340, rate: 16000) == 193_600)
        #expect(c.next == 193_940)
    }
}
