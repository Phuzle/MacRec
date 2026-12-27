import AppKit

/// Brings the browser tab showing MacRec to the front.
///
/// Safari and Chromium browsers can be asked (AppleScript) to select the tab whose address starts with the
/// server's origin; macOS asks once for permission to control that browser. Without that permission, or for
/// other browsers, the browser app is brought forward and the page asks for focus itself.
@MainActor
enum BrowserTab {
    nonisolated private static let chromium: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
        "com.brave.Browser", "com.microsoft.edgemac", "com.vivaldi.Vivaldi", "org.chromium.Chromium",
    ]

    static func bringForward(origin: String) {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "http://127.0.0.1")!),
              let id = Bundle(url: app)?.bundleIdentifier else { return }
        if let script = script(bundleID: id, origin: origin), run(script) { return }
        // Fallback: the browser's front window; the page itself calls window.focus().
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }

    /// The script, or nil for a browser without tab scripting.
    nonisolated static func script(bundleID: String, origin: String) -> String? {
        let o = origin.replacingOccurrences(of: "\"", with: "")
        if bundleID == "com.apple.Safari" || bundleID == "com.apple.SafariTechnologyPreview" {
            return """
            tell application id "\(bundleID)"
              repeat with w in windows
                repeat with t in tabs of w
                  if (URL of t as text) starts with "\(o)" then
                    set current tab of w to t
                    set index of w to 1
                    activate
                    return true
                  end if
                end repeat
              end repeat
            end tell
            return false
            """
        }
        if chromium.contains(bundleID) {
            return """
            tell application id "\(bundleID)"
              repeat with w in windows
                set i to 0
                repeat with t in tabs of w
                  set i to i + 1
                  if (URL of t as text) starts with "\(o)" then
                    set active tab index of w to i
                    set index of w to 1
                    activate
                    return true
                  end if
                end repeat
              end repeat
            end tell
            return false
            """
        }
        return nil
    }

    /// True when the script found and selected the tab.
    private static func run(_ source: String) -> Bool {
        var err: NSDictionary?
        let r = NSAppleScript(source: source)?.executeAndReturnError(&err)
        return err == nil && r?.booleanValue == true
    }
}
