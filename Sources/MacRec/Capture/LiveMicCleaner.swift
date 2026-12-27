import Foundation
import AVFoundation
import CoreMedia

/// Cheap real-time voice cleanup for the extra "Microphone (live-cleaned)" track:
/// 80 Hz high-pass, gentle downward expander (hiss between words), soft limiter.
/// The untouched mic track is always kept too, so post-processing/echo cancellation still gets the raw signal.
final class LiveMicCleaner {
    private struct Chan { var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0; var env = 0.0; var gain = 1.0 }
    private var ch: [Chan] = []
    private var coef: (b0: Double, b1: Double, b2: Double, a1: Double, a2: Double)?
    private var rate = 0.0

    private func design(_ sr: Double) {
        rate = sr
        let w0 = 2 * Double.pi * 80 / sr, q = 0.7071, alpha = sin(w0) / (2 * q), c = cos(w0), a0 = 1 + alpha
        coef = ((1 + c) / 2 / a0, -(1 + c) / a0, (1 + c) / 2 / a0, -2 * c / a0, (1 - alpha) / a0)
    }

    func process(_ sb: CMSampleBuffer) -> CMSampleBuffer? {
        guard let fd = CMSampleBufferGetFormatDescription(sb),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd),
              asbd.pointee.mFormatID == kAudioFormatLinearPCM,
              asbd.pointee.mFormatFlags & kAudioFormatFlagIsFloat != 0, asbd.pointee.mBitsPerChannel == 32,
              let fmt = AVAudioFormat(streamDescription: asbd) else { return nil }
        let n = CMSampleBufferGetNumSamples(sb)
        guard n > 0, let pcm = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)) else { return nil }
        pcm.frameLength = AVAudioFrameCount(n)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(n), into: pcm.mutableAudioBufferList) == noErr,
              let data = pcm.floatChannelData else { return nil }
        let sr = fmt.sampleRate
        if coef == nil || sr != rate { design(sr) }
        let c = coef!, nch = Int(fmt.channelCount), stride = pcm.stride
        if ch.count != nch { ch = Array(repeating: Chan(), count: nch) }
        let thr = 0.004                       // ≈ -48 dBFS
        let atk = exp(-1 / (0.005 * sr)), rel = exp(-1 / (0.15 * sr)), gs = exp(-1 / (0.02 * sr))
        for k in 0..<nch {
            let p = data[k]
            var s = ch[k]
            for i in 0..<n {
                let x = Double(p[i * stride])
                let y = c.b0 * x + c.b1 * s.x1 + c.b2 * s.x2 - c.a1 * s.y1 - c.a2 * s.y2
                s.x2 = s.x1; s.x1 = x; s.y2 = s.y1; s.y1 = y
                let a = abs(y)
                s.env = a > s.env ? atk * s.env + (1 - atk) * a : rel * s.env + (1 - rel) * a
                let target = s.env >= thr ? 1.0 : max(0.25, s.env / thr)   // at most ~12 dB down
                s.gain = gs * s.gain + (1 - gs) * target
                var o = y * s.gain
                if abs(o) > 0.8 { o = (o < 0 ? -1 : 1) * (0.8 + 0.2 * tanh((abs(o) - 0.8) / 0.2)) }
                p[i * stride] = Float(o)
            }
            ch[k] = s
        }
        var out: CMSampleBuffer?
        guard CMAudioSampleBufferCreateWithPacketDescriptions(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil,
                refcon: nil, formatDescription: fd, sampleCount: n, presentationTimeStamp: sb.presentationTimeStamp,
                packetDescriptions: nil, sampleBufferOut: &out) == noErr, let o = out,
              CMSampleBufferSetDataBufferFromAudioBufferList(o, blockBufferAllocator: kCFAllocatorDefault,
                blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: pcm.audioBufferList) == noErr else { return nil }
        return o
    }
}
