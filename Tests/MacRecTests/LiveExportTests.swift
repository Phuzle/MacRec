import Testing
import Foundation
@testable import MacRec

@Suite struct LivePieceMathTests {
    @Test func rangesOnTwoSecondBoundaries() {
        #expect(LivePieces.nextRange(doneUntil: 0, available: 9) == nil, "under 10 s: wait")
        #expect(LivePieces.nextRange(doneUntil: 0, available: 25)! == (0, 24))
        #expect(LivePieces.nextRange(doneUntil: 0, available: 300)! == (0, 60), "at most 60 s; it catches up piece by piece")
        #expect(LivePieces.nextRange(doneUntil: 60, available: 75.5)! == (60, 74))
        #expect(LivePieces.nextRange(doneUntil: 60, available: 69.9) == nil)
        #expect(LivePieces.nextRange(doneUntil: 74, available: 80.3, atEnd: true)! == (74, 80.3), "the tail: to the end")
        #expect(LivePieces.nextRange(doneUntil: 80.3, available: 80.3, atEnd: true) == nil)
    }

    @Test func framesNeverOverlapOrSkip() {
        #expect(LivePieces.frames(0, 12, fps: 60) == 720)
        #expect(LivePieces.frames(74, 80.3, fps: 60) == 378)
        // However the recording is cut, the pieces add up to the whole.
        let cuts = [0, 12, 24, 84, 96, 100.37]
        let sum = zip(cuts, cuts.dropFirst()).map { LivePieces.frames($0, $1, fps: 30) }.reduce(0, +)
        #expect(sum == LivePieces.frames(0, 100.37, fps: 30))
    }

    @Test func pieceArgsCutByFrameFromAnEarlierStart() {
        var s = AppSettings(); s.fps = 60; s.exportProfile = .share
        let a = LivePieces.args(raw: URL(fileURLWithPath: "/r/raw.mov"), start: 24, end: 36, s: s, out: URL(fileURLWithPath: "/r/live/0002.mp4"))
        let vf = a[a.firstIndex(of: "-vf")! + 1]
        #expect(a[a.firstIndex(of: "-ss")! + 1] == "22.000", "2 s of pre-roll")
        #expect(vf.hasPrefix("fps=60:start_time=0,trim=start_pts=1440:end_pts=2160,setpts=PTS-STARTPTS,scale="),
                "frame numbers on the whole file's grid")
        #expect(a.contains("-noaccurate_seek") && a.contains("-copyts"), "keeps the frame still on screen at the seek point")
        #expect(!vf.contains("tpad"), "pieces made while recording aren't padded")
        let tail = LivePieces.args(raw: URL(fileURLWithPath: "/r/raw.mov"), start: 36, end: 41.3, s: s, out: URL(fileURLWithPath: "/r/live/0003.mp4"), pad: true)
        #expect(tail[tail.firstIndex(of: "-vf")! + 1].hasSuffix("tpad=stop_mode=clone:stop=-1"))
        #expect(a[a.firstIndex(of: "-frames:v")! + 1] == "720")
        #expect(a.contains("libx264") && !a.contains("+faststart") && a.contains("-an"))
        #expect(a.contains("expr:gte(t,n_forced*2)"))
    }

    @Test func usedOnlyWithoutZoomAndSilenceCuts() {
        var s = AppSettings(); s.autoProcess = true; s.autoZoom = false; s.trimSilence = false
        #expect(LivePieces.notUsed(s) == nil)
        s.autoZoom = true
        #expect(LivePieces.notUsed(s)?.contains("Auto-zoom") == true)
        s.autoZoom = false; s.trimSilence = true
        #expect(LivePieces.notUsed(s) != nil)
        s.trimSilence = false; s.liveExport = false
        #expect(LivePieces.notUsed(s) == "Export while recording is off")
        #expect(AppSettings().liveExport, "on by default")
    }

    @Test func fallsBackWhenThePiecesDontFit() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: LivePieces.dir(dir), withIntermediateDirectories: true)
        try Data(count: 10).write(to: LivePieces.dir(dir).appendingPathComponent("0001.mp4"))
        var s = AppSettings(); s.autoZoom = false; s.trimSilence = false
        var r = Recording(title: "t", folder: dir.lastPathComponent, rawFile: "raw.mov", duration: 30)
        r.base = dir.deletingLastPathComponent().path
        var m = LivePieces.Manifest(key: LivePieces.key(s), fps: s.fps, pieces: [.init(file: "0001.mp4", start: 0, end: 12, frames: 720)], closed: true)
        #expect(LivePieces.unusable(m, rec: r, s: s, zooms: false) == nil)
        #expect(LivePieces.unusable(nil, rec: r, s: s, zooms: false) != nil)
        #expect(LivePieces.unusable(m, rec: r, s: s, zooms: true) == "auto-zoom is on")
        var other = s; other.exportProfile = .web
        #expect(LivePieces.unusable(m, rec: r, s: other, zooms: false) == "the export settings changed since the recording")
        var trimmed = r; trimmed.trimStart = 3
        #expect(LivePieces.unusable(m, rec: trimmed, s: s, zooms: false) == "the recording is trimmed")
        m.pieces.append(.init(file: "0002.mp4", start: 14, end: 24, frames: 600))
        #expect(LivePieces.unusable(m, rec: r, s: s, zooms: false)?.contains("missing") == true)
        m.pieces.removeLast(); m.closed = false
        #expect(LivePieces.unusable(m, rec: r, s: s, zooms: false) == "the recording didn't end normally")
    }
}

