import Foundation
import ScreenCaptureKit
import AVFoundation
import CoreMedia

struct CaptureRequest {
    enum Source { case display(SCDisplay), window(SCWindow) }
    var source: Source
    /// Region in display-local points (top-left origin). Only for display sources.
    var region: CGRect?
    var settings: AppSettings
}

struct CaptureResult {
    var duration: Double
    var hasSystem: Bool
    var hasMic: Bool
    var pixelSize: CGSize
    var firstFrameHost: Double
    var pauses: [[Double]]   // absolute host-clock seconds [start, end]
}

enum EngineError: LocalizedError {
    case writer(String)
    var errorDescription: String? { if case .writer(let s) = self { return s }; return nil }
}

/// ScreenCaptureKit → AVAssetWriter. Video, system audio and mic are written as separate tracks
/// (mic and system never get mixed at record time, so each can be cleaned independently later).
final class RecordingEngine: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// The raw capture's video bitrate (bits a second) for a picture size: 0.05 bits a pixel for HEVC, 0.08 for H.264,
    /// within 4–80 Mb/s. The low-disk guess before recording uses it too.
    nonisolated static func videoBitrate(width: Int, height: Int, fps: Int, hevc: Bool) -> Int {
        let bpp = hevc ? 0.05 : 0.08
        return Int(max(4_000_000, min(80_000_000, Double(width * height) * Double(fps) * bpp)))
    }

    private let q = DispatchQueue(label: "macrec.capture", qos: .userInteractive)
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var vIn: AVAssetWriterInput?
    private var sysIn: AVAssetWriterInput?
    private var micIn: AVAssetWriterInput?
    private var cleanIn: AVAssetWriterInput?
    private let cleaner = LiveMicCleaner()

    private var startPTS: CMTime?
    private var sessionStarted = false
    private var paused = false
    private var pauseHost: CMTime?
    private var totalPaused: CMTime = .zero
    private var lastVideoEnd: CMTime = .zero
    private var failed: Error?
    private var pixelSize: CGSize = .zero
    private(set) var startHostSeconds: Double = 0
    private var pauseRanges: [[Double]] = []

    var onStopped: ((Error?) -> Void)?

    private var wantsSystem = false
    private var wantsMic = false
    private var config: SCStreamConfiguration?
    /// Set on the capture queue: mic buffers are written as silence (the track keeps its timing).
    private var micMuted = false

    /// Whether this recording has a mic track (it can be switched or muted, not added, mid-recording).
    var hasMicTrack: Bool { wantsMic }
    var hasSystemTrack: Bool { wantsSystem }

    /// Gets each audio buffer as it's written, retimed to the raw file's time (pauses left out), on the capture queue.
    /// Nothing comes while paused, and nothing from a muted mic. For the live captions.
    typealias AudioTap = @Sendable (_ speaker: Transcript.Speaker, _ buffer: CMSampleBuffer) -> Void
    private var tap: AudioTap?
    func setAudioTap(_ t: AudioTap?) { q.async { self.tap = t } }

    /// Frames the writer wasn't ready for (the Mac couldn't keep up), since the start. The live export backs off
    /// when this grows.
    private var dropped = 0
    var droppedFrames: Int { q.sync { dropped } }
    /// How much video the raw file holds so far, in its own time (pauses left out).
    var writtenSeconds: Double { q.sync { lastVideoEnd.seconds } }

    /// Switches the microphone without stopping (nil: the system default input).
    func switchMicrophone(to id: String?) async throws {
        guard let st = stream, let cfg = config, wantsMic else { return }
        cfg.microphoneCaptureDeviceID = id.flatMap { AVCaptureDevice(uniqueID: $0) != nil ? $0 : nil }
        try await st.updateConfiguration(cfg)
    }

    func setMicMuted(_ muted: Bool) { q.async { self.micMuted = muted } }

    static func hostNow() -> CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    // MARK: Start

    func start(_ req: CaptureRequest, to url: URL) async throws {
        let s = req.settings
        let filter: SCContentFilter
        var sourceRect: CGRect?
        switch req.source {
        case .display(let d):
            filter = SCContentFilter(display: d, excludingApplications: [], exceptingWindows: [])
            sourceRect = req.region
        case .window(let w):
            filter = SCContentFilter(desktopIndependentWindow: w)
        }
        let info = SCShareableContent.info(for: filter)
        let scale = CGFloat(info.pointPixelScale)
        let pointsSize = sourceRect?.size ?? info.contentRect.size
        var px = CGSize(width: pointsSize.width * scale, height: pointsSize.height * scale)
        px = Self.fit(px, to: s.outputScale)
        pixelSize = px

        let cfg = SCStreamConfiguration()
        cfg.width = Int(px.width)
        cfg.height = Int(px.height)
        if let r = sourceRect { cfg.sourceRect = r }
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(s.fps))
        cfg.showsCursor = s.showCursor
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.colorSpaceName = CGColorSpace.sRGB
        cfg.queueDepth = 6
        cfg.scalesToFit = true
        cfg.capturesAudio = s.recordSystemAudio
        cfg.excludesCurrentProcessAudio = true
        cfg.captureMicrophone = s.recordMic
        // A chosen mic that is unplugged falls back to the system default.
        if s.recordMic, let id = s.micDeviceId, AVCaptureDevice(uniqueID: id) != nil { cfg.microphoneCaptureDeviceID = id }
        cfg.sampleRate = 48000
        cfg.channelCount = 2
        wantsSystem = s.recordSystemAudio
        wantsMic = s.recordMic
        config = cfg
        q.sync { micMuted = false }

        // Writer
        try? FileManager.default.removeItem(at: url)
        let w = try AVAssetWriter(outputURL: url, fileType: .mov)
        w.movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 600) // crash-safe
        let bitrate = Self.videoBitrate(width: Int(px.width), height: Int(px.height), fps: s.fps, hevc: s.codec == .hevc)
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: s.codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: Int(px.width),
            AVVideoHeightKey: Int(px.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: s.fps,
                AVVideoMaxKeyFrameIntervalDurationKey: 2,
                AVVideoAllowFrameReorderingKey: false,
            ] as [String: Any],
        ])
        v.expectsMediaDataInRealTime = true
        w.add(v); vIn = v

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 192_000,
        ]
        if s.recordSystemAudio {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            a.expectsMediaDataInRealTime = true
            a.languageCode = "und"; a.metadata = [Self.title("System audio")]
            w.add(a); sysIn = a
        }
        if s.recordMic {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            a.expectsMediaDataInRealTime = true
            a.languageCode = "und"; a.metadata = [Self.title("Microphone")]
            w.add(a); micIn = a
            if s.liveCleanMic {   // always the LAST audio track so indices of system/mic stay stable
                let c = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                c.expectsMediaDataInRealTime = true
                c.languageCode = "und"; c.metadata = [Self.title("Microphone (live-cleaned)")]
                w.add(c); cleanIn = c
            }
        }
        guard w.startWriting() else { throw EngineError.writer(w.error?.localizedDescription ?? "Cannot start writer") }
        writer = w

        let st = SCStream(filter: filter, configuration: cfg, delegate: self)
        try st.addStreamOutput(self, type: .screen, sampleHandlerQueue: q)
        if s.recordSystemAudio { try st.addStreamOutput(self, type: .audio, sampleHandlerQueue: q) }
        if s.recordMic { try st.addStreamOutput(self, type: .microphone, sampleHandlerQueue: q) }
        stream = st
        startHostSeconds = Self.hostNow().seconds
        try await st.startCapture()
    }

    private static func title(_ t: String) -> AVMetadataItem {
        let m = AVMutableMetadataItem()
        m.identifier = .quickTimeMetadataTitle
        m.value = t as NSString
        return m
    }

    /// Fit into the scale preset keeping aspect, never upscaling, even dimensions.
    static func fit(_ size: CGSize, to scale: OutputScale) -> CGSize {
        var w = size.width, h = size.height
        if let m = scale.maxPixels {
            let longMax = CGFloat(max(m.w, m.h)), shortMax = CGFloat(min(m.w, m.h))
            let (maxW, maxH) = w >= h ? (longMax, shortMax) : (shortMax, longMax)
            let f = min(1, maxW / w, maxH / h)
            w *= f; h *= f
        }
        return CGSize(width: max(2, floor(w / 2) * 2), height: max(2, floor(h / 2) * 2))
    }

    // MARK: Pause / resume / stop

    func pause() { q.async { guard !self.paused else { return }; self.paused = true; self.pauseHost = Self.hostNow() } }
    func resume() {
        q.async {
            guard self.paused, let p = self.pauseHost else { return }
            let now = Self.hostNow()
            self.pauseRanges.append([p.seconds, now.seconds])
            self.totalPaused = CMTimeAdd(self.totalPaused, CMTimeSubtract(now, p))
            self.paused = false; self.pauseHost = nil
        }
    }

    func stop() async throws -> CaptureResult {
        let st = stream
        stream = nil
        try? await st?.stopCapture()
        // Drain queue so no more appends happen after we finish inputs.
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in q.async { c.resume() } }
        if paused, let p = pauseHost { pauseRanges.append([p.seconds, Self.hostNow().seconds]) }
        guard let w = writer else { throw EngineError.writer("Not recording") }
        vIn?.markAsFinished(); sysIn?.markAsFinished(); micIn?.markAsFinished(); cleanIn?.markAsFinished()
        if sessionStarted { w.endSession(atSourceTime: lastVideoEnd) }
        await w.finishWriting()
        writer = nil
        if let e = failed ?? w.error { throw e }
        guard sessionStarted else { throw EngineError.writer("No video frames were captured. Check Screen Recording permission.") }
        return CaptureResult(duration: lastVideoEnd.seconds, hasSystem: sysIn != nil, hasMic: micIn != nil, pixelSize: pixelSize,
                             firstFrameHost: startPTS?.seconds ?? startHostSeconds, pauses: pauseRanges)
    }

    // MARK: SCStreamDelegate / Output

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStopped?(error)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sb.isValid, let w = writer, w.status == .writing else {
            if let w = writer, w.status == .failed { failed = w.error }
            return
        }
        if paused { return }
        switch type {
        case .screen:
            guard let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let raw = atts.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
                  CMSampleBufferGetImageBuffer(sb) != nil else { return }
            let pts = sb.presentationTimeStamp
            if startPTS == nil {
                startPTS = pts
                w.startSession(atSourceTime: .zero)
                sessionStarted = true
            }
            guard let out = retimed(sb), let vIn else { return }
            guard vIn.isReadyForMoreMediaData else { dropped += 1; return }
            if vIn.append(out) {
                lastVideoEnd = CMTimeAdd(out.presentationTimeStamp, CMTime(value: 1, timescale: 30))
            }
        case .audio:
            appendAudio(sb, to: sysIn, tap: .others)
        case .microphone:
            var sb = sb
            let muted = micMuted
            if muted {
                // A muted mic writes silence of the same length; if that can't be made, nothing (never the sound).
                onMicLevel?(0)
                guard let quiet = Self.silenced(sb) else { return }
                sb = quiet
            } else if let onMicLevel, let pk = Self.peak(sb) { onMicLevel(pk) }
            appendAudio(sb, to: micIn, tap: muted ? nil : .you)
            if cleanIn != nil, let cleaned = cleaner.process(sb) { appendAudio(cleaned, to: cleanIn) }
        @unknown default: break
        }
    }

    /// A copy of an audio buffer with the same format, length and timing, all zeros. ScreenCaptureKit's own buffers
    /// may be shared or read-only, so they're never written to.
    static func silenced(_ sb: CMSampleBuffer) -> CMSampleBuffer? {
        guard let format = sb.formatDescription, let src = CMSampleBufferGetDataBuffer(sb) else { return nil }
        let n = CMBlockBufferGetDataLength(src)
        guard n > 0 else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: n,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: n, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block,
              CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: n) == noErr else { return nil }
        var out: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: kCFAllocatorDefault, dataBuffer: block,
                                                                   formatDescription: format, sampleCount: sb.numSamples,
                                                                   presentationTimeStamp: sb.presentationTimeStamp,
                                                                   packetDescriptions: nil, sampleBufferOut: &out) == noErr else { return nil }
        return out
    }

    /// Called from the capture queue with the peak (0...1) of each mic buffer.
    var onMicLevel: (@Sendable (Float) -> Void)?

    private static func peak(_ sb: CMSampleBuffer) -> Float? {
        var block: CMBlockBuffer?
        var size = 0
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sb, bufferListSizeNeededOut: &size, bufferListOut: nil, bufferListSize: 0,
                blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil) == noErr, size > 0 else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16); defer { raw.deallocate() }
        let list = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sb, bufferListSizeNeededOut: nil, bufferListOut: list, bufferListSize: size,
                blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
                blockBufferOut: &block) == noErr else { return nil }
        var pk: Float = 0
        for b in UnsafeMutableAudioBufferListPointer(list) {
            guard let d = b.mData else { continue }
            let n = Int(b.mDataByteSize) / MemoryLayout<Float>.size
            let p = d.assumingMemoryBound(to: Float.self)
            for i in 0..<n { pk = max(pk, abs(p[i])) }
        }
        return pk
    }

    private func appendAudio(_ sb: CMSampleBuffer, to input: AVAssetWriterInput?, tap speaker: Transcript.Speaker? = nil) {
        guard sessionStarted, let input, let start = startPTS, sb.presentationTimeStamp >= start,
              CMSampleBufferDataIsReady(sb), let out = retimed(sb) else { return }
        if let speaker, let tap { tap(speaker, out) }
        guard input.isReadyForMoreMediaData else { return }
        input.append(out)
    }

    /// A capture time (host clock) in the raw file's time: from the first frame, with the pauses so far taken out.
    /// The file and the live captions both use it, so caption times are raw-recording times.
    static func fileTime(_ t: CMTime, start: CMTime, paused: CMTime) -> CMTime {
        CMTimeSubtract(t, CMTimeAdd(start, paused))
    }

    private func retimed(_ sb: CMSampleBuffer) -> CMSampleBuffer? {
        guard let start = startPTS else { return nil }
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sb, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        var infos = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(sb, entryCount: count, arrayToFill: &infos, entriesNeededOut: &count)
        for i in 0..<count {
            infos[i].presentationTimeStamp = Self.fileTime(infos[i].presentationTimeStamp, start: start, paused: totalPaused)
            if infos[i].decodeTimeStamp.isValid { infos[i].decodeTimeStamp = Self.fileTime(infos[i].decodeTimeStamp, start: start, paused: totalPaused) }
        }
        var out: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sb, sampleTimingEntryCount: count,
                                              sampleTimingArray: &infos, sampleBufferOut: &out)
        return out
    }
}
