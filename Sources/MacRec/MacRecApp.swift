import SwiftUI
import AppKit

@main
struct MacRecApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// Command-line dev tools run headless and exit; no menu bar item or windows for them.
    static let isToolRun = CommandLine.arguments.contains { ["--render-zoom", "--process-test", "--upload-test", "--aec-selftest", "--caption-bench", "--approval-preview", "--approval-render"].contains($0) }

    init() {
        // `MacRec --mcp` (what an MCP client runs) and the `macrec` command line: talk to the running app and exit.
        if CommandLine.arguments.contains("--mcp") { MCPHelper.run() }
        if let cmd = CommandLine.arguments.dropFirst().first, MacRecCLI.commands.contains(cmd) { MacRecCLI.run() }
        let a0 = CommandLine.arguments
        #if DEBUG
        if let i = a0.firstIndex(of: "--approval-render"), a0.count > i + 1 {
            Task { @MainActor in AgentApproval.render(to: a0[i + 1], upload: a0.contains("upload")); exit(0) }
        }
        if a0.contains("--approval-preview") {
            Task { @MainActor in await AgentApproval.preview(visible: a0.contains("visible"), upload: a0.contains("upload")); exit(0) }
        }
        #endif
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
        // Dev tool: MacRec --caption-bench <speech audio> [tracks 1|2]: live captions' CPU and delay, in real time.
        if let i = a.firstIndex(of: "--caption-bench"), a.count > i + 1 {
            Task { await CaptionBench.run(file: URL(fileURLWithPath: a[i+1]), tracks: a.count > i + 2 ? Int(a[i+2]) ?? 1 : 1); exit(0) }
        }
    }

    var body: some Scene {
        // The menu bar item and the HUD are AppKit (AppDelegate, StatusMenuController); the pages are the web UI
        // in the browser (AppRouter). A SwiftUI App needs at least one scene; a menu bar extra that is never inserted adds nothing
        // (unlike a Settings scene, which would claim ⌘, in the app's menu).
        MenuBarExtra("MacRec", systemImage: "record.circle", isInserted: .constant(false)) { EmptyView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusMenu: StatusMenuController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !MacRecApp.isToolRun else { return }
        statusMenu = StatusMenuController()
        RecorderController.shared.installHotKeys()
        WebServer.shared.start()   // local web UI and API (docs/api.md)
        AgentSocket.shared.start() // AI agents and the command line (Agents/, docs/agents.md)
        NotificationCenter.default.addObserver(forName: .macrecShowLibrary, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppRouter.openLibrary() }
        }
        Task { await Library.shared.recoverOrphans() }
        DiskWatch.shared.startIdleChecks()
        RawRetention.shared.start()
        // First run: the welcome guide, in the browser.
        if SettingsStore.shared.s.onboarded != true { AppRouter.openWelcome() }
    }
}
