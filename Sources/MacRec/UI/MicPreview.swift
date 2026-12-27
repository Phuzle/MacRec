import AVFoundation
import SwiftUI

/// Listens to the default mic just to draw a level bar (nothing is recorded or stored).
@MainActor
final class MicPreview: ObservableObject {
    @Published var level: Float = 0
    private var engine: AVAudioEngine?

    func start() {
        guard engine == nil, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        let e = AVAudioEngine()
        let input = e.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0 else { return }
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buf, _ in
            guard let ch = buf.floatChannelData?[0] else { return }
            var pk: Float = 0
            for i in 0..<Int(buf.frameLength) { pk = max(pk, abs(ch[i])) }
            Task { @MainActor in self?.level = max(pk, (self?.level ?? 0) * 0.85) }
        }
        do { try e.start(); engine = e } catch { input.removeTap(onBus: 0) }
    }

    func stop() {
        engine?.inputNode.removeTap(onBus: 0); engine?.stop(); engine = nil; level = 0
    }
}

/// Wide level bar used on the onboarding sound step.
struct LevelBar: View {
    var level: Float
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(level > 0.9 ? Color.red : Color.green).frame(width: g.size.width * CGFloat(min(1, level)))
            }
        }.frame(height: 8)
    }
}