@Suite struct ResourceGateTests {
    @Test func eachReasonToWait() {
        typealias R = ResourceGate.Readings
        #expect(ResourceGate.wait(R(), onlyOnPower: false) == nil)
        #expect(ResourceGate.wait(R(droppedRecently: true), onlyOnPower: false) == "the recording dropped frames")
        #expect(ResourceGate.wait(R(cpuBusy: 0.75), onlyOnPower: false) == "the Mac is busy")
        #expect(ResourceGate.wait(R(cpuBusy: 0.5), onlyOnPower: false) == nil)
        #expect(ResourceGate.wait(R(thermal: .serious), onlyOnPower: false) == "the Mac is hot")
        #expect(ResourceGate.wait(R(thermal: .fair), onlyOnPower: false) == nil)
        #expect(ResourceGate.wait(R(memoryPressure: true), onlyOnPower: false) == "memory is low")
        #expect(ResourceGate.wait(R(lowPowerMode: true), onlyOnPower: false) == "Low Power Mode is on")
        #expect(ResourceGate.wait(R(onBattery: true), onlyOnPower: false) == nil, "battery is fine unless Only on power")
        #expect(ResourceGate.wait(R(onBattery: true), onlyOnPower: true) == "on battery")
        #expect(ResourceGate.wait(R(disk: .low), onlyOnPower: false) == "disk space is low")
    }
}

/// With real ffmpeg (skipped without it).
@Suite(.serialized) struct LiveExportFFmpegTests {
    static let ff = FFmpeg.path

