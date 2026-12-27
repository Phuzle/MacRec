import SwiftUI
import AVFoundation

struct SettingsView: View {
    @EnvironmentObject var store: SettingsStore
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            capture.tabItem { Label("Capture", systemImage: "record.circle") }
            processing.tabItem { Label("Audio & Video", systemImage: "waveform") }
            UploadSettings().tabItem { Label("Upload", systemImage: "icloud.and.arrow.up") }
        }.padding(16)
    }

    private var capture: some View {
        Form {
            Picker("Codec", selection: $store.s.codec) { ForEach(VideoCodec.allCases) { Text($0.rawValue).tag($0) } }
            Picker("Frame rate", selection: $store.s.fps) { Text("30").tag(30); Text("60").tag(60) }
            Picker("Resolution", selection: $store.s.outputScale) { ForEach(OutputScale.allCases) { Text($0.rawValue).tag($0) } }
            Stepper("Countdown: \(store.s.countdown)s", value: $store.s.countdown, in: 0...10)
            Section("Shortcuts") {
                LabeledContent("Start / Stop", value: "⌘⇧R")
                LabeledContent("Pause / Resume", value: "⌘⇧P")
            }
            Section("Tips") {
                Text("Recordings are saved to the folder chosen in General. Mic and system audio are stored as separate tracks so each can be cleaned independently. Use headphones in meetings to avoid echo.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Choose macOS Mic Mode (Voice Isolation)…") { AVCaptureDevice.showSystemUserInterface(.microphoneModes) }
            }
        }.formStyle(.grouped)
    }

    private var processing: some View {
        Form {
            Toggle("Process automatically after recording", isOn: $store.s.autoProcess)
            Picker("Export profile", selection: $store.s.exportProfile) { ForEach(ExportProfile.allCases) { Text($0.rawValue).tag($0) } }
            Section("Auto-zoom") {
                Toggle("Zoom into clicks (smooth, follows the cursor)", isOn: $store.s.autoZoom)
                Toggle("Click highlight ripple", isOn: $store.s.clickHighlight).disabled(!store.s.autoZoom)
                Toggle("Zoom only on click bursts (2+ clicks in 2 s)", isOn: $store.s.zoomOnlyBursts).disabled(!store.s.autoZoom)
                HStack { Text("Zoom level"); Slider(value: $store.s.zoomLevel, in: 1.3...3, step: 0.1); Text(String(format: "%.1f×", store.s.zoomLevel)).monospacedDigit() }
                    .disabled(!store.s.autoZoom)
            }
            Section("Audio") {
                Toggle("Clean voice (denoise, gate, compress, EQ)", isOn: $store.s.cleanAudio)
                Toggle("Also save a live-cleaned mic track (extra track in raw.mov)", isOn: $store.s.liveCleanMic)
                Toggle("Remove speaker echo from mic (meetings, no headphones)", isOn: $store.s.echoCancel)
                Toggle("Normalize loudness to −16 LUFS", isOn: $store.s.normalizeLoudness)
                Toggle("Trim long silences", isOn: $store.s.trimSilence)
                Toggle("RNNoise (experimental)", isOn: $store.s.rnnoiseEnabled).disabled(!store.s.cleanAudio)
                Text("Can produce invalid audio. If it does, MacRec exports again without it.")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("RNNoise model (.rnnn, blank = bundled)", text: $store.s.rnnoiseModelPath)
                    .disabled(!store.s.cleanAudio || !store.s.rnnoiseEnabled)
            }
            Section {
                Text(FFmpeg.path.map { "ffmpeg: \($0)" } ?? "ffmpeg not found — run `brew install ffmpeg`")
                    .font(.caption).foregroundStyle(FFmpeg.path == nil ? .red : .secondary)
            }
        }.formStyle(.grouped)
    }
}

struct UploadSettings: View {
    @EnvironmentObject var store: SettingsStore
    @State private var status = ""
    @State private var busy = false

