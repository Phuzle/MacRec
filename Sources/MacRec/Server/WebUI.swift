import AppKit

/// Opening the web UI from the app (menu bar "Open MacRec", "Settings…").
@MainActor
enum WebUI {
    /// A sign-in link for `path` (a one-time token, valid 60 s), once the server is listening.
    static func signInURL(port: Int, path: String = "/", access: AccessControl? = nil) -> URL? {
        let token = (access ?? WebServer.shared.access).makeToken()
        var c = URLComponents()
        c.scheme = "http"; c.host = "127.0.0.1"; c.port = port; c.path = "/auth"
        c.queryItems = [URLQueryItem(name: "t", value: token), URLQueryItem(name: "next", value: AccessControl.safeNext(path))]
        return c.url
    }

    /// Makes a one-time token and opens `path` (such as `/`, `/settings` or `/recordings/<id>`) in the default browser,
    /// already signed in. Starts the server first if it isn't running; if it can't start, says why in an alert.
    /// `reuse`: show it in the open page (if one is idle) instead of a new tab.
    static func open(path: String = "/", reuse: Bool = true) {
        WebServer.shared.onReady { r in
            switch r {
            case .success(let port):
                // A page is already open and idle: it goes there, and its tab comes forward, instead of a new tab.
                if reuse {
                    // One at a time: a second click while the first waits for the page (up to 1.5 s for a closed
                    // tab) would pick the same page and open a second tab. A repeat of the request in flight is
                    // that request; anything else runs after it, the last click winning.
                    if let current = opening {
                        if path != current || queued != nil { queued = path }
                        return
                    }
                    opening = path
                    Task { @MainActor in
                        var openedTab = await reuseOrOpen(port: port, path: path)
                        while let next = queued {
                            queued = nil
                            opening = next
                            // A tab just opened: let it sign in and connect, so the next page goes there.
                            if openedTab { await waitForPage() }
                            openedTab = await reuseOrOpen(port: port, path: next)
                        }
                        opening = nil
                    }
                    return
                }
                openNewTab(port: port, path: path)
            case .failure(let f):
                if printOnly { print("MacRec couldn't open \(path): \(f.reason)"); fflush(stdout) } else { showFailure(f.reason) }
            }
        }
    }

    /// The page being opened (reused or in a new tab) and the next one asked for meanwhile.
    private static var opening: String?
    private static var queued: String?

    /// Shows `path` in the open page, or opens a tab. Returns whether it opened a tab.
    private static func reuseOrOpen(port: Int, path: String) async -> Bool {
        if let nonce = await WebServer.shared.hub.navigateNewestPage(path: AccessControl.safeNext(path)) {
            if printOnly { print("MacRec would reuse the open page: \(path)"); fflush(stdout) }
            else { BrowserTab.bringForward(marker: "#macrec-\(nonce)") }
            return false
        }
        openNewTab(port: port, path: path)
        return true
    }

    /// Waits (up to `timeout`) for a page of the web UI to connect.
    private static func waitForPage(timeout: TimeInterval = 5) async {
        let end = Date().addingTimeInterval(timeout)
        while !WebServer.shared.hub.hasPage, Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private static func openNewTab(port: Int, path: String) {
        guard let u = signInURL(port: port, path: path) else { return }
        if printOnly { print("MacRec would open: \(u.absoluteString)"); fflush(stdout) } else { NSWorkspace.shared.open(u) }
    }

    /// Development (`--print-web-url`): print the links the app would open, and the reason it couldn't, instead of
    /// opening the browser or an alert. Headless runs and smoke tests use this.
    static let printOnly = CommandLine.arguments.contains("--print-web-url")

    private static var alertShown = false

    /// One alert at a time, even if several pages were asked for while the server was failing.
    static func showFailure(_ reason: String) {
        guard !alertShown else { return }
        alertShown = true
        defer { alertShown = false }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "MacRec couldn't open its window"
        a.informativeText = "MacRec's window is a page in your browser, served by the app on this Mac, and that server didn't start.\n\n\(reason)\n\nQuit any other copy of MacRec and try again."
        a.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }
}
