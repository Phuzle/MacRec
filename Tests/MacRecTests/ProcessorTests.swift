import Foundation
import Testing
@testable import MacRec

@Suite struct SilenceTrimTests {
    typealias Seg = Processor.Segment

    /// Equal to within a microsecond, so padding arithmetic doesn't trip on floating point.
    static func same(_ a: [Seg]?, _ b: [Seg]) -> Bool {
        guard let a, a.count == b.count else { return false }
        return zip(a, b).allSatisfy { abs($0.start - $1.start) < 1e-6 && abs($0.end - $1.end) < 1e-6 }
    }

    @Test func parsesSilencedetectLog() {
        let log = """
        [silencedetect @ 0x600] [info] silence_start: -0.0213
        [silencedetect @ 0x600] [info] silence_end: 1.2 | silence_duration: 1.22
        size=N/A time=00:00:05.00 bitrate=N/A speed= 500x
        [silencedetect @ 0x600] silence_start: 3.5
        [silencedetect @ 0x600] silence_end: 6.25 | silence_duration: 2.75
        [silencedetect @ 0x600] silence_start: 18
        """
        #expect(Processor.parseSilences(log, duration: 20) == [Seg(start: 0, end: 1.2), Seg(start: 3.5, end: 6.25), Seg(start: 18, end: 20)],
                "a negative start is clamped to 0, and a silence still open at the end runs to the end")
        #expect(Processor.parseSilences("no silences here\n", duration: 20).isEmpty)
        #expect(Processor.parseSilences("[silencedetect @ 0x1] silence_start: 20\n", duration: 20).isEmpty)
    }

    @Test func padsSpeechOnBothSides() throws {
        let keep = Processor.keepSegments(silences: [Seg(start: 3, end: 7)], duration: 20, padding: 0.3)
        #expect(Self.same(keep, [Seg(start: 0, end: 3.3), Seg(start: 6.7, end: 20)]))
    }

    @Test func cutsSilenceAtTheEdgesWhole() throws {
        // Nothing is said before the first silence or after the last, so only the side next to speech keeps padding.
        let keep = Processor.keepSegments(silences: [Seg(start: 0, end: 2), Seg(start: 17, end: 20)], duration: 20, padding: 0.3)
        #expect(Self.same(keep, [Seg(start: 1.7, end: 17.3)]))
    }

    @Test func mergesCutsThatOverlap() throws {
        // Silences given out of order and overlapping are merged into one cut.
        let keep = Processor.keepSegments(silences: [Seg(start: 8, end: 12), Seg(start: 3, end: 7), Seg(start: 5, end: 9)],
                                          duration: 20, padding: 0.3)
        #expect(Self.same(keep, [Seg(start: 0, end: 3.3), Seg(start: 11.7, end: 20)]))
        // Silences close together stay separate cuts, with the padded speech between them kept.
        let close = Processor.keepSegments(silences: [Seg(start: 3, end: 7), Seg(start: 7.5, end: 10)], duration: 20, padding: 0.3)
        #expect(Self.same(close, [Seg(start: 0, end: 3.3), Seg(start: 6.7, end: 7.8), Seg(start: 9.7, end: 20)]))
    }

    @Test func clampsToTheTrim() throws {
        // Trim 4...16: the silence 2...6 starts before the trim, so it's cut from 4; the one at 15...19 runs past it.
        let keep = Processor.keepSegments(silences: [Seg(start: 2, end: 6), Seg(start: 9, end: 12), Seg(start: 15, end: 19)],
                                          duration: 20, trimStart: 4, trimEnd: 16, padding: 0.3)
        #expect(Self.same(keep, [Seg(start: 5.7, end: 9.3), Seg(start: 11.7, end: 15.3)]))
        // Silences outside the trim cut nothing.
        #expect(Processor.keepSegments(silences: [Seg(start: 0, end: 3), Seg(start: 17, end: 20)], duration: 20,
                                       trimStart: 4, trimEnd: 16) == nil)
        // A trim end at or past the duration means no end trim.
        #expect(Processor.trimRange(duration: 20, trimStart: nil, trimEnd: 25) == Seg(start: 0, end: 20))
        #expect(Processor.trimRange(duration: 20, trimStart: 2, trimEnd: 0) == Seg(start: 2, end: 20))
    }

    @Test func noSilenceMeansNoCut() {
        #expect(Processor.keepSegments(silences: [], duration: 20) == nil)
        // A pause only just long enough loses all of it to padding.
        #expect(Processor.keepSegments(silences: [Seg(start: 5, end: 5.6)], duration: 20, padding: 0.3) == nil)
        // All silent: nothing would be left, so nothing is cut.
        #expect(Processor.keepSegments(silences: [Seg(start: 0, end: 20)], duration: 20) == nil)
    }
}

