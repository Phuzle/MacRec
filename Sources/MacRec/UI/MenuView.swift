import SwiftUI
import ScreenCaptureKit

struct MenuView: View {
    @EnvironmentObject var ctl: RecorderController
    @EnvironmentObject var store: SettingsStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("MacRec").font(.title3.weight(.semibold))
                Spacer()
                Text("⌘⇧R").font(.caption.monospaced()).foregroundStyle(.secondary)
            }

            if ctl.isActive { recordingControls } else { setup }

            if let e = ctl.lastError {
                Text(e).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if ctl.catalog.permissionDenied {
                Button("Open Screen Recording settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                }.font(.caption)
            }
            Divider()
            HStack {
                Button { Windows.open("library", openWindow) } label: { Label("Library", systemImage: "film.stack") }
                Button { Windows.open("settings", openWindow) } label: { Label("Settings", systemImage: "gearshape") }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless).labelStyle(.titleAndIcon)
        }
        .padding(16).frame(width: 340)
        .task { await ctl.catalog.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .macrecShowLibrary)) { _ in Windows.open("library", openWindow) }
    }

    @ViewBuilder private var recordingControls: some View {
        if case .countdown(let n) = ctl.state {
            VStack(spacing: 10) {
                Text("Starting in \(n)…").font(.title3).foregroundStyle(.secondary)
                Button { ctl.cancelCountdown() } label: { Label("Cancel", systemImage: "xmark").frame(maxWidth: .infinity) }.controlSize(.large)
            }
        } else { activeControls }
    }

    private var activeControls: some View {
        VStack(spacing: 10) {
            Text(ctl.elapsedText).font(.system(size: 40, weight: .semibold, design: .monospaced))
            HStack {
                Button { ctl.togglePause() } label: { Label(ctl.state == .paused ? "Resume" : "Pause", systemImage: ctl.state == .paused ? "play.fill" : "pause.fill").frame(maxWidth: .infinity) }
                    .controlSize(.large)
                Button { Task { await ctl.stop() } } label: { Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity) }
                    .controlSize(.large).buttonStyle(.borderedProminent).tint(.red)
            }
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: $store.s.captureMode) {
                ForEach(CaptureMode.allCases) { Label($0.rawValue, systemImage: $0.icon).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()

            switch store.s.captureMode {
            case .display:
                Picker("Display", selection: Binding(get: { ctl.selectedDisplayID ?? ctl.catalog.displays.first?.displayID ?? 0 },
                                                      set: { ctl.selectedDisplayID = $0 })) {
                    ForEach(ctl.catalog.displays, id: \.displayID) { Text(SourceCatalog.name($0)).tag($0.displayID) }
                }
            case .window:
                Picker("Window", selection: Binding(get: { ctl.selectedWindowID ?? 0 }, set: { ctl.selectedWindowID = $0 })) {
                    Text("Choose…").tag(CGWindowID(0))
                    ForEach(ctl.catalog.windows, id: \.windowID) { Text(SourceCatalog.name($0)).lineLimit(1).tag($0.windowID) }
                }
            case .region:
                HStack {
                    Text(ctl.region.map { "\(Int($0.rect.width))×\(Int($0.rect.height)) pt" } ?? "No region selected").foregroundStyle(.secondary)
                    Spacer()
                    Button("Select…") {
                        Task {
                            ctl.region = nil
                            if let r = await RegionSelector.select(),
                               let id = r.screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID { ctl.region = (id, r.rect) }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: $store.s.recordMic) { Label("Microphone", systemImage: "mic.fill") }
                Toggle(isOn: $store.s.recordSystemAudio) { Label("System audio (other people / apps)", systemImage: "speaker.wave.2.fill") }
                Toggle(isOn: $store.s.cameraBubble) { Label("Camera bubble", systemImage: "person.crop.circle") }
                Toggle(isOn: $store.s.showCursor) { Label("Show cursor", systemImage: "cursorarrow") }
            }.toggleStyle(.switch).controlSize(.small)

            HStack {
                Picker("", selection: $store.s.outputScale) { ForEach(OutputScale.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden()
                Picker("", selection: $store.s.fps) { Text("30 fps").tag(30); Text("60 fps").tag(60) }.labelsHidden().frame(width: 80)
            }

            Toggle("Auto-clean & export when done", isOn: $store.s.autoProcess).controlSize(.small)
            if store.s.hasUploadTarget {
                Toggle("Auto-upload to \(store.s.targets.map { $0 == .s3 ? "S3" : "Drive" }.joined(separator: " + "))", isOn: $store.s.autoUpload).controlSize(.small)
            }

            Button { Task { await ctl.start() } } label: {
                Label("Start Recording", systemImage: "record.circle").frame(maxWidth: .infinity)
            }
            .controlSize(.large).buttonStyle(.borderedProminent).tint(.red)
        }
    }
}
