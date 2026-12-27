import AppKit
import AVFoundation
import CoreGraphics
import ServiceManagement

enum Perm: String { case granted = "Granted", denied = "Denied", unknown = "Not asked"
    /// The API's name for it.
    var slug: String { switch self { case .granted: "granted"; case .denied: "denied"; case .unknown: "unknown" } }
}

/// Screen, microphone and camera access: reading it and asking for it. The API (Settings and Welcome in the web UI) uses this.
@MainActor
enum Permissions {
    enum Kind: String, CaseIterable { case screen, microphone, camera }
    static let askedScreenKey = "macrec.askedScreen"

    struct Snapshot: Equatable { var screen: Perm; var microphone: Perm; var camera: Perm }

    static var current: Snapshot {
        func av(_ s: AVAuthorizationStatus) -> Perm { s == .authorized ? .granted : (s == .notDetermined ? .unknown : .denied) }
        let screen: Perm = ScreenPermission.granted ? .granted : (Profile.defaults.bool(forKey: askedScreenKey) ? .denied : .unknown)
        return Snapshot(screen: screen, microphone: av(AVCaptureDevice.authorizationStatus(for: .audio)),
                        camera: av(AVCaptureDevice.authorizationStatus(for: .video)))
    }

    /// Asks for access the way macOS allows: the system prompt the first time, otherwise the right page of
    /// System Settings. Returns whether System Settings was opened.
    @discardableResult
    static func request(_ kind: Kind) async -> Bool {
        let now = current
        switch kind {
        case .screen:
            if now.screen == .granted { return false }
            if now.screen == .unknown {
                Profile.defaults.set(true, forKey: askedScreenKey)
                if CGRequestScreenCaptureAccess() { return false }
            }
            openSettings(.screen); return true
        case .microphone, .camera:
            let p = kind == .microphone ? now.microphone : now.camera
            switch p {
            case .granted: return false
            case .unknown: _ = await AVCaptureDevice.requestAccess(for: kind == .microphone ? .audio : .video); return false
            case .denied: openSettings(kind); return true
            }
        }
    }

    static func openSettings(_ kind: Kind) {
        let pane = switch kind { case .screen: "Privacy_ScreenCapture"; case .microphone: "Privacy_Microphone"; case .camera: "Privacy_Camera" }
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}

/// Launch at login through SMAppService.
@MainActor
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    static func set(_ on: Bool) throws {
        if on == isEnabled { return }
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}
