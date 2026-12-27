import SwiftUI
import AppKit
import AVKit

struct RecordingRow: View {
    let rec: Recording
    @EnvironmentObject var store: SettingsStore
    @State private var thumb: NSImage?
    @ObservedObject private var pipeline = Pipeline.shared
    @State private var copied = false
    @State private var showTrim = false
    @State private var editTitle = ""
    @State private var liveTrack: Int?          // index of the live-cleaned mic audio track, if the raw file has one
    @State private var exportingLive = false
    @State private var streamTo: StreamItem?
    @State private var streamError: String?

    var logURL: URL { rec.dir.appendingPathComponent("process.log") }
    var busy: Bool { rec.status == .processing || rec.status == .uploading || rec.status == .downloading }

    private func stream() {
        if let u = Pipeline.shared.streamURL(for: rec) { streamTo = StreamItem(url: u) }
        else if rec.remoteKeys?["drive"] != nil {
            Task {
                do { streamTo = try await Pipeline.shared.driveStream(for: rec) }
                catch { streamError = error.localizedDescription }
            }
        }
        else if let l = rec.links?["drive"] ?? rec.shareLink, let u = URL(string: l) { NSWorkspace.shared.open(u) }   // older uploads: no stored Drive id
    }

    private func detectLive() async {
        let expected = (rec.hasSystem ? 1 : 0) + (rec.hasMic ? 1 : 0)
        guard rec.hasMic, let tracks = try? await AVURLAsset(url: rec.rawURL).loadTracks(withMediaType: .audio),
              tracks.count > expected else { liveTrack = nil; return }
        liveTrack = tracks.count - 1
    }