    var body: some View {
        Form {
            Section("Upload to (pick any)") {
                Toggle("Google Drive", isOn: $store.s.driveOn)
                Toggle("S3-compatible storage (AWS, R2, B2, MinIO, Wasabi)", isOn: $store.s.s3On)
                Toggle("Upload automatically after processing", isOn: $store.s.autoUpload).disabled(!store.s.hasUploadTarget)
                if store.s.driveOn && store.s.s3On {
                    Picker("Copy this link", selection: $store.s.linkToCopy) {
                        Text("Google Drive").tag(UploadTarget.drive); Text("S3").tag(UploadTarget.s3)
                    }.pickerStyle(.segmented)
                }
            }
            Section("After upload") {
                Picker("When every destination succeeds", selection: $store.s.afterUploadMode) {
                    ForEach(AfterUpload.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.radioGroup)
                Toggle("Ask me before deleting", isOn: Binding(get: { store.s.askBeforeDelete }, set: { store.s.askBeforeDelete = $0 }))
                    .disabled(store.s.afterUploadMode == .keep)
                if store.s.afterUploadMode == .deleteLocal {
                    Text("Streaming in the Library works for S3. Google Drive items open in your browser.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            if store.s.s3On {
                Section("S3-compatible") {
                    TextField("Endpoint (blank for AWS)", text: $store.s.s3Endpoint, prompt: Text("https://<account>.r2.cloudflarestorage.com"))
                    TextField("Region", text: $store.s.s3Region, prompt: Text("us-east-1 (R2: auto)"))
                    TextField("Bucket", text: $store.s.s3Bucket)
                    TextField("Key prefix", text: $store.s.s3Prefix)
                    TextField("Access key ID", text: $store.s.s3AccessKey)
                    SecureField("Secret access key", text: $store.secrets.s3Secret)
                    Toggle("Path-style URLs", isOn: $store.s.s3PathStyle)
                    TextField("Public base URL (optional)", text: $store.s.s3PublicBase, prompt: Text("https://cdn.example.com"))
                    Stepper("Link expires after \(store.s.s3PresignHours) h", value: $store.s.s3PresignHours, in: 1...168)
                    HStack {
                        Button("Test connection") { testS3() }.disabled(busy)
                        Text(status).font(.caption).foregroundStyle(status.hasPrefix("✓") ? .green : .red)
                    }
                }
            }
            if store.s.driveOn {
                Section("Google Drive") {
                    TextField("OAuth client ID (Desktop app)", text: $store.s.driveClientID)
                    SecureField("OAuth client secret", text: $store.secrets.driveClientSecret)
                    TextField("Folder ID (optional)", text: $store.s.driveFolderID)
                    Toggle("Anyone with the link can view", isOn: $store.s.driveShareAnyone)
                    HStack {
                        Button(store.secrets.driveRefreshToken.isEmpty ? "Sign in with Google" : "Re-sign in") { signIn() }
                            .disabled(busy || store.s.driveClientID.isEmpty)
                        Text(store.secrets.driveRefreshToken.isEmpty ? status : "✓ Signed in").font(.caption)
                            .foregroundStyle(store.secrets.driveRefreshToken.isEmpty ? .red : .green)
                    }
                    Text("Create a Desktop OAuth client in Google Cloud Console (APIs & Services → Credentials) with the Drive API enabled. MacRec only requests access to files it creates.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }.formStyle(.grouped)
    }

    private func testS3() {
        busy = true; status = "Testing…"
        Task {
            defer { busy = false }
            do {
                guard let u = try Pipeline.shared.makeUploader(.s3) as? S3Client else { return }
                try await u.test(); status = "✓ Connected"
            } catch { status = error.localizedDescription }
        }
    }
    private func signIn() {
        busy = true; status = "Waiting for browser…"
        Task {
            defer { busy = false }
            do {
                let rt = try await DriveClient.authorize(clientID: store.s.driveClientID, clientSecret: store.secrets.driveClientSecret)
                store.secrets.driveRefreshToken = rt; status = ""
            } catch { status = error.localizedDescription }
        }
    }
}
