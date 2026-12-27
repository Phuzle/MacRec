import SwiftUI
import AppKit
import AVKit

struct TrimSheet: View {
    let rec: Recording
    @Environment(\.dismiss) private var dismiss
    @State private var start = 0.0
    @State private var end = 0.0
    @State private var player = AVPlayer()
    // Trim is always applied against the full-length raw capture, so preview that.
    var body: some View {
        VStack(spacing: 14) {
            VideoPlayer(player: player).frame(width: 640, height: 360).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 8) {
                HStack { Text("Start").frame(width: 40, alignment: .leading); Slider(value: $start, in: 0...max(end - 0.5, 0.5)) { _ in seek(start) }; Text(fmt(start)).monospacedDigit().frame(width: 70) }
                HStack { Text("End").frame(width: 40, alignment: .leading); Slider(value: $end, in: min(start + 0.5, rec.duration)...max(rec.duration, 1)) { _ in seek(end) }; Text(fmt(end)).monospacedDigit().frame(width: 70) }
                Text("Kept: \(fmt(end - start)) of \(fmt(rec.duration))").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Reset") { start = 0; end = rec.duration }
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Apply & Re-export") {
                    Library.shared.update(rec.id) { $0.trimStart = start > 0.05 ? start : nil; $0.trimEnd = end < rec.duration - 0.05 ? end : nil }
                    Pipeline.shared.process(rec.id); dismiss()
                }.buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .onAppear {
            start = rec.trimStart ?? 0; end = rec.trimEnd ?? rec.duration
            player.replaceCurrentItem(with: AVPlayerItem(url: rec.rawURL)); seek(start)
        }
        .onDisappear { player.pause() }
    }
    private func seek(_ t: Double) { player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
    private func fmt(_ t: Double) -> String { String(format: "%d:%04.1f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) }
}

struct StreamItem: Identifiable {
    let url: URL
    var headers: [String: String] = [:]
    var id: URL { url }
    var playerItem: AVPlayerItem {
        // This option key is not in the public headers but is the long-standing way to send headers with AVPlayer.
        let asset = AVURLAsset(url: url, options: headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": headers])
        return AVPlayerItem(asset: asset)
    }
}