@Suite struct ProcessorGraphTests {
    static func settings(_ change: (inout AppSettings) -> Void = { _ in }) -> AppSettings {
        var s = AppSettings()
        s.rnnoiseEnabled = false
        change(&s)
        return s
    }

    @Test func mixedTrackWithoutSilenceTrim() throws {
        let g = try #require(Processor.filterGraph(hasSystem: true, hasMic: true, s: Self.settings()))
        #expect(g.maps == ["[aout]"])
        #expect(g.graph.hasPrefix("[0:a:1]aresample=48000,highpass=f=80"), "the mic is the second audio stream")
        #expect(g.graph.contains("[0:a:0]aresample=48000,highpass=f=50,alimiter=limit=0.9[sys]"))
        #expect(g.graph.contains("sidechaincompress"))
        #expect(g.graph.hasSuffix("amix=inputs=2:normalize=0:duration=longest,loudnorm=I=-16:TP=-1.5:LRA=11,aformat=sample_rates=48000:channel_layouts=stereo[aout]"))
        #expect(!g.graph.contains("silenceremove"))
        #expect(!g.graph.contains("[0:v"), "without silence trim the video isn't in the graph")
    }

    @Test func rnnoiseIsFollowedByTheNaNGuard() throws {
        let model = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/rnnoise/sh.rnnn").path
        let s = Self.settings { $0.cleanAudio = true; $0.rnnoiseEnabled = true; $0.rnnoiseModelPath = model }
        let g = try #require(Processor.filterGraph(hasSystem: true, hasMic: true, s: s))
        #expect(g.graph.contains("adeclick,arnndn=m=\(Processor.filterValue(model)),\(Processor.dropNaN),afftdn"))
    }

    @Test func oneSourceAndEchoCancelledMic() throws {
        let g = try #require(Processor.filterGraph(hasSystem: false, hasMic: true, s: Self.settings { $0.normalizeLoudness = false }))
        #expect(g.graph.hasPrefix("[0:a:0]"))
        #expect(g.graph.hasSuffix("[mic]anull,aformat=sample_rates=48000:channel_layouts=stereo[aout]"))
        #expect(g.maps == ["[aout]"])
        let e = try #require(Processor.filterGraph(hasSystem: true, hasMic: true, s: Self.settings(), micInput: "[1:a]"))
        #expect(e.graph.hasPrefix("[1:a]aresample"))
        #expect(Processor.filterGraph(hasSystem: false, hasMic: false, s: Self.settings()) == nil)
    }

