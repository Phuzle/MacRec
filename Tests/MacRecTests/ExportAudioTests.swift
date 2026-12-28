import Foundation
import Testing
@testable import MacRec

/// The export's audio on real ffmpeg runs: its sample rate, and what happens when RNNoise makes NaN samples.
@Suite(.serialized) struct ExportAudioTests {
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

    /// A recording folder with a raw.mov of `seconds`: a moving picture and one mic track.
    func recording(seconds: Int) throws -> Recording {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-audio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = try run(["-f", "lavfi", "-i", "testsrc2=s=640x360:r=30:d=\(seconds)",
                     "-f", "lavfi", "-i", "sine=f=220:sample_rate=48000:d=\(seconds)",
                     "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "aac", dir.appendingPathComponent("raw.mov").path])
        var rec = Recording(title: "t", folder: dir.lastPathComponent, rawFile: "raw.mov", duration: Double(seconds),
                            hasMic: true, hasSystem: false)
        rec.base = dir.deletingLastPathComponent().path
        return rec
    }

    func settings() -> AppSettings {
        var s = AppSettings()
        s.fps = 30; s.exportProfile = .share; s.autoZoom = false; s.trimSilence = false; s.echoCancel = false
        s.normalizeLoudness = true
        return s
    }

    @Test(.enabled(if: ff != nil)) func exportAudioIs48kHz() async throws {
        let rec = try recording(seconds: 3)
        defer { try? FileManager.default.removeItem(at: rec.dir) }
        let out = try await Processor.run(rec: rec, settings: settings()) { _ in }
        let probe = try run(["-i", rec.dir.appendingPathComponent(out.file).path])
        #expect(probe.contains("48000 Hz"), "\(probe.split(separator: "\n").filter { $0.contains("Audio:") })")
    }

    #if DEBUG
    /// NaN audio stops ffmpeg at once, instead of after the whole video, and the export runs again without RNNoise.
    @Test(.enabled(if: ff != nil)) func nanAudioStopsTheRunEarly() async throws {
        let rec = try recording(seconds: 120)
        defer { try? FileManager.default.removeItem(at: rec.dir) }
        var s = settings()
        s.cleanAudio = true; s.rnnoiseEnabled = true
        s.rnnoiseModelPath = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/rnnoise/sh.rnnn").path
        #expect(Processor.rnnoiseModel(s) != nil)
        setenv("MACREC_FORCE_RNNOISE_NAN", "1", 1)
        defer { unsetenv("MACREC_FORCE_RNNOISE_NAN") }
        let out = try await Processor.run(rec: rec, settings: s) { _ in }
        #expect(out.rnnoiseSkipped)
        let log = try String(contentsOf: rec.logURL, encoding: .utf8)
        let first = try #require(log.components(separatedBy: "--- ffmpeg produced NaN audio").first)
        #expect(first.contains("--- stopped early"))
        // ffmpeg was stopped: it never finished the first run's 120 s of video.
        #expect(first.contains("received signal"), "the first run went to the end")
    }
    #endif
}
