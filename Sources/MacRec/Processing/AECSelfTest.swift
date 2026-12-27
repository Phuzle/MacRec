import Foundation

/// Dev check: MacRec --aec-selftest <dir>  (dir has far.f32 and near.f32: 48 kHz mono float speech)
enum AECSelfTest {
    static func load(_ u: URL) -> [Float] {
        let d = try! Data(contentsOf: u); return d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
    static func run(dir: String) {
        let base = URL(fileURLWithPath: dir)
        var far = load(base.appendingPathComponent("far.f32")), nearRaw = load(base.appendingPathComponent("near.f32"))
        if ProcessInfo.processInfo.environment["AEC_NOISE"] != nil { far = far.map { _ in Float.random(in: -0.3...0.3) } }
        let n = min(far.count, 48000 * 24)
        let delay = Int(CommandLine.arguments.last.flatMap { Int($0) } ?? 150) * 48   // ms → samples
        let tailScale = Float(ProcessInfo.processInfo.environment["AEC_TAIL"] ?? "1") ?? 1
        // synthetic room: direct path + reflections + decaying tail
        var rng = SystemRandomNumberGenerator()
        var taps: [(Int, Float)] = [(delay, 0.4)]
        for i in 0..<80 { taps.append((delay + 200 + Int.random(in: 0..<10000, using: &rng), Float.random(in: -1...1) * 0.12 * tailScale * exp(-Float(i) / 40))) }
        var echo = [Float](repeating: 0, count: n)
        for (dly, g) in taps { for i in dly..<n { echo[i] += g * far[i - dly] } }
        for i in 0..<n { echo[i] = tanh(echo[i] * 1.5) / 1.5 }       // mild speaker nonlinearity
        var near = [Float](repeating: 0, count: n)
        let nearStart = 48000 * 12
        for i in nearStart..<n where i - nearStart < nearRaw.count { near[i] = nearRaw[i - nearStart] * 0.8 }
        var mic = [Float](repeating: 0, count: n)
        for i in 0..<n { mic[i] = echo[i] + near[i] + Float.random(in: -1...1, using: &rng) * 0.002 }
        func w(_ a: [Float], _ name: String) { try! a.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: base.appendingPathComponent(name)) }
        w(Array(far[0..<n]), "t_ref.f32"); w(mic, "t_mic.f32")
        let t0 = Date()
        let r = try! EchoCanceller.process(refURL: base.appendingPathComponent("t_ref.f32"), micURL: base.appendingPathComponent("t_mic.f32"),
                                            outURL: base.appendingPathComponent("t_out.f32"))
        let out = load(base.appendingPathComponent("t_out.f32"))
        func en(_ a: [Float], _ lo: Int, _ hi: Int) -> Double { a[lo..<hi].reduce(0) { $0 + Double($1 * $1) } }
        print("out samples:", out.count, "of", n, "firstNaN:", out.firstIndex { $0.isNaN } as Any, "max:", out.map { abs($0) }.filter { !$0.isNaN }.max() ?? 0)
        let s1 = 48000 * 4, s2 = 48000 * 11   // far-end only, after convergence
        let erle = 10 * log10(en(echo, s1, s2) / max(en(out, s1, s2), 1e-12))
        let hi = min(out.count, n)
        let resid = (nearStart..<hi).map { out[$0] - near[$0] }
        let nearE = en(near, nearStart, hi)
        let residE = resid.reduce(0.0) { $0 + Double($1 * $1) }
        let echoE = en(echo, nearStart, hi)
        print(String(format: "applied=%@ delay=%.1fms (true %dms) peakRatio=%.1f ERLE(far-only)=%.1f dB  runtime=%.1fs",
                     r.applied ? "yes" : "no", r.delayMs, delay / 48, r.peakRatio, erle, Date().timeIntervalSince(t0)))
        print(String(format: "double-talk: near/echo before=%.1f dB  near/error after=%.1f dB", 10 * log10(nearE / echoE), 10 * log10(nearE / max(residE, 1e-12))))
    }

    /// MacRec --process-test <folderName>   (a folder in the recordings folder, containing raw.mov with system+mic tracks)
    /// MACREC_RNNOISE=1 turns RNNoise on; MACREC_RNNOISE_MODEL=<path.rnnn> sets the model (needed outside the app bundle).
    static func processTest(folder: String) async {
        var rec = Recording(title: "t", folder: folder, rawFile: "raw.mov", duration: 24)
        rec.hasSystem = true; rec.hasMic = true; rec.base = Paths.recordings.path
        var st = AppSettings(); st.autoZoom = false
        let env = ProcessInfo.processInfo.environment
        st.rnnoiseEnabled = env["MACREC_RNNOISE"] == "1"
        st.rnnoiseModelPath = env["MACREC_RNNOISE_MODEL"] ?? ""
        print("rnnoise:", Processor.rnnoiseModel(st) ?? "off")
        do {
            let aec = try await Processor.cancelEcho(rec: rec) { _ in }
            print("aec:", aec?.note ?? "none (no echo detected)")
            let out = try await Processor.run(rec: rec, settings: st, micOverride: aec?.url) { _ in }
            if out.rnnoiseSkipped { print("note:", Processor.rnnoiseSkippedNote) }
            print("processed:", rec.dir.appendingPathComponent(out.file).path)
        } catch { print("failed:", error) }
    }
}
