import Foundation
import CryptoKit

struct S3Config {
    var endpoint: String      // blank = AWS
    var region: String
    var bucket: String
    var accessKey: String
    var secret: String
    var pathStyle: Bool
    var publicBase: String
    var presignHours: Int
}

enum UploadError: LocalizedError {
    case config(String), http(Int, String), parse(String), cancelled
    /// The Google Drive account has no room: `free` bytes left (nil: unknown), `need` for this upload (nil: unknown).
    case driveFull(free: Int64?, need: Int64?)
    var errorDescription: String? {
        switch self {
        case .driveFull(let free, let need):
            let f = free.map { ByteCountFormatter.string(fromByteCount: max(0, $0), countStyle: .file) }
            let n = need.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            switch (f, n) {
            case let (f?, n?): return "Google Drive is full: \(f) free, this recording needs \(n)."
            case let (f?, nil): return "Google Drive is full: \(f) free."
            default: return "Google Drive is full."
            }
        case .config(let s): return s
        case .http(let c, let b): return "HTTP \(c): \(b.prefix(300))"
        case .parse(let s): return s
        case .cancelled: return "Cancelled"
        }
    }
}

/// The Content-Type to upload a file with, by its extension (videos and their caption files).
func uploadContentType(_ file: URL) -> String {
    switch file.pathExtension.lowercased() {
    case "mp4", "m4v": return "video/mp4"
    case "mov": return "video/quicktime"
    case "vtt": return "text/vtt; charset=utf-8"
    case "srt": return "application/x-subrip; charset=utf-8"
    default: return "application/octet-stream"
    }
}

protocol Uploader {
    /// Uploads `file` and returns a shareable link.
    func upload(file: URL, name: String, progress: @escaping @Sendable (Double) -> Void) async throws -> String
}

/// Fetch and remove what an Uploader put there. `id` is whatever the uploader reported (S3 object key, Drive file id).
protocol RemoteStorage {
    func download(id: String, to dest: URL, progress: @escaping @Sendable (Double) -> Void) async throws
    func delete(id: String) async throws
}

/// Streams an authorised GET to disk with progress; shared by S3 and Drive.
func streamDownload(_ req: URLRequest, session: URLSession, to dest: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
    let (bytes, resp) = try await session.bytes(for: req)
    guard let h = resp as? HTTPURLResponse else { throw UploadError.parse("No response") }
    guard (200..<300).contains(h.statusCode) else {
        var body = Data(); for try await b in bytes { body.append(b); if body.count > 400 { break } }
        throw UploadError.http(h.statusCode, String(data: body, encoding: .utf8) ?? "")
    }
    let total = Double(h.expectedContentLength)
    let tmp = dest.deletingLastPathComponent().appendingPathComponent(".\(dest.lastPathComponent).part")
    FileManager.default.createFile(atPath: tmp.path, contents: nil)
    let fh = try FileHandle(forWritingTo: tmp)
    defer { try? fh.close() }
    var buf = Data(); buf.reserveCapacity(1 << 20)
    var got = 0.0
    do {
        for try await b in bytes {
            buf.append(b)
            if buf.count >= 1 << 20 {
                try fh.write(contentsOf: buf); got += Double(buf.count); buf.removeAll(keepingCapacity: true)
                try Task.checkCancellation()
                if total > 0 { progress(min(1, got / total)) }
            }
        }
        if !buf.isEmpty { try fh.write(contentsOf: buf); got += Double(buf.count) }
        try fh.close()
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        progress(1)
    } catch { try? FileManager.default.removeItem(at: tmp); throw error }
}

/// Minimal SigV4 S3 client: works with AWS S3, Cloudflare R2, Backblaze B2, MinIO, Wasabi, etc.
struct S3Client: Uploader, RemoteStorage {
    let cfg: S3Config
    private let session = URLSession(configuration: .ephemeral)
    private let partSize = 16 * 1024 * 1024

    // MARK: URL building

    private func baseURL(key: String) throws -> (url: URL, host: String, canonicalPath: String) {
        guard !cfg.bucket.isEmpty else { throw UploadError.config("S3 bucket is empty") }
        let encKey = key.split(separator: "/", omittingEmptySubsequences: false).map { Self.enc(String($0)) }.joined(separator: "/")
        var scheme = "https", host: String, path: String
        if cfg.endpoint.isEmpty {
            if cfg.pathStyle { host = "s3.\(cfg.region).amazonaws.com"; path = "/\(cfg.bucket)/\(encKey)" }
            else { host = "\(cfg.bucket).s3.\(cfg.region).amazonaws.com"; path = "/\(encKey)" }
        } else {
            guard let u = URL(string: cfg.endpoint), let h = u.host else { throw UploadError.config("Bad S3 endpoint") }
            scheme = u.scheme ?? "https"
            let hostPort = u.port.map { "\(h):\($0)" } ?? h
            if cfg.pathStyle { host = hostPort; path = "/\(cfg.bucket)/\(encKey)" }
            else { host = "\(cfg.bucket).\(hostPort)"; path = "/\(encKey)" }
        }
        guard let url = URL(string: "\(scheme)://\(host)\(path)") else { throw UploadError.config("Bad S3 URL") }
        return (url, host, path)
    }

