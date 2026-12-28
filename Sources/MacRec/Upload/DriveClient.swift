import Foundation
import Network
import CryptoKit
import AppKit

/// Google Drive: loopback OAuth (PKCE) with the user's own Desktop OAuth client, then resumable uploads.
/// Scope is drive.file — MacRec can only touch files it created.
final class DriveClient: Uploader, RemoteStorage, @unchecked Sendable {
    /// File id of the most recent upload (needed later to download or delete it).
    private(set) var lastFileID: String?
    let clientID: String
    let clientSecret: String
    var refreshToken: String
    let folderID: String
    let shareAnyone: Bool
    let onNewRefreshToken: @Sendable (String) -> Void
    private var access: (token: String, exp: Date)?   // guarded by accessLock (several streams can ask at once)
    private let accessLock = NSLock()
    private let session = URLSession(configuration: .ephemeral)

    init(clientID: String, clientSecret: String, refreshToken: String, folderID: String, shareAnyone: Bool,
         onNewRefreshToken: @escaping @Sendable (String) -> Void) {
        self.clientID = clientID; self.clientSecret = clientSecret; self.refreshToken = refreshToken
        self.folderID = folderID; self.shareAnyone = shareAnyone; self.onNewRefreshToken = onNewRefreshToken
    }

    // MARK: OAuth

    static func authorize(clientID: String, clientSecret: String) async throws -> String {
        let verifier = Data((0..<48).map { _ in UInt8.random(in: 0...255) }).base64URL
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let server = LoopbackServer()
        let port = try await server.start()
        let redirect = "http://127.0.0.1:\(port)"
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            .init(name: "client_id", value: clientID), .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: "https://www.googleapis.com/auth/drive.file"),
            .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "access_type", value: "offline"), .init(name: "prompt", value: "consent"),
        ]
        let authURL = c.url!
        await MainActor.run { _ = NSWorkspace.shared.open(authURL) }
        let code = try await server.waitForCode()
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = form(["code": code, "client_id": clientID, "client_secret": clientSecret, "redirect_uri": redirect,
                             "grant_type": "authorization_code", "code_verifier": verifier])
        let (d, r) = try await URLSession.shared.data(for: req)
        guard (r as! HTTPURLResponse).statusCode == 200,
              let j = try JSONSerialization.jsonObject(with: d) as? [String: Any], let rt = j["refresh_token"] as? String
        else { throw UploadError.parse("Google sign-in failed: \(String(data: d, encoding: .utf8) ?? "")") }
        return rt
    }

    static func form(_ p: [String: String]) -> Data {
        Data(p.map { "\(S3Client.enc($0.key))=\(S3Client.enc($0.value))" }.joined(separator: "&").utf8)
    }

    private func token() async throws -> String {
        if let a = accessLock.withLock({ access }), a.exp > Date().addingTimeInterval(60) { return a.token }
        guard !refreshToken.isEmpty else { throw UploadError.config("Not signed in to Google Drive") }
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Self.form(["client_id": clientID, "client_secret": clientSecret, "refresh_token": refreshToken, "grant_type": "refresh_token"])
        let (d, r) = try await session.data(for: req)
        guard (r as! HTTPURLResponse).statusCode == 200, let j = try JSONSerialization.jsonObject(with: d) as? [String: Any],
              let t = j["access_token"] as? String else { throw UploadError.http((r as! HTTPURLResponse).statusCode, String(data: d, encoding: .utf8) ?? "") }
        let fresh = (token: t, exp: Date().addingTimeInterval((j["expires_in"] as? Double) ?? 3000))
        accessLock.withLock { access = fresh }
        return t
    }

    // MARK: Upload

    func upload(file: URL, name: String, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        let tok = try await token()
        let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        var meta: [String: Any] = ["name": name]
        if !folderID.isEmpty { meta["parents"] = [folderID] }
        var start = URLRequest(url: URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&fields=id,webViewLink")!)
        start.httpMethod = "POST"
        start.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        start.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        start.setValue(uploadContentType(file), forHTTPHeaderField: "X-Upload-Content-Type")
        start.setValue(String(size), forHTTPHeaderField: "X-Upload-Content-Length")
        start.httpBody = try JSONSerialization.data(withJSONObject: meta)
        let (sd, sr) = try await session.data(for: start)
        guard let h = sr as? HTTPURLResponse, h.statusCode == 200, let loc = h.value(forHTTPHeaderField: "Location"), let sessURL = URL(string: loc)
        else { throw Self.uploadError((sr as? HTTPURLResponse)?.statusCode ?? 0, sd) }

        let chunk = 16 * 256 * 1024 * 2   // 8 MiB, multiple of 256 KiB
        let fh = try FileHandle(forReadingFrom: file)
        defer { try? fh.close() }
        var offset = 0
        var result: [String: Any]?
        while offset < size || size == 0 {
            try Task.checkCancellation()
            let data = try fh.read(upToCount: chunk) ?? Data()
            var req = URLRequest(url: sessURL)
            req.httpMethod = "PUT"
            req.setValue("bytes \(offset)-\(offset + max(data.count, 1) - 1)/\(size)", forHTTPHeaderField: "Content-Range")
            var done = false
            for attempt in 0..<4 where !done {
                let (d, r) = try await session.upload(for: req, from: data)
                let code = (r as! HTTPURLResponse).statusCode
                if code == 200 || code == 201 { result = try JSONSerialization.jsonObject(with: d) as? [String: Any]; done = true }
                else if code == 308 { done = true }
                else if code >= 500 { try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 1_000_000_000) }
                else { throw Self.uploadError(code, d) }
            }
            offset += data.count
            progress(Double(offset) / Double(max(size, 1)))
            if data.isEmpty { break }
        }
        guard let id = result?["id"] as? String else { throw UploadError.parse("Drive did not return a file id") }
        lastFileID = id
        if shareAnyone {
            var p = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files/\(id)/permissions")!)
            p.httpMethod = "POST"
            p.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
            p.setValue("application/json", forHTTPHeaderField: "Content-Type")
            p.httpBody = try JSONSerialization.data(withJSONObject: ["role": "reader", "type": "anyone"])
            _ = try? await session.data(for: p)
        }
        return (result?["webViewLink"] as? String) ?? "https://drive.google.com/file/d/\(id)/view"
    }
}

