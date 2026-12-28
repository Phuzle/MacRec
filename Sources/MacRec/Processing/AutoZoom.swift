import Foundation
import AVFoundation
import CoreImage
import CoreVideo

/// Where/when to zoom, derived from the cursor sidecar mapped onto the video timeline.
struct ZoomPlan {
    struct Pt { var t: Double; var x: Double; var y: Double }   // x,y normalized 0...1, origin top-left
    var moves: [Pt] = []
    var clicks: [Pt] = []
    var segments: [(start: Double, end: Double)] = []

    static func load(cursorURL: URL, duration: Double, burstsOnly: Bool = false) -> ZoomPlan? {
        guard let d = try? Data(contentsOf: cursorURL),
              let doc = try? JSONDecoder().decode(CursorTracker.Doc.self, from: d), doc.captureRect.count == 4,
              doc.captureRect[2] > 1, doc.captureRect[3] > 1 else { return nil }
        let (rx, ry, rw, rh) = (doc.captureRect[0], doc.captureRect[1], doc.captureRect[2], doc.captureRect[3])
        var plan = ZoomPlan()
        let wr = (doc.windowRects ?? []).sorted { $0.t < $1.t }
        for e in doc.events {
            var shift = 0.0, inPause = false
            for p in doc.pauses where p.count == 2 {
                if e.t >= p[0] && e.t <= p[1] { inPause = true }
                if e.t > p[1] { shift += p[1] - p[0] }
            }
            let t = e.t - doc.firstFrameHost - shift
            guard !inPause, t >= 0, t <= duration else { continue }
            var (ox, oy, ow, oh) = (rx, ry, rw, rh)
            if !wr.isEmpty {   // window capture: use the window's position at this moment
                var lo = 0, hi = wr.count - 1
                while lo < hi { let m = (lo + hi + 1) / 2; if wr[m].t <= e.t { lo = m } else { hi = m - 1 } }
                (ox, oy, ow, oh) = (wr[lo].x, wr[lo].y, wr[lo].w, wr[lo].h)
            }
            let nx = (e.x - ox) / ow, ny = (e.y - oy) / oh
            if e.kind == "down" {
                guard nx > -0.02, nx < 1.02, ny > -0.02, ny < 1.02 else { continue }
                plan.clicks.append(Pt(t: t, x: min(max(nx, 0), 1), y: min(max(ny, 0), 1)))
            } else {
                plan.moves.append(Pt(t: t, x: min(max(nx, 0), 1), y: min(max(ny, 0), 1)))
            }
        }
        guard !plan.clicks.isEmpty else { return nil }
        plan.clicks.sort { $0.t < $1.t }; plan.moves.sort { $0.t < $1.t }
        // Zoom window per click: start a bit early (we're offline), hold after; merge close ones.
        // Bursts: keep only clicks that have another click within 2 s (before or after).
        let zoomClicks = !burstsOnly ? plan.clicks : plan.clicks.enumerated().compactMap { i, c in
            let near = plan.clicks.enumerated().contains { j, o in j != i && abs(o.t - c.t) <= 2.0 }
            return near ? c : nil
        }
        guard !zoomClicks.isEmpty else { return nil }
        for c in zoomClicks {
            let seg = (start: max(0, c.t - 0.5), end: c.t + 1.8)
            if let last = plan.segments.last, seg.start <= last.end + 0.6 { plan.segments[plan.segments.count - 1].end = seg.end }
            else { plan.segments.append(seg) }
        }
        return plan
    }

    func isZoomed(at t: Double) -> Bool { segments.contains { t >= $0.start && t <= $0.end } }

    func cursor(at t: Double) -> (x: Double, y: Double) {
        guard !moves.isEmpty else { return (0.5, 0.5) }
        var lo = 0, hi = moves.count - 1
        while lo < hi { let m = (lo + hi) / 2; if moves[m].t < t { lo = m + 1 } else { hi = m } }
        if lo == 0 { return (moves[0].x, moves[0].y) }
        let a = moves[lo - 1], b = moves[lo]
        let f = b.t > a.t ? min(max((t - a.t) / (b.t - a.t), 0), 1) : 1
        return (a.x + (b.x - a.x) * f, a.y + (b.y - a.y) * f)
    }
}

/// Critically-damped spring follow (Unity-style SmoothDamp) for natural camera motion.
struct Damped {
    var value: Double, velocity = 0.0
    mutating func step(to target: Double, smoothTime: Double, dt: Double) {
        let omega = 2 / smoothTime, x = omega * dt
        let e = 1 / (1 + x + 0.48 * x * x + 0.235 * x * x * x)
        let change = value - target
        let temp = (velocity + omega * change) * dt
        velocity = (velocity - omega * temp) * e
        value = target + (change + temp) * e
    }
}

