import AppKit

/// Brings the browser tab showing MacRec to the front.
///
/// The page that took a `navigate` puts `#macrec-<nonce>` in its address for a few seconds; Safari and Chromium
/// browsers are asked (AppleScript) to select the tab whose address contains that marker, so it's the same tab
/// that was navigated, whichever host name it uses. macOS asks once for permission to control the browser.
/// Without it, or for other browsers, the browser app comes forward.
///
/// The script runs off the main thread with a 3-second timeout: it waits on the browser (and on the permission
/// prompt the first time), which must never freeze the HUD or the menu bar during a recording.
@MainActor
enum BrowserTab {
    nonisolated private static let chromium: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
        "com.brave.Browser", "com.microsoft.edgemac", "com.vivaldi.Vivaldi", "org.chromium.Chromium",
    ]
    /// One script at a time (NSAppleScript isn't meant to run on several threads at once).
    nonisolated private static let queue = DispatchQueue(label: "macrec.browser-tab", qos: .userInitiated)

    static func bringForward(marker: String) {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "http://127.0.0.1")!),
              let id = Bundle(url: app)?.bundleIdentifier else { return }
        let script = script(bundleID: id, marker: marker)
        queue.async {
            let found = script.map(run) ?? false
            if !found {
                DispatchQueue.main.async {
                    NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
                }
            }
        }
    }

    /// The script, or nil for a browser without tab scripting.
    nonisolated static func script(bundleID: String, marker: String) -> String? {
        let m = marker.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "#") }
        let body: String
        if bundleID == "com.apple.Safari" || bundleID == "com.apple.SafariTechnologyPreview" {
            body = """
                repeat with w in windows
                  repeat with t in tabs of w
                    if (URL of t as text) contains "\(m)" then
                      set current tab of w to t
                      set index of w to 1
                      activate
                      return true
                    end if
                  end repeat
                end repeat
            """
        } else if chromium.contains(bundleID) {
            body = """
                repeat with w in windows
                  set i to 0
                  repeat with t in tabs of w
                    set i to i + 1
                    if (URL of t as text) contains "\(m)" then
                      set active tab index of w to i
                      set index of w to 1
                      activate
                      return true
                    end if
                  end repeat
                end repeat
            """
        } else {
            return nil
        }
        return """
        with timeout of 3 seconds
          tell application id "\(bundleID)"
        \(body)
          end tell
        end timeout
        return false
        """
    }

    /// True when the script found and selected the tab.
    nonisolated private static func run(_ source: String) -> Bool {
        var err: NSDictionary?
        let r = NSAppleScript(source: source)?.executeAndReturnError(&err)
        return err == nil && r?.booleanValue == true
    }
}
