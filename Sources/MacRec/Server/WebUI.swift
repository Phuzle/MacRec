import AppKit

/// Opening the web UI from the app (menu bar "Open MacRec", "Settings…").
@MainActor
enum WebUI {
    /// A sign-in link for `path` (a one-time token, valid 60 s), once the server is listening.
    static func signInURL(port: Int, path: String = "/") -> URL? {
        let token = WebServer.shared.access.makeToken()
        var c = URLComponents()
        c.scheme = "http"; c.host = "127.0.0.1"; c.port = port; c.path = "/auth"
        c.queryItems = [URLQueryItem(name: "t", value: token), URLQueryItem(name: "next", value: AccessControl.safeNext(path))]
        return c.url
    }

    /// Makes a one-time token and opens `path` (such as `/`, `/settings` or `/recording/<id>`) in the default browser.
    /// Starts the server first if it isn't running yet.
    static func open(path: String = "/") {
        WebServer.shared.onReady { port in
            guard let u = signInURL(port: port, path: path) else { return }
            NSWorkspace.shared.open(u)
        }
    }
}
