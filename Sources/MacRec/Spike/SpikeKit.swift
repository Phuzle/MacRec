import Foundation
import AVFoundation

/// Spike (measure only): shared pieces of the headless benches `--speaker-bench`, `--lang-bench` and
/// `--translate-bench`. Nothing here is used by the app itself.
///
/// Every bench takes either MacRec recordings (a recording folder or its raw.mov) or WAV files:
/// `--mic a.wav --system b.wav` (either may be left out), and writes what it makes to `--out <dir>`.
enum SpikeKit {
    // MARK: Arguments

    struct Args {
        let positional: [String]
        let options: [String: String]
        let flags: Set<String>

        /// `flag` names options that take no value.
        init(_ all: [String], after tool: String, flags known: Set<String> = []) {
            var pos: [String] = [], opt: [String: String] = [:], fl: Set<String> = []
            var rest = Array(all.drop { $0 != tool }.dropFirst())
            while !rest.isEmpty {
                let a = rest.removeFirst()
                if a.hasPrefix("--") {
                    let k = String(a.dropFirst(2))
                    if known.contains(k) || rest.first.map({ $0.hasPrefix("--") }) ?? true { fl.insert(k) } else { opt[k] = rest.removeFirst() }
                } else { pos.append(a) }
            }
            positional = pos; options = opt; flags = fl
        }

