import SwiftUI
import AVFoundation
import ServiceManagement
import UserNotifications

@MainActor
struct GeneralSettings: View {
    @EnvironmentObject var store: SettingsStore
    @State private var screen = Perm.unknown
    @State private var mic = Perm.unknown
    @State private var cam = Perm.unknown
    @State private var folderText = Paths.recordingsDisplay
    @State private var loginEnabled = LoginItem.isEnabled

    var body: some View {
        Form {
            Section("Permissions") {
                row("Screen & system audio recording", screen) { Task { await Permissions.request(.screen); refresh() } }
                row("Microphone", mic) { Task { await Permissions.request(.microphone); refresh() } }
                row("Camera (for the bubble)", cam) { Task { await Permissions.request(.camera); refresh() } }
                Text("After granting Screen Recording, quit and reopen MacRec once.").font(.caption).foregroundStyle(.secondary)
            }
            Section("App") {
                Toggle("Launch at login", isOn: Binding(get: { loginEnabled }, set: { setLogin($0) }))
                Toggle("Notify when a recording is ready / uploaded", isOn: $store.s.notifyWhenDone)
                Toggle("Copy share link automatically after upload", isOn: $store.s.copyLinkOnUpload)
                LabeledContent("Recordings folder") { Text(folderText).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary) }
                HStack {
                    Button("Choose…") { chooseFolder() }
                    if Paths.hasCustomRecordings { Button("Use default") { try? Paths.setRecordings(nil); folderText = Paths.recordingsDisplay } }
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
        if p.runModal() == .OK, let u = p.url { try? Paths.setRecordings(u.path); folderText = Paths.recordingsDisplay }
    }

    private func row(_ title: String, _ p: Perm, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: p == .granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill").foregroundStyle(p == .granted ? .green : .orange)
            Text(title); Spacer()
            Text(p.rawValue).foregroundStyle(.secondary)
            if p != .granted { Button(p == .denied ? "Open Settings" : "Allow", action: action) }
        }
    }
    private func refresh() {
        let p = Permissions.current
        screen = p.screen; mic = p.microphone; cam = p.camera
        loginEnabled = LoginItem.isEnabled
    }
    private func setLogin(_ on: Bool) {
        try? LoginItem.set(on)
        loginEnabled = LoginItem.isEnabled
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