    func run(_ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.ff!)
        p.arguments = ["-hide_banner", "-nostdin"] + args
        let e = Pipe(); p.standardError = e; p.standardOutput = e
        try p.run()
        let d = e.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }

    func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-livef-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Pieces cut at `cuts` from `raw`, joined, against one run over the whole file: the same frames, one by one.
    func comparePieces(raw: URL, cuts: [Double], fps: Int, in dir: URL) async throws -> (joined: [String], whole: [String]) {
        var s = AppSettings(); s.fps = fps; s.exportProfile = .share
        let lossless = ["-c:v", "libx264", "-preset", "ultrafast", "-qp", "0"]
        var pieces: [LivePieces.Piece] = []
        try FileManager.default.createDirectory(at: LivePieces.dir(dir), withIntermediateDirectories: true)
        for (i, (a, b)) in zip(cuts, cuts.dropFirst()).enumerated() {
            let name = String(format: "%04d.mp4", i + 1)
            try await LivePieces.run(LivePieces.args(raw: raw, start: a, end: b, s: s, out: LivePieces.dir(dir).appendingPathComponent(name),
                                                     codec: lossless, pad: i == cuts.count - 2), gentle: false)
            pieces.append(.init(file: name, start: a, end: b, frames: LivePieces.frames(a, b, fps: fps)))
        }
        let list = dir.appendingPathComponent("list.txt"), joined = dir.appendingPathComponent("joined.mp4")
        try LivePieces.listFile(pieces, in: LivePieces.dir(dir)).write(to: list, atomically: true, encoding: .utf8)
        try await LivePieces.run(LivePieces.joinArgs(list: list, out: joined), gentle: false)
        let whole = dir.appendingPathComponent("whole.mp4")
        _ = try run(["-i", raw.path, "-vf", "fps=\(fps):start_time=0," + Processor.videoFilter(.share)!] + lossless + [whole.path])
        func md5s(_ u: URL) throws -> [String] {
            try run(["-v", "error", "-i", u.path, "-map", "0:v:0", "-f", "framemd5", "-"]).split(separator: "\n")
                .filter { $0.hasPrefix("0,") }.map { String($0.split(separator: ",").last!).trimmingCharacters(in: .whitespaces) }
        }
        return (try md5s(joined), try md5s(whole))
    }

    @Test(.enabled(if: ff != nil)) func piecesGiveTheSameFramesAsOneRun() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // 31.3 s at 50 fps with a frame counter, so every frame differs; exported at 60 fps (frames are repeated,
        // and which ones depends on where the run starts, unless the pieces are cut right).
        let raw = dir.appendingPathComponent("raw.mov")
        _ = try run(["-f", "lavfi", "-i", "testsrc2=s=320x240:r=50:d=31.3", "-c:v", "libx264", "-g", "250", raw.path])
        let (a, b) = try await comparePieces(raw: raw, cuts: [0, 12, 24, 31.3], fps: 60, in: dir)
        #expect(a.count == LivePieces.frames(0, 31.3, fps: 60), "1878 frames, none lost or doubled at the joins")
        #expect(a.count == b.count)
        let differing = zip(a, b).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset)
        #expect(differing.isEmpty, "frames that differ from one run: \(differing.prefix(10))")
    }

    /// The capture writes no frames while the screen is still. A piece that starts in a still stretch must show the
    /// frame still on screen, not the next one (review on #38).
    @Test(.enabled(if: ff != nil)) func stillStretchesKeepTheFrameOnScreen() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Frames only at 0-0.5 s, 6-6.5 s and from 11 s; keyframes every 2 s of time and no B-frames, as the
        // capture writes them (AVVideoAllowFrameReorderingKey is off).
        let raw = dir.appendingPathComponent("raw.mov")
        _ = try run(["-f", "lavfi", "-i", "testsrc2=s=320x240:r=60:d=20",
                     "-vf", "select='lt(t,0.5)+between(t,6,6.5)+gte(t,11)'", "-fps_mode", "vfr",
                     "-c:v", "libx264", "-bf", "0", "-force_key_frames", "expr:gte(t,n_forced*2)", raw.path])
        let (a, b) = try await comparePieces(raw: raw, cuts: [0, 4, 8, 12, 20], fps: 60, in: dir)
        #expect(a.count == LivePieces.frames(0, 20, fps: 60))
        #expect(a.count == b.count)
        let differing = zip(a, b).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset)
        #expect(differing.isEmpty, "frames that differ from one run: \(differing.prefix(10))")
        #expect(a.count > 240 && a[240] == a[239], "4.0 s still shows the 0.48 s frame")
    }

    /// A piece that reads past what's written fails instead of freezing on its last frame (review on #38).
    @Test(.enabled(if: ff != nil)) func shortReadIsNotAPiece() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let raw = dir.appendingPathComponent("raw.mov")
        _ = try run(["-f", "lavfi", "-i", "testsrc2=s=320x240:r=30:d=15", "-c:v", "libx264", raw.path])
        var s = AppSettings(); s.fps = 30; s.exportProfile = .share
        await #expect(throws: LivePieces.PieceError.self) {
            _ = try await LivePieces.encode(raw: raw, recording: dir, index: 1, start: 0, end: 20, s: s, gentle: true)
        }
        #expect(!FileManager.default.fileExists(atPath: LivePieces.dir(dir).appendingPathComponent("0001.mp4").path))
        let tail = try await LivePieces.encode(raw: raw, recording: dir, index: 1, start: 0, end: 15.2, s: s, gentle: false, tail: true)
        #expect(tail.frames == 456, "the tail is padded to the end")
        let left = try FileManager.default.contentsOfDirectory(atPath: LivePieces.dir(dir).path).filter { $0.contains(".partial.") }
        #expect(left.isEmpty, "no partial files left: \(left)")
    }

    @Test(.enabled(if: ff != nil)) func cancelledBeforeStartRunsNothing() async throws {
        let t = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await LivePieces.run(["-f", "lavfi", "-i", "testsrc2=d=30", "-f", "null", "-"], gentle: true)
        }
        await #expect(throws: CancellationError.self) { _ = try await t.value }
    }

    @Test func readsFramesFromProgress() {
        #expect(LivePieces.framesWritten("frame=10\nfps=0\nprogress=continue\nframe=600\nprogress=end\n") == 600)
        #expect(LivePieces.framesWritten("") == nil)
    }

    @Test(.enabled(if: ff != nil)) func finishedExportKeepsPictureAndSoundTogether() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Black, then white from 17.0 s; silence, then a tone from 17.0 s. A recording of 23.5 s.
        let raw = dir.appendingPathComponent("raw.mov")
        _ = try run(["-f", "lavfi", "-i", "color=black:s=320x240:r=50:d=23.5", "-f", "lavfi", "-i", "color=white:s=320x240:r=50:d=23.5",
                     "-f", "lavfi", "-i", "aevalsrc='if(gte(t,17),0.5*sin(2*PI*440*t),0)':s=48000:d=23.5",
                     "-filter_complex", "[0:v][1:v]overlay=enable='gte(t,17)'[v]", "-map", "[v]", "-map", "2:a",
                     "-c:v", "libx264", "-c:a", "aac", raw.path])
        var s = AppSettings()
        s.fps = 30; s.exportProfile = .share; s.autoZoom = false; s.trimSilence = false; s.echoCancel = false
        var rec = Recording(title: "t", folder: dir.lastPathComponent, rawFile: "raw.mov", duration: 23.5, hasMic: true, hasSystem: false)
        rec.base = dir.deletingLastPathComponent().path
        // Two pieces made "while recording", the rest at the end.
        var m = LivePieces.Manifest(key: LivePieces.key(s), fps: s.fps)
        m.pieces.append(try await LivePieces.encode(raw: raw, recording: dir, index: 1, start: 0, end: 10, s: s, gentle: true))
        m.pieces.append(try await LivePieces.encode(raw: raw, recording: dir, index: 2, start: 10, end: 20, s: s, gentle: true))
        m.closed = true
        try LivePieces.save(m, dir)
        #expect(LivePieces.unusable(LivePieces.load(dir), rec: rec, s: s, zooms: false) == nil)
        let video = try await LivePieces.finish(rec: rec, manifest: m, s: s) { _ in }
        #expect(LivePieces.load(dir)?.doneUntil == 23.5)
        let out = try await Processor.run(rec: rec, settings: s, videoSource: video, copyVideo: true) { _ in }
        let final = dir.appendingPathComponent(out.file)
        let probe = try run(["-i", final.path, "-vf", "blackdetect=d=0.5:pix_th=0.1", "-af", "silencedetect=n=-40dB:d=0.5", "-f", "null", "-"])
        func value(_ key: String) -> Double? {
            guard let r = probe.range(of: key + ":") else { return nil }
            return Double(probe[r.upperBound...].prefix(while: { $0 == " " || $0.isNumber || $0 == "." }).trimmingCharacters(in: .whitespaces))
        }
        let picture = try #require(value("black_end")), sound = try #require(value("silence_end"))
        #expect(abs(picture - 17) < 0.05, "white at \(picture)")
        #expect(abs(sound - picture) < 1.0 / 30 + 0.025, "picture \(picture) and sound \(sound) together")
        let dur = try run(["-i", final.path])
        #expect(dur.contains("Duration: 00:00:23.5"), "the whole recording: \(dur.split(separator: "\n").first { $0.contains("Duration") } ?? "")")
        #expect(try String(contentsOf: rec.logURL, encoding: .utf8).contains("-c:v copy"), "the video was copied, not encoded again")
    }
}