    static func enc(_ s: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    // MARK: Signing

    private static func hex<D: Sequence>(_ d: D) -> String where D.Element == UInt8 { d.map { String(format: "%02x", $0) }.joined() }
    private static func sha(_ d: Data) -> String { hex(SHA256.hash(data: d)) }
    private static func hmac(_ key: Data, _ msg: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(msg.utf8), using: SymmetricKey(data: key)))
    }
    private func signingKey(_ date: String) -> Data {
        let k = Self.hmac(Data("AWS4\(cfg.secret)".utf8), date)
        let r = Self.hmac(k, cfg.region)
        let s = Self.hmac(r, "s3")
        return Self.hmac(s, "aws4_request")
    }
    private static func stamps(_ d: Date) -> (amz: String, day: String) {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"; let a = f.string(from: d)
        return (a, String(a.prefix(8)))
    }
    private static func canonQuery(_ q: [(String, String)]) -> String {
        var pairs: [String] = []
        for (k, v) in q { pairs.append(enc(k) + "=" + enc(v)) }
        pairs.sort()
        return pairs.joined(separator: "&")
    }

    private func request(method: String, key: String, query: [(String, String)] = [], body: Data = Data(),
                         contentType: String? = nil) throws -> URLRequest {
        let b = try baseURL(key: key)
        let now = Date()
        let (amz, day) = Self.stamps(now)
        let payloadHash = Self.sha(body)
        var headers: [String: String] = ["host": b.host, "x-amz-content-sha256": payloadHash, "x-amz-date": amz]
        if let ct = contentType { headers["content-type"] = ct }
        let signedNames = headers.keys.sorted()
        let canonHeaders = signedNames.map { "\($0):\(headers[$0]!)\n" }.joined()
        let cq = Self.canonQuery(query)
        let canonical = [method, b.canonicalPath, cq, canonHeaders, signedNames.joined(separator: ";"), payloadHash].joined(separator: "\n")
        let scope = "\(day)/\(cfg.region)/s3/aws4_request"
        let sts = "AWS4-HMAC-SHA256\n\(amz)\n\(scope)\n\(Self.sha(Data(canonical.utf8)))"
        let sig = Self.hex(Self.hmac(signingKey(day), sts))
        var comps = URLComponents(url: b.url, resolvingAgainstBaseURL: false)!
        comps.percentEncodedQuery = cq.isEmpty ? nil : cq
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        for (k, v) in headers where k != "host" { req.setValue(v, forHTTPHeaderField: k) }
        let signedList = signedNames.joined(separator: ";")
        let auth = "AWS4-HMAC-SHA256 Credential=\(cfg.accessKey)/\(scope), SignedHeaders=\(signedList), Signature=\(sig)"
        req.setValue(auth, forHTTPHeaderField: "Authorization")
        return req
    }

    func presignedGET(key: String, expires: Int) throws -> URL {
        let b = try baseURL(key: key)
        let (amz, day) = Self.stamps(Date())
        let scope = "\(day)/\(cfg.region)/s3/aws4_request"
        let q: [(String, String)] = [
            ("X-Amz-Algorithm", "AWS4-HMAC-SHA256"), ("X-Amz-Credential", "\(cfg.accessKey)/\(scope)"),
            ("X-Amz-Date", amz), ("X-Amz-Expires", String(min(expires, 604_800))), ("X-Amz-SignedHeaders", "host"),
        ]
        let cq = Self.canonQuery(q)
        let canonical = ["GET", b.canonicalPath, cq, "host:\(b.host)\n", "host", "UNSIGNED-PAYLOAD"].joined(separator: "\n")
        let sts = "AWS4-HMAC-SHA256\n\(amz)\n\(scope)\n\(Self.sha(Data(canonical.utf8)))"
        let sig = Self.hex(Self.hmac(signingKey(day), sts))
        return URL(string: "\(b.url.absoluteString)?\(cq)&X-Amz-Signature=\(sig)")!
    }

    // MARK: Upload

    private func send(_ req: URLRequest, body: Data?) async throws -> (Data, HTTPURLResponse) {
        var lastErr: Error = UploadError.parse("unknown")
        for attempt in 0..<3 {
            do {
                let (d, r) = body == nil ? try await session.data(for: req) : try await session.upload(for: req, from: body!)
                let h = r as! HTTPURLResponse
                if (200..<300).contains(h.statusCode) { return (d, h) }
                lastErr = UploadError.http(h.statusCode, String(data: d, encoding: .utf8) ?? "")
                if h.statusCode < 500 { throw lastErr }
            } catch { lastErr = error; if error is UploadError, case .http(let c, _) = error as! UploadError, c < 500 { throw error } }
            try await Task.sleep(nanoseconds: UInt64(pow(2, Double(attempt))) * 500_000_000)
        }
        throw lastErr
    }

    func upload(file: URL, name: String, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        let key = name
        let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        let ct = uploadContentType(file)
        if size <= partSize {
            let data = try Data(contentsOf: file)
            let req = try request(method: "PUT", key: key, body: data, contentType: ct)
            _ = try await send(req, body: data)
            progress(1)
        } else {
            // Multipart
            let initReq = try request(method: "POST", key: key, query: [("uploads", "")], contentType: ct)
            let (d, _) = try await send(initReq, body: nil)
            guard let xml = String(data: d, encoding: .utf8), let uid = Self.tag("UploadId", in: xml) else { throw UploadError.parse("No UploadId") }
            do {
                let fh = try FileHandle(forReadingFrom: file)
                defer { try? fh.close() }
                var etags: [(Int, String)] = []
                var part = 1, sent = 0
                while true {
                    try Task.checkCancellation()
                    guard let chunk = try fh.read(upToCount: partSize), !chunk.isEmpty else { break }
                    let req = try request(method: "PUT", key: key, query: [("partNumber", "\(part)"), ("uploadId", uid)], body: chunk)
                    let (_, resp) = try await send(req, body: chunk)
                    guard let etag = resp.value(forHTTPHeaderField: "ETag") else { throw UploadError.parse("Missing ETag") }
                    etags.append((part, etag)); sent += chunk.count; part += 1
                    progress(Double(sent) / Double(max(size, 1)))
                }
                let body = "<CompleteMultipartUpload>" + etags.map { "<Part><PartNumber>\($0.0)</PartNumber><ETag>\($0.1)</ETag></Part>" }.joined() + "</CompleteMultipartUpload>"
                let data = Data(body.utf8)
                let done = try request(method: "POST", key: key, query: [("uploadId", uid)], body: data, contentType: "application/xml")
                let (rd, _) = try await send(done, body: data)
                if let s = String(data: rd, encoding: .utf8), s.contains("<Error>") { throw UploadError.parse(s) }
            } catch {
                if let abort = try? request(method: "DELETE", key: key, query: [("uploadId", uid)]) { _ = try? await session.data(for: abort) }
                throw error
            }
        }
        if !cfg.publicBase.isEmpty {
            return cfg.publicBase.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + key.split(separator: "/").map { Self.enc(String($0)) }.joined(separator: "/")
        }
        return try presignedGET(key: key, expires: cfg.presignHours * 3600).absoluteString
    }

    func download(id: String, to dest: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await streamDownload(try request(method: "GET", key: id), session: session, to: dest, progress: progress)
    }

    /// Total size and object count under a key prefix (paginated ListObjectsV2).
    func usage(prefix: String) async throws -> (bytes: Int64, count: Int) {
        var bytes: Int64 = 0, count = 0, token: String?
        repeat {
            var q: [(String, String)] = [("list-type", "2"), ("max-keys", "1000")]
            if !prefix.isEmpty { q.append(("prefix", prefix)) }
            if let t = token { q.append(("continuation-token", t)) }
            let (d, _) = try await send(try request(method: "GET", key: "", query: q), body: nil)
            let xml = String(data: d, encoding: .utf8) ?? ""
            for part in xml.components(separatedBy: "<Contents>").dropFirst() {
                if let sz = Self.tag("Size", in: part), let n = Int64(sz) { bytes += n; count += 1 }
            }
            token = xml.contains("<IsTruncated>true</IsTruncated>") ? Self.tag("NextContinuationToken", in: xml) : nil
        } while token != nil
        return (bytes, count)
    }

    func delete(id: String) async throws {
        _ = try await send(try request(method: "DELETE", key: id), body: nil)   // S3 answers 204 even if the key is already gone
    }

    private static func tag(_ t: String, in s: String) -> String? {
        guard let a = s.range(of: "<\(t)>"), let b = s.range(of: "</\(t)>") else { return nil }
        return String(s[a.upperBound..<b.lowerBound])
    }

    /// Quick connectivity check: HEAD bucket.
    func test() async throws {
        let b = try baseURL(key: "")
        _ = b
        var req = try request(method: "GET", key: "", query: [("list-type", "2"), ("max-keys", "1")])
        req.httpMethod = "GET"
        _ = try await send(req, body: nil)
    }
}
