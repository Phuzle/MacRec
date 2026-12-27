import AppKit
import CoreGraphics

enum ScreenPermission {
    /// `CGPreflightScreenCaptureAccess` often stays false until the app restarts, even after you allow it.
    /// Other apps' window titles are only readable once access is granted, so that is checked as well.
    static var granted: Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        let me = ProcessInfo.processInfo.processIdentifier
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
        return list.contains { w in
            (w[kCGWindowOwnerPID as String] as? Int32) != me && (w[kCGWindowLayer as String] as? Int) == 0 &&
            !((w[kCGWindowName as String] as? String) ?? "").isEmpty
        }
    }

    /// Quits and opens this copy of MacRec again (macOS applies a new Screen Recording grant only after a restart).
    static func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open -n \"$0\"", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }
}