import AVFoundation
import CoreVideo

/// The raw file is read while AVAssetWriter is still writing it (10 s fragments, as RecordingEngine writes it).
@Suite struct GrowingFileTests {
    @Test(.enabled(if: FFmpeg.path != nil)) func piecesReadAFileStillBeingWritten() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-grow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let raw = dir.appendingPathComponent("raw.mov")
        let w = try AVAssetWriter(outputURL: raw, fileType: .mov)
        w.movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 600)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240])
        input.expectsMediaDataInRealTime = true
        let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320,
            kCVPixelBufferHeightKey as String: 240])
        w.add(input)
        #expect(w.startWriting())
        w.startSession(atSourceTime: .zero)
        func append(_ i: Int) async throws {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, ad.pixelBufferPool!, &pb)
            CVPixelBufferLockBaseAddress(pb!, [])
            memset(CVPixelBufferGetBaseAddress(pb!), Int32(i % 256), CVPixelBufferGetDataSize(pb!))
            CVPixelBufferUnlockBaseAddress(pb!, [])
            #expect(ad.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30)))
        }
        for i in 0..<(26 * 30) { try await append(i) }   // 26 s written, still open
        try await Task.sleep(nanoseconds: 500_000_000)
        var s = AppSettings(); s.fps = 30; s.exportProfile = .share
        let piece = try await LivePieces.encode(raw: raw, recording: dir, index: 1, start: 0, end: 12, s: s, gentle: true)
        let count = try frameCount(LivePieces.dir(dir).appendingPathComponent(piece.file))
        #expect(count == 360, "12 s at 30 fps from the open file: \(count)")
        for i in (26 * 30)..<(30 * 30) { try await append(i) }
        input.markAsFinished()
        await w.finishWriting()
        #expect(w.status == .completed)
    }

    func frameCount(_ u: URL) throws -> Int {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: FFmpeg.path!.replacingOccurrences(of: "ffmpeg", with: "ffprobe"))
        p.arguments = ["-v", "error", "-count_frames", "-select_streams", "v", "-show_entries", "stream=nb_read_frames", "-of", "csv=p=0", u.path]
        let o = Pipe(); p.standardOutput = o
        try p.run(); p.waitUntilExit()
        return Int(String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
    }
}