extension DriveClient {
    /// URL plus auth header for AVPlayer. Drive honours Range requests on alt=media, so seeking works without a full download.
    func streamTarget(id: String) async throws -> (url: URL, headers: [String: String]) {
        (URL(string: "https://www.googleapis.com/drive/v3/files/\(id)?alt=media")!, ["Authorization": "Bearer \(try await token())"])
    }

    func download(id: String, to dest: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files/\(id)?alt=media")!)
        req.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        try await streamDownload(req, session: session, to: dest, progress: progress)
    }

    func delete(id: String) async throws {
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files/\(id)")!)
        req.httpMethod = "DELETE"
        req.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        let (d, r) = try await session.data(for: req)
        let code = (r as! HTTPURLResponse).statusCode
        guard (200..<300).contains(code) || code == 404 else { throw UploadError.http(code, String(data: d, encoding: .utf8) ?? "") }   // 404: already gone
    }
}

extension DriveClient {
    /// Checks the sign-in still works; returns the account's email address when Google gives it.
    func test() async throws -> String? {
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/about?fields=user(emailAddress)")!)
        req.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        let (d, r) = try await session.data(for: req)
        let code = (r as! HTTPURLResponse).statusCode
        guard code == 200 else { throw UploadError.http(code, String(data: d, encoding: .utf8) ?? "") }
        let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        return (j?["user"] as? [String: Any])?["emailAddress"] as? String
    }

    /// A refused upload as an error: Drive's "storage quota exceeded" (it can run out part-way through) in words.
    static func uploadError(_ code: Int, _ body: Data) -> UploadError {
        let text = String(data: body, encoding: .utf8) ?? ""
        if code == 403, text.contains("storageQuotaExceeded") || text.contains("quotaExceeded") && text.contains("storage") {
            return .driveFull(free: nil, need: nil)
        }
        return .http(code, text)
    }

    /// Whether `need` bytes fit in the account: nil limit (unlimited) always fits.
    static func fits(need: Int64, used: Int64, limit: Int64?) -> Bool {
        guard let limit else { return true }
        return limit - used >= need
    }