    private func exportLive(_ idx: Int) {
        exportingLive = true
        let src = rec.rawURL, dst = rec.dir.appendingPathComponent("mic-live-cleaned.m4a")
        guard let ff = FFmpeg.path else { exportingLive = false; Notifier.post("Export failed", "ffmpeg not found"); return }
        Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ff)
            p.arguments = ["-y", "-hide_banner", "-loglevel", "error", "-i", src.path, "-map", "0:a:\(idx)", "-c:a", "aac", "-b:a", "192k", dst.path]
            try? p.run(); p.waitUntilExit()
            await MainActor.run {
                exportingLive = false
                if p.terminationStatus == 0 { NSWorkspace.shared.activateFileViewerSelecting([dst]) }
                else { Notifier.post("Export failed", "Could not extract the live-cleaned mic track") }
            }
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(.quaternary)
                if let t = thumb { Image(nsImage: t).resizable().scaledToFill() } else { Image(systemName: "play.rectangle").font(.title).foregroundStyle(.secondary) }
            }
            .frame(width: 192, height: 120).clipShape(RoundedRectangle(cornerRadius: 8))
            .onTapGesture { NSWorkspace.shared.open(rec.bestURL) }

            VStack(alignment: .leading, spacing: 6) {
                TextField("Title", text: Binding(get: { editTitle.isEmpty ? rec.title : editTitle },
                                                 set: { editTitle = $0 }), onCommit: { Library.shared.rename(rec.id, to: editTitle); editTitle = "" })
                    .textFieldStyle(.plain).font(.headline)
                    .overlay(alignment: .trailing) {
                        Button { Library.shared.toggleStar(rec.id) } label: {
                            Image(systemName: rec.starred == true ? "star.fill" : "star").foregroundStyle(rec.starred == true ? Color.yellow : Color.secondary)
                        }.buttonStyle(.plain).help(rec.starred == true ? "Remove star" : "Star this recording")
                    }
                HStack(spacing: 10) {
                    Text(Self.dur(rec.duration)); Text(ByteCountFormatter.string(fromByteCount: rec.sizeBytes, countStyle: .file))
                    if rec.hasMic { Image(systemName: "mic.fill") }
                    if rec.hasSystem { Image(systemName: "speaker.wave.2.fill") }
                }.font(.caption).foregroundStyle(.secondary)

                HStack(spacing: 6) {
                    Circle().fill(color).frame(width: 7, height: 7)
                    Text(rec.status.label).font(.caption.weight(.medium))
                    ForEach((rec.links ?? [:]).keys.sorted(), id: \.self) { k in
                        Text(k == "s3" ? "S3 ✓" : "Drive ✓").font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(.green.opacity(0.2)))
                    }
                    if rec.localDeleted == true {
                        Label("Cloud only", systemImage: "icloud").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if busy {
                    ProgressView(value: rec.progress).frame(maxWidth: 260)
                }
                if let n = rec.note { Text(n).font(.caption).foregroundStyle(.secondary) }
                if let e = rec.error { Text(e).font(.caption).foregroundStyle(.red).lineLimit(3) }
                if let link = rec.shareLink {
                    Text(link).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).frame(maxWidth: 360, alignment: .leading)
                }

                HStack {
                    if rec.localDeleted == true {
                        Button { stream() } label: { Label("Stream", systemImage: "icloud") }.help("Play from cloud storage")
                        if !busy { Button { Pipeline.shared.download(rec.id) } label: { Image(systemName: "arrow.down.to.line") }.help("Download to this Mac") }
                    } else {
                        Button("Play") { NSWorkspace.shared.open(rec.bestURL) }
                    }
                    if !busy && rec.localDeleted != true {
                        Button("Trim…") { showTrim = true }
                        if let idx = liveTrack {
                            Button(exportingLive ? "Exporting…" : "Live mic") { exportLive(idx) }.disabled(exportingLive)
                                .help("Export the live-cleaned mic track as .m4a")
                        }
                        Button(rec.processedFile == nil ? "Clean & Export" : "Re-export") { Pipeline.shared.process(rec.id) }
                        if store.s.hasUploadTarget { Button(rec.shareLink == nil ? "Upload" : "Re-upload") { Pipeline.shared.upload(rec.id) } }
                    } else {
                        Button("Cancel") { Pipeline.shared.cancel(rec.id) }
                    }
                    if rec.status == .failed, FileManager.default.fileExists(atPath: logURL.path) {
                        Button("Show log") { NSWorkspace.shared.open(logURL) }.help("Open the whole ffmpeg log (process.log)")
                    }
                    if let link = rec.shareLink {
                        Button(copied ? "Copied ✓" : "Copy link") {
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(link, forType: .string)
                            copied = true; DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                        }
                    }
                    Spacer()
                    if !busy, rec.links?.isEmpty == false {
                        Button { Pipeline.shared.deleteFromCloud(rec.id) } label: { Image(systemName: "icloud.slash") }.help("Delete from cloud…")
                    }
                    if rec.localDeleted != true {
                        Button { NSWorkspace.shared.activateFileViewerSelecting([rec.bestURL]) } label: { Image(systemName: "folder") }.help("Reveal in Finder")
                    }
                    Button(role: .destructive) { Pipeline.shared.deleteRecording(rec.id) } label: { Image(systemName: "trash") }
                        .help(rec.localDeleted == true ? "Remove from Library (the cloud copy stays)" : "Move to Trash")
                }.controlSize(.small)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(.background.secondary))
        .task(id: rec.bestURL) { thumb = await Thumbs.make(for: rec.bestURL) }
        .task(id: rec.id) { await detectLive() }
        .sheet(isPresented: $showTrim) { TrimSheet(rec: rec) }
        .alert("Can't stream this", isPresented: Binding(get: { streamError != nil }, set: { if !$0 { streamError = nil } })) {
            Button("OK") { streamError = nil }
        } message: { Text(streamError ?? "") }
        .sheet(item: $streamTo) { item in
            VStack(spacing: 0) {
                VideoPlayer(player: AVPlayer(playerItem: item.playerItem)).frame(width: 760, height: 428)
                HStack { Text(rec.title).font(.headline); Spacer(); Button("Close") { streamTo = nil }.keyboardShortcut(.cancelAction) }.padding(10)
            }
        }
    }

    var color: Color {
        switch rec.status {
        case .failed: return .red
        case .uploaded: return .green
        case .processed: return .blue
        case .processing, .uploading, .downloading: return .orange
        case .recorded: return .gray
        }
    }
    static func dur(_ s: Double) -> String { let t = Int(s); return t >= 3600 ? String(format: "%d:%02d:%02d", t/3600, t/60%60, t%60) : String(format: "%d:%02d", t/60, t%60) }
}