    @Test func silenceTrimCutsVideoAndAudioTogether() throws {
        let segs = [Processor.Segment(start: 0, end: 3.3), Processor.Segment(start: 6.7, end: 20)]
        let g = try #require(Processor.filterGraph(hasSystem: true, hasMic: true, s: Self.settings(), video: "[1:v:0]",
                                                   videoFilter: "scale=640:-2", segments: segs))
        #expect(g.maps == ["[vout]", "[aout]"])
        let parts = g.graph.components(separatedBy: ";")
        #expect(parts.contains("[1:v:0]split=2[v0][v1]"))
        #expect(parts.contains("[v1]trim=start=6.700:end=20.000,setpts=PTS-STARTPTS[v1c]"))
        #expect(parts.contains("[mic]asplit=2[m0][m1]"))
        #expect(parts.contains("[m0]atrim=start=0.000:end=3.300,asetpts=PTS-STARTPTS[m0c]"))
        #expect(parts.contains("[s1]atrim=start=6.700:end=20.000,asetpts=PTS-STARTPTS[s1c]"))
        #expect(parts.contains("[v0c][m0c][s0c][v1c][m1c][s1c]concat=n=2:v=1:a=2[vcat][mcat][scat]"))
        #expect(parts.contains("[vcat]scale=640:-2[vout]"))
        #expect(parts.contains("[mcat]asplit=2[micA][micB]"))
        #expect(parts.contains("[scat][micA]sidechaincompress=threshold=0.03:ratio=6:attack=20:release=300[sysd]"))
    }

    @Test func silenceTrimWithOneSegmentAndNoVideoFilter() throws {
        let g = try #require(Processor.filterGraph(hasSystem: false, hasMic: true, s: Self.settings(),
                                                   segments: [Processor.Segment(start: 2, end: 9)]))
        let parts = g.graph.components(separatedBy: ";")
        #expect(parts.contains("[0:v:0]trim=start=2.000:end=9.000,setpts=PTS-STARTPTS[v0c]"), "one segment needs no split")
        #expect(parts.contains("[v0c][m0c]concat=n=1:v=1:a=1[vcat][mcat]"))
        #expect(parts.contains("[vcat]null[vout]"))
        #expect(parts.last == "[mcat]anull,loudnorm=I=-16:TP=-1.5:LRA=11,aformat=sample_rates=48000:channel_layouts=stereo[aout]")
    }

    @Test func separateTracksWhenNotMixing() throws {
        let s = Self.settings { $0.mixToSingleTrack = false }
        let g = try #require(Processor.filterGraph(hasSystem: true, hasMic: true, s: s))
        #expect(g.maps == ["[aout]", "[asys]"], "voice first, then the system audio")
        let parts = g.graph.components(separatedBy: ";")
        #expect(parts.contains("[mic]anull,loudnorm=I=-16:TP=-1.5:LRA=11,aformat=sample_rates=48000:channel_layouts=stereo[aout]"))
        #expect(parts.contains("[sys]anull,loudnorm=I=-16:TP=-1.5:LRA=11,aformat=sample_rates=48000:channel_layouts=stereo[asys]"))
        #expect(!g.graph.contains("sidechaincompress") && !g.graph.contains("amix"), "no ducking or mixing")
        #expect(Processor.audioTrackMetadata(g.maps) == ["-metadata:s:a:0", "title=Voice", "-metadata:s:a:0", "handler_name=Voice",
                                                         "-metadata:s:a:1", "title=System audio", "-metadata:s:a:1", "handler_name=System audio"])
        #expect(Processor.audioTrackMetadata(["[aout]"]).isEmpty)

        // Without loudness normalizing, each track is left at its level.
        let quiet = try #require(Processor.filterGraph(hasSystem: true, hasMic: true, s: Self.settings {
            $0.mixToSingleTrack = false; $0.normalizeLoudness = false
        }))
        #expect(quiet.graph.hasSuffix("[sys]anull,aformat=sample_rates=48000:channel_layouts=stereo[asys]"))

        // With one source there is one track, whatever the setting.
        let one = try #require(Processor.filterGraph(hasSystem: false, hasMic: true, s: s))
        #expect(one.maps == ["[aout]"])
    }

    @Test func silenceTrimCutsBothSeparateTracks() throws {
        let segs = [Processor.Segment(start: 0, end: 3), Processor.Segment(start: 6, end: 20)]
        let g = try #require(Processor.filterGraph(hasSystem: true, hasMic: true, s: Self.settings { $0.mixToSingleTrack = false },
                                                   segments: segs))
        #expect(g.maps == ["[vout]", "[aout]", "[asys]"])
        let parts = g.graph.components(separatedBy: ";")
        #expect(parts.contains("[v0c][m0c][s0c][v1c][m1c][s1c]concat=n=2:v=1:a=2[vcat][mcat][scat]"))
        #expect(parts.contains("[mcat]anull,loudnorm=I=-16:TP=-1.5:LRA=11,aformat=sample_rates=48000:channel_layouts=stereo[aout]"))
        #expect(parts.contains("[scat]anull,loudnorm=I=-16:TP=-1.5:LRA=11,aformat=sample_rates=48000:channel_layouts=stereo[asys]"))
    }

    @Test func exportArgsNameTheSeparateTracks() {
        let s = Self.settings { $0.mixToSingleTrack = false }
        for segs in [nil, [Processor.Segment(start: 1, end: 9)]] {
            let a = Processor.exportArgs(rec: Self.recording(), s: s, segments: segs, output: "out.mp4").args
            let maps = a.indices.filter { a[$0] == "-map" }.map { a[$0 + 1] }
            #expect(maps.suffix(2) == ["[aout]", "[asys]"])
            #expect(a.contains("handler_name=Voice") && a.contains("handler_name=System audio"))
        }
        let mixed = Processor.exportArgs(rec: Self.recording(), s: Self.settings(), output: "out.mp4").args
        #expect(!mixed.contains("handler_name=Voice"))
    }

    static func recording(mic: Bool = true, system: Bool = true, trim: (Double?, Double?) = (nil, nil)) -> Recording {
        var r = Recording(title: "t", folder: "f", rawFile: "raw.mov")
        r.base = "/tmp/macrec"; r.duration = 20; r.hasMic = mic; r.hasSystem = system
        r.trimStart = trim.0; r.trimEnd = trim.1
        return r
    }

    @Test func exportArgsUseSegmentsInsteadOfTrim() throws {
        let rec = Self.recording(trim: (2, 18))
        let plain = Processor.exportArgs(rec: rec, s: Self.settings(), output: "out.mp4")
        #expect(plain.args.contains("-vf") && plain.args.contains("-ss") && plain.args.contains("-to"))
        #expect(plain.duration == 16)
        let segs = [Processor.Segment(start: 2, end: 5), Processor.Segment(start: 8, end: 18)]
        let cut = Processor.exportArgs(rec: rec, s: Self.settings(), segments: segs, output: "out.mp4")
        #expect(!cut.args.contains("-vf") && !cut.args.contains("-ss") && !cut.args.contains("-to"))
        #expect(cut.duration == 13)
        let maps = cut.args.indices.filter { cut.args[$0] == "-map" }.map { cut.args[$0 + 1] }
        #expect(maps == ["[vout]", "[aout]"])
        let graph = try #require(cut.args.firstIndex(of: "-filter_complex").map { cut.args[$0 + 1] })
        #expect(graph.hasPrefix("[0:a:1]") && graph.contains(";[0:v:0]fps=60[vcfr];[vcfr]split=2[v0][v1];"),
                "the video is made constant-rate before it's cut")
        #expect(cut.args.last == "out.mp4")
    }

    @Test func silenceDetectionListensToVoiceAndSystemAudio() throws {
        let both = try #require(Processor.silenceDetectArgs(rec: Self.recording(), s: Self.settings(), micOverride: nil))
        let graph = try #require(both.firstIndex(of: "-filter_complex").map { both[$0 + 1] })
        #expect(graph.hasSuffix("[mic][sys]amix=inputs=2:normalize=0:duration=longest,silencedetect=n=-45dB:d=1.5[sd]"))
        #expect(!graph.contains("arnndn"))
        let aec = try #require(Processor.silenceDetectArgs(rec: Self.recording(), s: Self.settings(),
                                                           micOverride: URL(fileURLWithPath: "/tmp/mic_aec.f32")))
        #expect(aec.contains("/tmp/mic_aec.f32"))
        #expect(aec[aec.firstIndex(of: "-filter_complex")! + 1].hasPrefix("[1:a]aresample"))
        let sysOnly = try #require(Processor.silenceDetectArgs(rec: Self.recording(mic: false), s: Self.settings(), micOverride: nil))
        #expect(sysOnly[sysOnly.firstIndex(of: "-filter_complex")! + 1].hasSuffix("[sys]silencedetect=n=-45dB:d=1.5[sd]"))
        #expect(Processor.silenceDetectArgs(rec: Self.recording(mic: false, system: false), s: Self.settings(), micOverride: nil) == nil)
    }
}