    /// The account's quota: bytes used and the limit (nil: unlimited).
    func quota() async throws -> (used: Int64, limit: Int64?) {
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/about?fields=storageQuota")!)
        req.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        let (d, r) = try await session.data(for: req)
        guard (r as! HTTPURLResponse).statusCode == 200 else { throw UploadError.http((r as! HTTPURLResponse).statusCode, String(data: d, encoding: .utf8) ?? "") }
        let q = (try JSONSerialization.jsonObject(with: d) as? [String: Any])?["storageQuota"] as? [String: Any] ?? [:]
        return (Int64(q["usage"] as? String ?? "") ?? 0, Int64(q["limit"] as? String ?? ""))
    }

    /// Before an upload: throws `driveFull` when `need` bytes won't fit. A quota that can't be read doesn't stop it.
    func ensureRoom(need: Int64) async throws {
        guard let q = try? await quota() else { return }
        guard Self.fits(need: need, used: q.used, limit: q.limit) else {
            throw UploadError.driveFull(free: q.limit.map { $0 - q.used }, need: need)
        }
    }

    /// Account quota plus the size and count of the files MacRec created (drive.file scope only sees those).
    func usage() async throws -> (used: Int64, limit: Int64?, appBytes: Int64, appCount: Int) {
        func get(_ url: String) async throws -> [String: Any] {
            var req = URLRequest(url: URL(string: url)!)
            req.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
            let (d, r) = try await session.data(for: req)
            guard (r as! HTTPURLResponse).statusCode == 200 else { throw UploadError.http((r as! HTTPURLResponse).statusCode, String(data: d, encoding: .utf8) ?? "") }
            return (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
        }
        let about = try await get("https://www.googleapis.com/drive/v3/about?fields=storageQuota")
        let q = about["storageQuota"] as? [String: Any] ?? [:]
        let used = Int64(q["usage"] as? String ?? "") ?? 0, limit = Int64(q["limit"] as? String ?? "")
        var bytes: Int64 = 0, count = 0, page: String?
        repeat {
            var u = "https://www.googleapis.com/drive/v3/files?q=trashed%3Dfalse&pageSize=1000&fields=nextPageToken,files(size)"
            if let p = page { u += "&pageToken=" + S3Client.enc(p) }
            let j = try await get(u)
            for f in j["files"] as? [[String: Any]] ?? [] { bytes += Int64(f["size"] as? String ?? "") ?? 0; count += 1 }
            page = j["nextPageToken"] as? String
        } while page != nil
        return (used, limit, bytes, count)
    }
}

extension Data {
    var base64URL: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
}

/// One-shot HTTP listener on 127.0.0.1 that captures the OAuth redirect.
final class LoopbackServer: @unchecked Sendable {
    private var listener: NWListener?
    private var cont: CheckedContinuation<String, Error>?
    private var pending: Result<String, Error>?

    func start() async throws -> UInt16 {
        let l = try NWListener(using: .tcp, on: .any)
        listener = l
        l.newConnectionHandler = { [weak self] c in self?.handle(c) }
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<UInt16, Error>) in
            // State updates arrive on a concurrent queue: resume exactly once.
            let once = StopOnce()
            l.stateUpdateHandler = { st in
                switch st {
                case .ready: if once.first() { c.resume(returning: l.port!.rawValue) }
                case .failed(let e): if once.first() { c.resume(throwing: e) }
                default: break
                }
            }
            l.start(queue: .global())
        }
    }

    private func handle(_ c: NWConnection) {
        c.start(queue: .global())
        c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self, let d = data, let s = String(data: d, encoding: .utf8) else { return }
            let line = s.components(separatedBy: "\r\n").first ?? ""
            let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let comps = URLComponents(string: "http://127.0.0.1\(path)")
            let code = comps?.queryItems?.first { $0.name == "code" }?.value
            let ok = code != nil
            let html = "<html><body style='font-family:-apple-system;text-align:center;margin-top:20vh'><h2>\(ok ? "MacRec is connected ✓" : "Sign-in failed")</h2><p>You can close this tab.</p></body></html>"
            let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
            c.send(content: Data(resp.utf8), completion: .contentProcessed { _ in c.cancel() })
            if let code { self.finish(.success(code)) } else if path.contains("error") { self.finish(.failure(UploadError.parse("Sign-in denied"))) }
        }
    }
    private func finish(_ r: Result<String, Error>) {
        listener?.cancel()
        if let c = cont { cont = nil; c.resume(with: r) } else { pending = r }
    }
    func waitForCode() async throws -> String {
        try await withCheckedThrowingContinuation { c in
            if let p = pending { c.resume(with: p) } else { cont = c }
        }
    }
}
