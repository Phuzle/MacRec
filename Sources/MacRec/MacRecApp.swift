import SwiftUI
import AppKit

@main
struct MacRecApp: App {
    @StateObject private var ctl = RecorderController.shared
    @StateObject private var store = SettingsStore.shared
    @StateObject private var lib = Library.shared

    init() {
        // Dev tool: MacRec --render-zoom <raw.mov> <cursor.json> <out.mov> [level]
        let a = CommandLine.arguments
        if let i = a.firstIndex(of: "--render-zoom"), a.count > i + 3 {
            Task {
                do {
                    let ok = try await AutoZoom.render(raw: URL(fileURLWithPath: a[i+1]), cursor: URL(fileURLWithPath: a[i+2]), out: URL(fileURLWithPath: a[i+3]),
                                                       fps: 30, zoomLevel: a.count > i + 4 ? Double(a[i+4]) ?? 1.8 : 1.8, highlight: true) { _ in }
                    print(ok ? "zoom render done" : "no clicks; nothing to do")
                } catch { print("zoom render failed: \(error)") }
                exit(0)
            }
        }
        if let i = a.firstIndex(of: "--process-test"), a.count > i + 1 { Task { await AECSelfTest.processTest(folder: a[i+1]); exit(0) } }
        if let i = a.firstIndex(of: "--upload-test"), a.count > i + 4 {
            Task { @MainActor in exit(await UploadSelfTest.run(endpoint: a[i+1], bucket: a[i+2], key: a[i+3], secret: a[i+4]) ? 0 : 1) }
        }
        if let i = a.firstIndex(of: "--aec-selftest"), a.count > i + 1 { AECSelfTest.run(dir: a[i+1]); exit(0) }
        RecorderController.shared.installHotKeys()
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(ctl).environmentObject(store)
        } label: {
            MenuBarLabel().environmentObject(ctl)
        }
        .menuBarExtraStyle(.window)

        Window("MacRec Library", id: "library") {
            LibraryView().environmentObject(lib).environmentObject(store)
                .frame(minWidth: 940, minHeight: 520)
        }
        .defaultSize(width: 1100, height: 700)

        Window("Welcome to MacRec", id: "onboarding") {
            OnboardingView().environmentObject(store)
        }
        .windowResizability(.contentSize)

        Window("MacRec Settings", id: "settings") {
            SettingsView().environmentObject(store)
                .frame(width: 620, height: 560)
        }
        .windowResizability(.contentSize)
    }
}

struct MenuBarLabel: View {
    @EnvironmentObject var ctl: RecorderController
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        label.onAppear {
            Task { await Library.shared.recoverOrphans() }
            // The menu bar label exists from launch, so this is where the first-run guide opens.
            if SettingsStore.shared.s.onboarded != true || CommandLine.arguments.contains("--show-onboarding") {
                Windows.open("onboarding", openWindow)
            }
        }
    }
    @ViewBuilder private var label: some View {
        switch ctl.state {
        case .recording, .paused:
            // No time here: MenuBarExtra labels ignore .monospacedDigit(), so the width jumped every second (phase 1 brings it back).
            Image(systemName: ctl.state == .paused ? "pause.circle.fill" : "record.circle.fill")
        default:
            Image(systemName: "record.circle")
        }
    }
}

enum Windows {
    @MainActor static func open(_ id: String, _ openWindow: OpenWindowAction) {
        openWindow(id: id)
        NSApp.activate(ignoringOtherApps: true)
    }
}
