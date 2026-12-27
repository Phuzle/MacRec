import Foundation
import ScreenCaptureKit
import AppKit

@MainActor
final class SourceCatalog: ObservableObject {
    @Published var displays: [SCDisplay] = []
    @Published var windows: [SCWindow] = []
    @Published var permissionDenied = false

    func refresh() async {
        // Asking ScreenCaptureKit without access pops the system prompt every time, so check quietly first.
        guard ScreenPermission.granted else { permissionDenied = true; return }
        do {
            let c = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            displays = c.displays
            windows = c.windows.filter {
                $0.windowLayer == 0 && $0.frame.width > 120 && $0.frame.height > 80 &&
                ($0.owningApplication?.bundleIdentifier != Bundle.main.bundleIdentifier) &&
                !($0.title ?? "").isEmpty
            }.sorted { ($0.owningApplication?.applicationName ?? "") < ($1.owningApplication?.applicationName ?? "") }
            permissionDenied = false
        } catch {
            permissionDenied = true
        }
    }

    static func name(_ d: SCDisplay) -> String {
        if let s = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == d.displayID }) {
            return "\(s.localizedName) — \(d.width)×\(d.height)"
        }
        return "Display \(d.displayID)"
    }
    /// The display's own name ("Built-in Retina Display"), without the size.
    static func displayName(_ d: SCDisplay) -> String {
        NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == d.displayID })?
            .localizedName ?? "Display \(d.displayID)"
    }
    static func name(_ w: SCWindow) -> String {
        "\(w.owningApplication?.applicationName ?? "App") — \(w.title ?? "")"
    }
}
