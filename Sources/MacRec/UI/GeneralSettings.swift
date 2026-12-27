import SwiftUI
import AVFoundation
import ServiceManagement
import UserNotifications

enum Perm: String { case granted = "Granted", denied = "Denied", unknown = "Not asked" }

@MainActor
struct GeneralSettings: View {
    @EnvironmentObject var store: SettingsStore
    @State private var screen = Perm.unknown
    @State private var mic = Perm.unknown
    @State private var cam = Perm.unknown
    @State private var folderText = Paths.recordingsDisplay
    @State private var loginEnabled = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section("Permissions") {
                row("Screen & system audio recording", screen) {
                    if screen == .unknown { UserDefaults.standard.set(true, forKey: "macrec.askedScreen"); CGRequestScreenCaptureAccess() }
                    open("Privacy_ScreenCapture")
                }
                row("Microphone", mic) { Task { _ = await AVCaptureDevice.requestAccess(for: .audio); refresh() }; if mic == .denied { open("Privacy_Microphone") } }
                row("Camera (for the bubble)", cam) { Task { _ = await AVCaptureDevice.requestAccess(for: .video); refresh() }; if cam == .denied { open("Privacy_Camera") } }
                Text("After granting Screen Recording, quit and reopen MacRec once.").font(.caption).foregroundStyle(.secondary)
            }
            Section("App") {
                Toggle("Launch at login", isOn: Binding(get: { loginEnabled }, set: { setLogin($0) }))
                Toggle("Notify when a recording is ready / uploaded", isOn: $store.s.notifyWhenDone)
                Toggle("Copy share link automatically after upload", isOn: $store.s.copyLinkOnUpload)
                LabeledContent("Recordings folder") { Text(folderText).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary) }
                HStack {
                    Button("Choose…") { chooseFolder() }
                    if UserDefaults.standard.string(forKey: Paths.folderKey) != nil { Button("Use default") { UserDefaults.standard.removeObject(forKey: Paths.folderKey); folderText = Paths.recordingsDisplay } }
                    Button("Reveal in Finder") { NSWorkspace.shared.open(Paths.recordings) }
                }
                Text("Applies to new recordings. Existing ones stay where they are.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true; p.prompt = "Use this folder"
        p.directoryURL = Paths.recordings
        if p.runModal() == .OK, let u = p.url { UserDefaults.standard.set(u.path, forKey: Paths.folderKey); folderText = Paths.recordingsDisplay }
    }

    private func row(_ title: String, _ p: Perm, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: p == .granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill").foregroundStyle(p == .granted ? .green : .orange)
            Text(title); Spacer()
            Text(p.rawValue).foregroundStyle(.secondary)
            if p != .granted { Button(p == .denied ? "Open Settings" : "Allow", action: action) }
        }
    }
    private func open(_ pane: String) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!) }

    private func refresh() {
        screen = ScreenPermission.granted ? .granted : (UserDefaults.standard.bool(forKey: "macrec.askedScreen") ? .denied : .unknown)
        func m(_ s: AVAuthorizationStatus) -> Perm { s == .authorized ? .granted : (s == .notDetermined ? .unknown : .denied) }
        mic = m(AVCaptureDevice.authorizationStatus(for: .audio)); cam = m(AVCaptureDevice.authorizationStatus(for: .video))
        loginEnabled = SMAppService.mainApp.status == .enabled
    }
    private func setLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch {}
        loginEnabled = SMAppService.mainApp.status == .enabled
    }
}

enum Notifier {
    @MainActor static func post(_ title: String, _ body: String) {
        guard SettingsStore.shared.s.notifyWhenDone, Bundle.main.bundleIdentifier != nil else { return }   // no bundle (dev CLI runs) → no notifications
        let c = UNUserNotificationCenter.current()
        c.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let n = UNMutableNotificationContent(); n.title = title; n.body = body
            c.add(UNNotificationRequest(identifier: UUID().uuidString, content: n, trigger: nil))
        }
    }
}