        subscript(_ k: String) -> String? { options[k] }
        func url(_ k: String) -> URL? { options[k].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } }
        func double(_ k: String, _ d: Double) -> Double { options[k].flatMap(Double.init) ?? d }
        func int(_ k: String, _ d: Int) -> Int { options[k].flatMap(Int.init) ?? d }
    }

    // MARK: Inputs

    /// One audio track as 16 kHz mono WAV, with optional who-spoke-when labels.
    struct Track {
        let role: String        // "mic" or "system"
        let wav: URL
        let rttm: URL?
    }

    /// A recording (or a pair of WAVs standing for one).
    struct Input {
        let name: String
        let tracks: [Track]
    }

    /// Recording N (1-based) from the arguments: the Nth positional recording, else `--mic`/`--system`
    /// (`--mic2`/`--system2` for the second). Labels: `--mic-rttm`, `--system-rttm` (`--mic2-rttm`, ...).
    static func input(_ a: Args, index n: Int, work: URL) async throws -> Input? {
        let sfx = n == 1 ? "" : "\(n)"
        if a.positional.count >= n {
            return try await recording(URL(fileURLWithPath: (a.positional[n - 1] as NSString).expandingTildeInPath), work: work)
        }
        var tracks: [Track] = []
        for role in ["mic", "system"] {
            if let w = a.url(role + sfx) { tracks.append(Track(role: role, wav: w, rttm: a.url("\(role)\(sfx)-rttm"))) }
        }
        guard !tracks.isEmpty else { return nil }
        let name = a["name\(sfx)"] ?? tracks[0].wav.deletingLastPathComponent().lastPathComponent
        return Input(name: name, tracks: tracks)
    }

    /// A MacRec recording: its raw.mov's audio tracks, each pulled out as 16 kHz mono WAV into `work`.
    static func recording(_ url: URL, work: URL) async throws -> Input {
        var raw = url
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            raw = url.appendingPathComponent("raw.mov")
        }
        let asset = AVURLAsset(url: raw)
        let audio = try await asset.loadTracks(withMediaType: .audio).count
        let chosen = Transcriber.tracks(hasSystem: audio >= 2, hasMic: audio >= 1, which: .both)
        let name = raw.deletingLastPathComponent().lastPathComponent
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        var tracks: [Track] = []
        for t in chosen {
            let role = t.speaker == .you ? "mic" : "system"
            let wav = work.appendingPathComponent("\(name)-\(role).wav")
            if !FileManager.default.fileExists(atPath: wav.path) { try await Transcriber.extract(raw: raw, stream: t.index, to: wav) }
            tracks.append(Track(role: role, wav: wav, rttm: nil))
        }
        return Input(name: name, tracks: tracks.sorted { $0.role < $1.role })
    }

    /// Where a bench writes: `--out`, else the current directory's `spike-out`.
    static func outDir(_ a: Args) -> URL {
        let u = a.url("out") ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("spike-out")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    // MARK: Audio

    static let sampleRate = 16000.0

    /// A WAV (any rate / channels) as 16 kHz mono floats.
    static func samples(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
        let src = file.processingFormat
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: src, frameCapacity: AVAudioFrameCount(file.length)) else { return [] }
        try file.read(into: inBuf)
        if src.sampleRate == sampleRate, src.channelCount == 1 {
            return Array(UnsafeBufferPointer(start: inBuf.floatChannelData![0], count: Int(inBuf.frameLength)))
        }
        guard let conv = AVAudioConverter(from: src, to: target) else { return [] }
        let cap = AVAudioFrameCount(Double(inBuf.frameLength) * sampleRate / src.sampleRate) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: cap) else { return [] }
        var fed = false
        var err: NSError?
        conv.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true; status.pointee = .haveData; return inBuf
        }
        if let err { throw err }
        return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
    }

    static func slice(_ x: [Float], _ s: Double, _ e: Double) -> [Float] {
        let a = max(0, min(x.count, Int(s * sampleRate))), b = max(a, min(x.count, Int(e * sampleRate)))
        return Array(x[a..<b])
    }

    // MARK: Turns and labels

    struct Turn: Hashable {
        var start: Double
        var end: Double
        var speaker: String
        var duration: Double { end - start }
    }

    static func readRTTM(_ url: URL) -> [Turn] {
        guard let s = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return s.split(separator: "\n").compactMap { line in
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            guard f.count >= 8, f[0] == "SPEAKER", let st = Double(f[3]), let d = Double(f[4]) else { return nil }
            return Turn(start: st, end: st + d, speaker: String(f[7]))
        }
    }

    static func overlap(_ a: Turn, _ b: Turn) -> Double { max(0, min(a.end, b.end) - max(a.start, b.start)) }

    /// Total time two sets of turns are both active.
    static func coActive(_ a: [Turn], _ b: [Turn]) -> Double {
        var t = 0.0
        for x in a { for y in b { t += overlap(x, y) } }
        return t
    }

    // MARK: Measuring

    static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    /// Peak resident memory of this process so far, in MiB.
    static func peakMiB() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_maxrss) / 1_048_576
    }

    /// Memory this process uses now (what Activity Monitor shows), in MiB.
    static func footprintMiB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : .nan
    }

    static func cpuSeconds() -> Double { CaptionBench.cpuSeconds() }

    static func percentile(_ a: [Double], _ q: Double) -> Double {
        guard !a.isEmpty else { return .nan }
        let s = a.sorted()
        return s[min(s.count - 1, max(0, Int((Double(s.count - 1) * q).rounded())))]
    }

    static func f(_ x: Double, _ d: Int = 2) -> String { x.isFinite ? String(format: "%.\(d)f", x) : "-" }

    // MARK: Text scores

    /// Lowercased words with punctuation (Latin and Devanagari) removed, NFC.
    static func words(_ s: String) -> [String] {
        let t = s.precomposedStringWithCanonicalMapping.lowercased()
        var out = "", keepMarks = CharacterSet.letters.union(.decimalDigits).union(.nonBaseCharacters)
        keepMarks.insert(charactersIn: "'")
        for u in t.unicodeScalars { out.unicodeScalars.append(keepMarks.contains(u) ? u : " ") }
        return out.split(separator: " ").map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "'")) }.filter { !$0.isEmpty }
    }

    /// Word edit distance (substitutions + deletions + insertions) and the reference length.
    static func wordErrors(ref: [String], hyp: [String]) -> (errors: Int, words: Int) {
        if ref.isEmpty { return (hyp.count, 0) }
        var prev = Array(0...hyp.count), cur = [Int](repeating: 0, count: hyp.count + 1)
        for i in 1...ref.count {
            cur[0] = i
            if !hyp.isEmpty {
                for j in 1...hyp.count {
                    cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (ref[i - 1] == hyp[j - 1] ? 0 : 1))
                }
            }
            swap(&prev, &cur)
        }
        return (prev[hyp.count], ref.count)
    }

    /// chrF statistics of one sentence: per character n-gram order 1...6, (matches, hypothesis n-grams, reference n-grams).
    /// Whitespace is removed, as sacreBLEU's default chrF does. Sum them over a corpus, then score with `chrF(_:)`.
    static func chrFStats(hyp: String, ref: String, order: Int = 6) -> [[Int]] {
        func grams(_ c: [Character], _ n: Int) -> [String: Int] {
            guard c.count >= n else { return [:] }
            var d: [String: Int] = [:]
            for i in 0...(c.count - n) { d[String(c[i..<(i + n)]), default: 0] += 1 }
            return d
        }
        let hc = Array(hyp.filter { !$0.isWhitespace }), rc = Array(ref.filter { !$0.isWhitespace })
        return (1...order).map { n in
            let h = grams(hc, n), g = grams(rc, n)
            return [h.reduce(0) { $0 + min($1.value, g[$1.key] ?? 0) }, h.values.reduce(0, +), g.values.reduce(0, +)]
        }
    }

    static func addStats(_ a: [[Int]], _ b: [[Int]]) -> [[Int]] {
        a.isEmpty ? b : zip(a, b).map { zip($0, $1).map(+) }
    }

    /// Corpus chrF (beta 2), 0...100, from summed `chrFStats`.
    static func chrF(_ st: [[Int]], beta: Double = 2) -> Double {
        guard !st.isEmpty else { return .nan }
        var p = 0.0, r = 0.0
        for o in st {
            p += o[1] > 0 ? Double(o[0]) / Double(o[1]) : 0
            r += o[2] > 0 ? Double(o[0]) / Double(o[2]) : 0
        }
        p /= Double(st.count); r /= Double(st.count)
        guard p + r > 0 else { return 0 }
        let b2 = beta * beta
        return 100 * (1 + b2) * p * r / (b2 * p + r)
    }

    static func cell(_ s: String) -> String { s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }

    static func write(_ text: String, to url: URL) {
        try? text.write(to: url, atomically: true, encoding: .utf8)
        print("wrote \(url.path)")
    }

    static func writeJSON(_ obj: Any, to url: URL) {
        // JSONSerialization throws an Objective-C exception on NaN / infinity: write those as null.
        func clean(_ v: Any) -> Any {
            switch v {
            case let d as Double: return d.isFinite ? d : NSNull()
            case let f as Float: return f.isFinite ? Double(f) : NSNull()
            case let a as [Any]: return a.map(clean)
            case let m as [String: Any]: return m.mapValues(clean)
            default: return v
            }
        }
        if let d = try? JSONSerialization.data(withJSONObject: clean(obj), options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: url) }
    }
}

extension SpikeKit {
    /// A script-independent key for comparing Hindi written in Devanagari with Hindi written in Latin letters:
    /// transliterated to Latin (ICU), accents removed, lowercased, then only the consonants kept (romanizations
    /// differ mostly in vowels: "yah" / "yeh", the inherent "a").
    static func skeleton(_ s: String) -> [Character] {
        let latin = (s.applyingTransform(StringTransform("Any-Latin"), reverse: false) ?? s)
            .applyingTransform(.stripDiacritics, reverse: false)?.lowercased() ?? s.lowercased()
        return latin.filter { $0.isLetter && $0.isASCII && !"aeiou".contains($0) }
    }

    /// Character edit distance and reference length.
    static func charErrors(ref: [Character], hyp: [Character]) -> (errors: Int, chars: Int) {
        if ref.isEmpty { return (hyp.count, 0) }
        var prev = Array(0...hyp.count), cur = [Int](repeating: 0, count: hyp.count + 1)
        for i in 1...ref.count {
            cur[0] = i
            if !hyp.isEmpty { for j in 1...hyp.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (ref[i - 1] == hyp[j - 1] ? 0 : 1)) } }
            swap(&prev, &cur)
        }
        return (prev[hyp.count], ref.count)
    }
}
