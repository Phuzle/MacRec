import Foundation
import Accelerate

/// Offline acoustic echo cancellation for meeting recordings.
/// We have a perfect copy of what came out of the speakers (the system-audio track), so we can remove its echo from the mic track:
///   1. GCC-PHAT finds the speaker→mic delay and decides whether there is any echo at all (headphones ⇒ skip).
///   2. A partitioned-block frequency-domain adaptive filter (PBFDAF, 256 ms tail) subtracts the echo estimate.
///      Adaptation slows automatically during double-talk. Two passes: the first converges, the second produces output.
///   3. A light residual ducker attenuates blocks that are echo-dominated after subtraction.
/// Input/output: raw little-endian Float32, mono, 48 kHz.
enum EchoCanceller {
    struct Result { var applied: Bool; var delayMs: Double; var erleDb: Double; var peakRatio: Double }

    static let floorFrac: Float = 0.5      // regularization floor as a fraction of mean reference power
    static let B = 512, N = 1024, P = 24, sr = 48000.0
    static let constrainPerBlock = 1

    // MARK: DFT helper

    final class DFT {
        let n: Int
        let fwd: vDSP_DFT_Setup, inv: vDSP_DFT_Setup
        init(_ n: Int) {
            self.n = n
            fwd = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .FORWARD)!
            inv = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .INVERSE)!
        }
        deinit { vDSP_DFT_DestroySetup(fwd); vDSP_DFT_DestroySetup(inv) }
        func forward(_ ir: UnsafePointer<Float>, _ ii: UnsafePointer<Float>, _ or: UnsafeMutablePointer<Float>, _ oi: UnsafeMutablePointer<Float>) {
            vDSP_DFT_Execute(fwd, ir, ii, or, oi)
        }
        func inverse(_ ir: UnsafePointer<Float>, _ ii: UnsafePointer<Float>, _ or: UnsafeMutablePointer<Float>, _ oi: UnsafeMutablePointer<Float>) {
            vDSP_DFT_Execute(inv, ir, ii, or, oi)
        }
    }

    // MARK: Delay estimation (GCC-PHAT)

    /// Returns (lag in samples where mic lags ref, peak-to-background ratio) or nil if there is no usable far-end signal.
    static func estimateDelay(x: UnsafeBufferPointer<Float>, d: UnsafeBufferPointer<Float>) -> (lag: Int, ratio: Double)? {
        let L = 1 << 17, back = 2400, maxLag = 72_000          // 2.7 s windows, search −50 ms … +1.5 s
        let M = 2 * L
        guard x.count > L + back, d.count > M + back else {
            return x.count > 1 << 15 ? estimateDelayShort(x: x, d: d) : nil
        }
        // pick the loudest non-overlapping windows of the reference
        let hop = L / 2
        var cands: [(start: Int, e: Float)] = []
        var s = back
        while s + M <= d.count && s + L <= x.count {
            var e: Float = 0; vDSP_svesq(x.baseAddress! + s, 1, &e, vDSP_Length(L)); cands.append((s, e)); s += hop
        }
        cands.sort { $0.e > $1.e }
        var chosen: [Int] = []
        for c in cands where c.e / Float(L) > 1e-6 {
            if chosen.allSatisfy({ abs($0 - c.start) >= L }) { chosen.append(c.start) }
            if chosen.count == 4 { break }
        }
        guard !chosen.isEmpty else { return nil }
        let dft = DFT(M)
        var lags: [Int] = [], ratios: [Double] = []
        for start in chosen {
            if let r = phat(dft: dft, x: x.baseAddress! + start, xl: L, d: d.baseAddress! + start - back, dl: M, back: back, maxLag: maxLag) {
                lags.append(r.lag); ratios.append(r.ratio)
            }
        }
        guard !lags.isEmpty else { return nil }
        // Echo is a *consistent* delay: windows must agree (±2 samples). Unrelated speech gives scattered, boundary-hugging peaks.
        var bestGroup: [Int] = []
        for i in lags.indices {
            let g = lags.indices.filter { abs(lags[$0] - lags[i]) <= 2 && ratios[$0] > 9 }
            if g.count > bestGroup.count { bestGroup = g }
        }
        let need = lags.count >= 3 ? 2 : 1
        guard bestGroup.count >= need else { return (lags[0], 1) }
        let top = bestGroup.max { ratios[$0] < ratios[$1] }!
        return (lags[top], ratios[top])
    }

    private static func estimateDelayShort(x: UnsafeBufferPointer<Float>, d: UnsafeBufferPointer<Float>) -> (lag: Int, ratio: Double)? {
        let L = min(x.count, d.count) / 2
        guard L > 8192 else { return nil }
        var m = 1; while m < 2 * L { m <<= 1 }
        let dft = DFT(m)
        let r = phat(dft: dft, x: x.baseAddress!, xl: L, d: d.baseAddress!, dl: min(d.count, m), back: 0, maxLag: min(L, 72_000))
        return r.map { ($0.lag, $0.ratio) }
    }

    private static func phat(dft: DFT, x: UnsafePointer<Float>, xl: Int, d: UnsafePointer<Float>, dl: Int, back: Int, maxLag: Int) -> (lag: Int, ratio: Double)? {
        let M = dft.n
        let xr = UnsafeMutablePointer<Float>.allocate(capacity: M), xi = UnsafeMutablePointer<Float>.allocate(capacity: M)
        let dr = UnsafeMutablePointer<Float>.allocate(capacity: M), di = UnsafeMutablePointer<Float>.allocate(capacity: M)
        let zr = UnsafeMutablePointer<Float>.allocate(capacity: M)
        let Xr = UnsafeMutablePointer<Float>.allocate(capacity: M), Xi = UnsafeMutablePointer<Float>.allocate(capacity: M)
        let Dr = UnsafeMutablePointer<Float>.allocate(capacity: M), Di = UnsafeMutablePointer<Float>.allocate(capacity: M)
        let Rr = UnsafeMutablePointer<Float>.allocate(capacity: M), Ri = UnsafeMutablePointer<Float>.allocate(capacity: M)
        let or = UnsafeMutablePointer<Float>.allocate(capacity: M), oi = UnsafeMutablePointer<Float>.allocate(capacity: M)
        defer { [xr, xi, dr, di, zr, Xr, Xi, Dr, Di, Rr, Ri, or, oi].forEach { $0.deallocate() } }
        memset(xr, 0, M * 4); memset(xi, 0, M * 4); memset(dr, 0, M * 4); memset(di, 0, M * 4); memset(zr, 0, M * 4)
        memcpy(xr, x, min(xl, M) * 4); memcpy(dr, d, min(dl, M) * 4)
        dft.forward(xr, xi, Xr, Xi); dft.forward(dr, di, Dr, Di)
        // R = D · conj(X) / |D · conj(X)|
        for k in 0..<M {
            let a = Dr[k] * Xr[k] + Di[k] * Xi[k]
            let b = Di[k] * Xr[k] - Dr[k] * Xi[k]
            let mag = max(sqrtf(a * a + b * b), 1e-9)
            Rr[k] = a / mag; Ri[k] = b / mag
        }
        dft.inverse(Rr, Ri, or, oi)
        // lags τ' ∈ [0, maxLag + back]  ↔  τ = τ' − back
        let range = min(maxLag + back, M / 2)
        var peak: Float = 0, pk = 0
        var sumsq: Float = 0
        for t in 0..<range { let v = abs(or[t]) / Float(M); sumsq += v * v; if v > peak { peak = v; pk = t } }
        let rms = sqrtf(sumsq / Float(range))
        guard rms > 0 else { return nil }
        // refine: exclude ±3 samples around the peak from the background estimate
        var bg: Float = 0; var cnt = 0
        for t in 0..<range where abs(t - pk) > 3 { let v = abs(or[t]) / Float(M); bg += v * v; cnt += 1 }
        let bgRms = sqrtf(bg / Float(max(cnt, 1)))
        return (pk - back, Double(peak / max(bgRms, 1e-12)))
    }

    // MARK: Adaptive filter

    final class Filter {
        let dft = DFT(N)
        let W_r: UnsafeMutablePointer<Float>, W_i: UnsafeMutablePointer<Float>
        let X_r: UnsafeMutablePointer<Float>, X_i: UnsafeMutablePointer<Float>
        let Ptot: UnsafeMutablePointer<Float>
        let a1: UnsafeMutablePointer<Float>, a2: UnsafeMutablePointer<Float>, a3: UnsafeMutablePointer<Float>, a4: UnsafeMutablePointer<Float>
        let Yr: UnsafeMutablePointer<Float>, Yi: UnsafeMutablePointer<Float>
        let Er: UnsafeMutablePointer<Float>, Ei: UnsafeMutablePointer<Float>
        let Gr: UnsafeMutablePointer<Float>, Gi: UnsafeMutablePointer<Float>
        let S: UnsafeMutablePointer<Float>
        let zeros: UnsafeMutablePointer<Float>
        nonisolated(unsafe) static var resets = 0
        var xPrev = [Float](repeating: 0, count: B)
        var slot = 0, blockIndex = 0

        init() {
            func mk(_ n: Int) -> UnsafeMutablePointer<Float> { let p = UnsafeMutablePointer<Float>.allocate(capacity: n); p.initialize(repeating: 0, count: n); return p }
            W_r = mk(P * N); W_i = mk(P * N); X_r = mk(P * N); X_i = mk(P * N); Ptot = mk(N)
            a1 = mk(N); a2 = mk(N); a3 = mk(N); a4 = mk(N); Yr = mk(N); Yi = mk(N); Er = mk(N); Ei = mk(N); Gr = mk(N); Gi = mk(N); S = mk(N); zeros = mk(N)
        }
        deinit { [W_r, W_i, X_r, X_i, Ptot, a1, a2, a3, a4, Yr, Yi, Er, Ei, Gr, Gi, S, zeros].forEach { $0.deallocate() } }

        /// Clears the reference history (keeps learned weights) – used between passes.
        func resetState() {
            memset(X_r, 0, P * N * 4); memset(X_i, 0, P * N * 4); memset(Ptot, 0, N * 4)
            xPrev = [Float](repeating: 0, count: B); slot = 0; blockIndex = 0
        }

        struct Stats { var xPow: Float; var dPow: Float; var yPow: Float; var ePow: Float }

        /// One block: x = reference (B), d = mic (B) → e (B) and ŷ (B).
        func step(x: UnsafePointer<Float>, d: UnsafePointer<Float>, e: UnsafeMutablePointer<Float>, yhat: UnsafeMutablePointer<Float>, adapt: Bool, mu: Float) -> Stats {
            // 1. spectrum of [xPrev | x]
            _ = xPrev.withUnsafeBufferPointer { memcpy(a1, $0.baseAddress!, B * 4) }
            memcpy(a1 + B, x, B * 4); memset(a2, 0, N * 4)
            slot = (slot + 1) % P
            let sr_ = X_r + slot * N, si_ = X_i + slot * N
            // drop oldest power, add newest
            var neg: Float = -1
            vDSP_vsq(sr_, 1, a3, 1, vDSP_Length(N)); vDSP_vsq(si_, 1, a4, 1, vDSP_Length(N)); vDSP_vadd(a3, 1, a4, 1, a3, 1, vDSP_Length(N))
            vDSP_vsma(a3, 1, &neg, Ptot, 1, Ptot, 1, vDSP_Length(N))
            dft.forward(a1, a2, sr_, si_)
            vDSP_vsq(sr_, 1, a3, 1, vDSP_Length(N)); vDSP_vsq(si_, 1, a4, 1, vDSP_Length(N)); vDSP_vadd(a3, 1, a4, 1, a3, 1, vDSP_Length(N))
            vDSP_vadd(a3, 1, Ptot, 1, Ptot, 1, vDSP_Length(N))
            var lo: Float = 0, hi: Float = .greatestFiniteMagnitude
            vDSP_vclip(Ptot, 1, &lo, &hi, Ptot, 1, vDSP_Length(N))
            xPrev.withUnsafeMutableBufferPointer { _ = memcpy($0.baseAddress!, x, B * 4) }

            // 2. Y = Σ W_p · X_{n−p}
            memset(Yr, 0, N * 4); memset(Yi, 0, N * 4)
            var Y = DSPSplitComplex(realp: Yr, imagp: Yi)
            for p in 0..<P {
                let q = (slot - p + P) % P
                var w = DSPSplitComplex(realp: W_r + p * N, imagp: W_i + p * N)
                var xs = DSPSplitComplex(realp: X_r + q * N, imagp: X_i + q * N)
                vDSP_zvma(&w, 1, &xs, 1, &Y, 1, &Y, 1, vDSP_Length(N))
            }
            // 3. ŷ = last B samples of IFFT(Y)
            dft.inverse(Yr, Yi, a1, a2)
            var inv = 1 / Float(N)
            vDSP_vsmul(a1 + B, 1, &inv, yhat, 1, vDSP_Length(B))
            // 4. e = d − ŷ
            vDSP_vsub(yhat, 1, d, 1, e, 1, vDSP_Length(B))

            var xPow: Float = 0, dPow: Float = 0, yPow: Float = 0, ePow: Float = 0
            vDSP_svesq(x, 1, &xPow, vDSP_Length(B)); vDSP_svesq(d, 1, &dPow, vDSP_Length(B))
            vDSP_svesq(yhat, 1, &yPow, vDSP_Length(B)); vDSP_svesq(e, 1, &ePow, vDSP_Length(B))
            blockIndex += 1
            if !ePow.isFinite || ePow > 4 * dPow + 1e-6 {          // diverged: reset weights, output mic untouched
                Filter.resets += 1
                memset(W_r, 0, P * N * 4); memset(W_i, 0, P * N * 4)
                memcpy(e, d, B * 4); memset(yhat, 0, B * 4)
                return Stats(xPow: xPow, dPow: dPow, yPow: 0, ePow: dPow)
            }
            guard adapt else { return Stats(xPow: xPow, dPow: dPow, yPow: yPow, ePow: ePow) }

            // 5. error spectrum (zero-padded in the first half)
            memset(a1, 0, B * 4); memcpy(a1 + B, e, B * 4); memset(a2, 0, N * 4)
            dft.forward(a1, a2, Er, Ei)

            // double-talk aware step: tends to 0 when the mic is much louder than the echo estimate
            let c = 0.1 * xPow
            let muEff = mu * min(1, (yPow + c) / (dPow + c + 1e-12))
            let delta: Float = 0.5
            // S[k] = μ / (Ptot[k] + δ)
            var meanP: Float = 0; vDSP_meanv(Ptot, 1, &meanP, vDSP_Length(N))
            var dl = delta + EchoCanceller.floorFrac * meanP, mu_ = muEff
            vDSP_vsadd(Ptot, 1, &dl, a3, 1, vDSP_Length(N))
            vDSP_svdiv(&mu_, a3, 1, S, 1, vDSP_Length(N))
            var E = DSPSplitComplex(realp: Er, imagp: Ei)
            var G = DSPSplitComplex(realp: Gr, imagp: Gi)
            for p in 0..<P {
                let q = (slot - p + P) % P
                var xs = DSPSplitComplex(realp: X_r + q * N, imagp: X_i + q * N)
                vDSP_zvmul(&xs, 1, &E, 1, &G, 1, vDSP_Length(N), -1)       // conj(X)·E
                vDSP_vmul(Gr, 1, S, 1, Gr, 1, vDSP_Length(N)); vDSP_vmul(Gi, 1, S, 1, Gi, 1, vDSP_Length(N))
                vDSP_vadd(W_r + p * N, 1, Gr, 1, W_r + p * N, 1, vDSP_Length(N))
                vDSP_vadd(W_i + p * N, 1, Gi, 1, W_i + p * N, 1, vDSP_Length(N))
            }
            // 6. gradient constraint (zero the time-domain tail of the weights) on `Self.constrainPerBlock` partitions per block, round-robin
            for j in 0..<EchoCanceller.constrainPerBlock {
                let c0 = (blockIndex * EchoCanceller.constrainPerBlock + j) % P
                dft.inverse(W_r + c0 * N, W_i + c0 * N, a1, a2)
                vDSP_vsmul(a1, 1, &inv, a1, 1, vDSP_Length(B)); memset(a1 + B, 0, B * 4); memset(a2, 0, N * 4)
                dft.forward(a1, a2, W_r + c0 * N, W_i + c0 * N)
            }
            return Stats(xPow: xPow, dPow: dPow, yPow: yPow, ePow: ePow)
        }
    }

    // MARK: Driver

    static func process(refURL: URL, micURL: URL, outURL: URL, progress: @escaping (Double) -> Void = { _ in }) throws -> Result {
        let rm = try Data(contentsOf: refURL, options: .alwaysMapped)
        let dm = try Data(contentsOf: micURL, options: .alwaysMapped)
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        let out = try FileHandle(forWritingTo: outURL)
        defer { try? out.close() }

        return try rm.withUnsafeBytes { rraw -> Result in
            try dm.withUnsafeBytes { draw -> Result in
                let x = rraw.bindMemory(to: Float.self), d = draw.bindMemory(to: Float.self)
                func passthrough(_ r: Result) throws -> Result { try out.write(contentsOf: Data(buffer: d)); return r }

                guard let est = estimateDelay(x: x, d: d) else {
                    return try passthrough(Result(applied: false, delayMs: 0, erleDb: 0, peakRatio: 0))
                }
                let delayMs = Double(est.lag) / sr * 1000
                guard est.ratio > 9 else {      // no coherent echo ⇒ headphones or silent far end
                    return try passthrough(Result(applied: false, delayMs: delayMs, erleDb: 0, peakRatio: est.ratio))
                }
                let shift = est.lag - 480       // leave a 10 ms head-room before the main echo tap
                let nBlocks = (d.count + B - 1) / B

                let filter = Filter()
                var xb = [Float](repeating: 0, count: B), db = [Float](repeating: 0, count: B)
                var e = [Float](repeating: 0, count: B), yh = [Float](repeating: 0, count: B)

                func fill(_ buf: inout [Float], _ src: UnsafeBufferPointer<Float>, start: Int) {
                    for i in 0..<B { let j = start + i; buf[i] = (j >= 0 && j < src.count) ? src[j] : 0 }
                }

                var sumD: Double = 0, sumE: Double = 0
                let passes = 4          // offline: warm the filter up on the whole recording, emit on the last pass
                for pass in 0..<passes {
                    filter.resetState()
                    var gain: Float = 1
                    var outBuf = Data(); outBuf.reserveCapacity(B * 4 * 256)
                    sumD = 0; sumE = 0
                    for n in 0..<nBlocks {
                        fill(&xb, x, start: n * B - shift); fill(&db, d, start: n * B)
                        let far = xb.withUnsafeBufferPointer { p -> Bool in var s: Float = 0; vDSP_svesq(p.baseAddress!, 1, &s, vDSP_Length(B)); return s / Float(B) > 1e-4 }
                        let st = xb.withUnsafeBufferPointer { xp in db.withUnsafeBufferPointer { dp in
                            e.withUnsafeMutableBufferPointer { ep in yh.withUnsafeMutableBufferPointer { yp in
                                filter.step(x: xp.baseAddress!, d: dp.baseAddress!, e: ep.baseAddress!, yhat: yp.baseAddress!, adapt: far, mu: 0.5)
                            } }
                        } }
                        if pass == passes - 1 {
                            // residual ducker: echo-dominated blocks (e much smaller than the echo estimate) get attenuated
                            var target: Float = 1
                            if far && st.yPow > 1e-9 && st.ePow < 0.35 * st.yPow { target = 0.3 }
                            let g0 = gain; gain += (target - gain) * (target < gain ? 0.6 : 0.15)
                            for i in 0..<B { e[i] *= g0 + (gain - g0) * Float(i) / Float(B) }
                            if far { sumD += Double(st.dPow); sumE += Double(st.ePow) * Double(gain * gain) }
                            e.withUnsafeBufferPointer { outBuf.append(UnsafeBufferPointer(start: $0.baseAddress!, count: B)) }
                            if outBuf.count >= B * 4 * 256 { try out.write(contentsOf: outBuf); outBuf.removeAll(keepingCapacity: true) }
                        }
                        if n % 400 == 0 { progress((Double(pass) + Double(n) / Double(nBlocks)) / Double(passes)) }
                    }
                    if pass == passes - 1 {
                        // trim padding of the last block
                        let extra = nBlocks * B - d.count
                        if extra > 0 && outBuf.count >= extra * 4 { outBuf.removeLast(extra * 4) }
                        try out.write(contentsOf: outBuf)
                    }
                }
                let erle = sumE > 0 ? 10 * log10(max(sumD / sumE, 1)) : 0
                return Result(applied: true, delayMs: delayMs, erleDb: erle, peakRatio: est.ratio)
            }
        }
    }
}