enum AutoZoom {
    /// Re-renders `raw` as a constant-frame-rate video with smooth click-driven zoom. Video only (audio is mapped from raw later).
    static func render(raw: URL, cursor: URL, out: URL, fps: Int, zoomLevel: Double, highlight: Bool, burstsOnly: Bool = false,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> Bool {
        let asset = AVURLAsset(url: raw)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ProcessError.failed("No video track") }
        let size = try await track.load(.naturalSize)
        let dur = try await asset.load(.duration).seconds
        guard let plan = ZoomPlan.load(cursorURL: cursor, duration: dur, burstsOnly: burstsOnly) else { return false }   // nothing to zoom on

        let W = Int(size.width), H = Int(size.height)
        let reader = try AVAssetReader(asset: asset)
        let rout = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        rout.alwaysCopiesSampleData = false
        reader.add(rout)

        try? FileManager.default.removeItem(at: out)
        let writer = try AVAssetWriter(outputURL: out, fileType: .mov)
        let bitrate = Int(min(120_000_000, max(8_000_000, Double(W * H * fps) * 0.15)))
        let win = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: W, AVVideoHeightKey: H,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitrate, AVVideoExpectedSourceFrameRateKey: fps,
                                              AVVideoAllowFrameReorderingKey: false] as [String: Any],
        ])
        win.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: win, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        writer.add(win)
        guard reader.startReading(), writer.startWriting() else {
            throw ProcessError.failed((reader.error ?? writer.error)?.localizedDescription ?? "Cannot start zoom render")
        }
        writer.startSession(atSourceTime: .zero)

        let ctx = CIContext(options: [.cacheIntermediates: false])
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let totalFrames = Int(dur * Double(fps))
        let dt = 1.0 / Double(fps)
        var z = Damped(value: 1), cx = Damped(value: 0.5), cy = Damped(value: 0.5)
        var current: CVPixelBuffer?
        var pending: CMSampleBuffer?
        var k = 0
        let q = DispatchQueue(label: "macrec.zoom")

        func advance(to t: Double) {
            while true {
                if pending == nil { pending = rout.copyNextSampleBuffer() }
                guard let p = pending else { return }
                if p.presentationTimeStamp.seconds <= t + 1e-4 {
                    if let ib = CMSampleBufferGetImageBuffer(p) { current = ib }
                    pending = nil
                } else { return }
            }
        }

        func renderFrame(t: Double) -> CVPixelBuffer? {
            guard let src = current, let pool = adaptor.pixelBufferPool else { return nil }
            let zoomed = plan.isZoomed(at: t)
            let c = plan.cursor(at: t)
            z.step(to: zoomed ? zoomLevel : 1, smoothTime: 0.45, dt: dt)
            if zoomed { cx.step(to: c.x, smoothTime: 0.35, dt: dt); cy.step(to: c.y, smoothTime: 0.35, dt: dt) }
            let zz = max(1, z.value)
            let half = 0.5 / zz
            cx.value = min(max(cx.value, half), 1 - half); cy.value = min(max(cy.value, half), 1 - half)

            var img = CIImage(cvPixelBuffer: src)
            if highlight {
                for ck in plan.clicks where t >= ck.t && t < ck.t + 0.5 {
                    let p = (t - ck.t) / 0.5
                    let r = 18 + 42 * p
                    if let g = CIFilter(name: "CIRadialGradient", parameters: [
                        kCIInputCenterKey: CIVector(x: ck.x * Double(W), y: (1 - ck.y) * Double(H)),
                        "inputRadius0": r - 8, "inputRadius1": r,
                        "inputColor0": CIColor(red: 1, green: 0.3, blue: 0.25, alpha: 0.45 * (1 - p)),
                        "inputColor1": CIColor(red: 1, green: 0.3, blue: 0.25, alpha: 0),
                    ])?.outputImage {
                        img = g.cropped(to: img.extent).composited(over: img)
                    }
                }
            }
            if zz > 1.001 {
                let vw = Double(W) / zz, vh = Double(H) / zz
                let rect = CGRect(x: cx.value * Double(W) - vw / 2, y: (1 - cy.value) * Double(H) - vh / 2, width: vw, height: vh)
                img = img.cropped(to: rect)
                    .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
                    .transformed(by: CGAffineTransform(scaleX: zz, y: zz))
            }
            var buf: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buf)
            guard let out = buf else { return nil }
            ctx.render(img, to: out, bounds: CGRect(x: 0, y: 0, width: W, height: H), colorSpace: cs)
            return out
        }

        // The reader and writer aren't Sendable; the callback below is their only user, on the serial queue `q`.
        let av = RenderAV(win: win, reader: reader, adaptor: adaptor, writer: writer)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            win.requestMediaDataWhenReady(on: q) {
                let (win, reader, adaptor, writer) = (av.win, av.reader, av.adaptor, av.writer)
                while win.isReadyForMoreMediaData {
                    if k >= totalFrames || reader.status == .failed {
                        win.markAsFinished()
                        cont.resume()
                        return
                    }
                    let t = Double(k) * dt
                    advance(to: t)
                    if let buf = autoreleasepool(invoking: { renderFrame(t: t) }) {
                        if !adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(k), timescale: CMTimeScale(fps))) {
                            win.markAsFinished(); cont.resume(throwing: writer.error ?? ProcessError.failed("Zoom writer failed")); return
                        }
                    }
                    k += 1
                    if k % 30 == 0 { progress(min(1, Double(k) / Double(max(totalFrames, 1)))) }
                }
            }
        }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? ProcessError.failed("Zoom render failed") }
        return true
    }
}

/// The render loop's AVFoundation objects, handed to `requestMediaDataWhenReady`'s callback, which runs on one
/// serial queue and is their only user while it runs.
private struct RenderAV: @unchecked Sendable {
    let win: AVAssetWriterInput
    let reader: AVAssetReader
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
    let writer: AVAssetWriter
}
