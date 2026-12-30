import Foundation
import AVFoundation
import CoreMedia

/// Dev tool (`MacRec --caption-bench <speech audio> [tracks]`): feeds a speech file through the live captions'
/// analyzers in real time, in buffers like the capture's, and prints how far the captions run behind the audio and
/// how much CPU this process used. The speech engine's own work may run in a system process; measure that from
/// outside (`ps`), around the run.
enum CaptionBench {
    static func run(file: URL, tracks: Int) async {
        guard #available(macOS 26, *), Transcriber.availability == .available else {
            print("caption bench: \(Transcriber.availability.reason ?? "unavailable")"); return
        }
        do {
            guard let lang = await Transcriber.resolveLanguage(nil) else { print("caption bench: no language"); return }
            try await Transcriber.installModel(language: lang) { _ in }
            let audio = try AVAudioFile(forReading: file)
            let fmt = audio.processingFormat
            let stats = Stats()
            var analyzers: [TrackAnalyzer] = []
            let speakers: [Transcript.Speaker] = tracks > 1 ? [.you, .others] : [.you]
            for who in speakers {
                analyzers.append(try await TrackAnalyzer.start(speaker: who, language: lang) { r in stats.heard(r) })
            }
            let total = Double(audio.length) / fmt.sampleRate
            print(String(format: "caption bench: %@, %.0f s of audio, %d track(s), %.0f Hz %d ch", lang, total, speakers.count,
                         fmt.sampleRate, fmt.channelCount))
            let chunk: AVAudioFrameCount = 1024   // about what ScreenCaptureKit hands over at 48 kHz
            let cpu0 = cpuSeconds(), wall0 = Date()
            stats.begin(wall0)
            var pos: AVAudioFramePosition = 0
            var lastReport = 0.0
            while pos < audio.length {
                guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk) else { break }
                try audio.read(into: buf, frameCount: chunk)
                guard buf.frameLength > 0 else { break }
                let at = Double(pos) / fmt.sampleRate
                // Real time: wait until this buffer would have been captured.
                let due = wall0.addingTimeInterval(at + Double(buf.frameLength) / fmt.sampleRate)
                let wait = due.timeIntervalSinceNow
                if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
                for a in analyzers { a.feed(buf, at: CMTime(seconds: at, preferredTimescale: 48000)) }
                pos += AVAudioFramePosition(buf.frameLength)
                if at - lastReport >= 60 {
                    lastReport = at
                    let c = cpuSeconds() - cpu0
                    print(String(format: "  %4.0f s: this process %.1f%% of one core; %@", at, 100 * c / max(1, Date().timeIntervalSince(wall0)), stats.summary()))
                }
            }
            for a in analyzers { await a.finish() }
            let wall = Date().timeIntervalSince(wall0), c = cpuSeconds() - cpu0
            print(String(format: "caption bench done: %.0f s wall, this process %.1f s CPU (%.1f%% of one core); %@", wall, c, 100 * c / wall, stats.summary()))
            print("  last words: \(stats.lastText.suffix(120))")
        } catch {
            print("caption bench failed: \(error.localizedDescription)")
        }
    }

    static func cpuSeconds() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return s(u.ru_utime) + s(u.ru_stime)
    }

    /// How far behind the audio each result comes: the wall time it arrived, less the audio time its words end at.
    final class Stats: @unchecked Sendable {
        private let lock = NSLock()
        private var start = Date()
        private var volatileLags: [Double] = []
        private var finalLags: [Double] = []
        private(set) var lastText = ""

        func begin(_ d: Date) { lock.withLock { start = d } }

        func heard(_ r: LiveHeard) {
            lock.withLock {
                let lag = Date().timeIntervalSince(start) - r.end
                if r.isFinal { finalLags.append(lag); lastText = r.text } else { volatileLags.append(lag) }
            }
        }

        func summary() -> String {
            lock.withLock {
                func p(_ a: [Double], _ q: Double) -> Double {
                    guard !a.isEmpty else { return .nan }
                    let s = a.sorted(); return s[min(s.count - 1, Int(Double(s.count) * q))]
                }
                return String(format: "volatile delay median %.2f s, p90 %.2f s (%d); final delay median %.2f s, p90 %.2f s (%d)",
                              p(volatileLags, 0.5), p(volatileLags, 0.9), volatileLags.count,
                              p(finalLags, 0.5), p(finalLags, 0.9), finalLags.count)
            }
        }
    }
}
