import Foundation
import Hummingbird

/// One `Range: bytes=...` request against a file of `size` bytes.
enum ByteRange: Equatable {
    case whole                      // no Range header, or one we don't handle (several ranges): send it all
    case part(ClosedRange<Int>)
    case unsatisfiable

    static func parse(_ header: String?, size: Int) -> ByteRange {
        guard let h = header?.trimmingCharacters(in: .whitespaces), h.lowercased().hasPrefix("bytes=") else { return .whole }
        let spec = h.dropFirst("bytes=".count).trimmingCharacters(in: .whitespaces)
        if spec.contains(",") { return .whole }
        let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2 else { return .whole }
        if parts[0].isEmpty {
            // Suffix: the last N bytes.
            guard let n = Int(parts[1]) else { return .whole }
            guard n > 0, size > 0 else { return .unsatisfiable }
            return .part(max(0, size - n)...(size - 1))
        }
        guard let start = Int(parts[0]), start >= 0 else { return .whole }
        guard start < size else { return .unsatisfiable }
        if parts[1].isEmpty { return .part(start...(size - 1)) }
        guard let end = Int(parts[1]) else { return .whole }
        guard end >= start else { return .unsatisfiable }
        return .part(start...min(end, size - 1))
    }
}

enum FileResponder {
    static func contentType(_ url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "m4a": return "audio/mp4"
        case "jpg", "jpeg": return "image/jpeg"
        case "log", "txt": return "text/plain; charset=utf-8"
        case "html": return "text/html; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json", "map": return "application/json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "woff2": return "font/woff2"
        case "webmanifest": return "application/manifest+json"
        default: return MediaType.getMediaType(forExtension: url.pathExtension.lowercased())?.description ?? "application/octet-stream"
        }
    }

    /// Serves a file, honouring `Range` (206 / 416) so `<video>` can seek.
    static func respond(file url: URL, request: Request, context: some RequestContext,
                        contentType: String? = nil, cacheControl: String = "no-cache") async throws -> Response {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let size = (attrs[.size] as? NSNumber)?.intValue else {
            throw APIError(.not_found, "That file isn't on this Mac.", fix: nil)
        }
        var headers: HTTPFields = [.contentType: contentType ?? Self.contentType(url), .acceptRanges: "bytes", .cacheControl: cacheControl]
        var etag: String?
        if let m = attrs[.modificationDate] as? Date {
            headers[.lastModified] = httpDate(m)
            // Milliseconds: a file replaced within the same second (subtitles added to an export) gets a new tag.
            etag = "\"\(size)-\(Int64((m.timeIntervalSince1970 * 1000).rounded()))\""
            headers[.eTag] = etag
        }
        let io = FileIO()
        // If-Range: a range of the copy the client already has. When the file changed since, send all of the new
        // one (200), never bytes of it at the old copy's offsets.
        let range = Self.ifRangeHolds(request.headers[.ifRange], etag: etag, lastModified: headers[.lastModified])
            ? request.headers[.range] : nil
        switch ByteRange.parse(range, size: size) {
        case .unsatisfiable:
            headers[.contentRange] = "bytes */\(size)"
            return Response(status: .rangeNotSatisfiable, headers: headers)
        case .part(let r):
            headers[.contentRange] = "bytes \(r.lowerBound)-\(r.upperBound)/\(size)"
            headers[.contentLength] = String(r.count)
            let body = try await io.loadFile(path: url.path, range: r, context: context)
            return Response(status: .partialContent, headers: headers, body: body)
        case .whole:
            headers[.contentLength] = String(size)
            let body = size == 0 ? ResponseBody() : try await io.loadFile(path: url.path, context: context)
            return Response(status: .ok, headers: headers, body: body)
        }
    }

    /// Whether a Range request still applies: no If-Range, or one naming the current ETag or Last-Modified date.
    static func ifRangeHolds(_ ifRange: String?, etag: String?, lastModified: String?) -> Bool {
        guard let v = ifRange?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return true }
        return v == etag || v == lastModified
    }

    static func httpDate(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return f.string(from: d)
    }
}

/// The built web UI (`web/dist`), or a placeholder page when it isn't there.
struct WebAssets: Sendable {
    let root: URL?

    /// `MACREC_WEB_DIR`, else `MacRec.app/Contents/Resources/web`.
    static func locate(environment: [String: String] = ProcessInfo.processInfo.environment, bundle: Bundle = .main) -> WebAssets {
        if let d = environment["MACREC_WEB_DIR"], !d.isEmpty { return WebAssets(dir: URL(fileURLWithPath: (d as NSString).expandingTildeInPath)) }
        return WebAssets(dir: bundle.resourceURL?.appendingPathComponent("web"))
    }

    init(dir: URL?) {
        if let d = dir, FileManager.default.fileExists(atPath: d.appendingPathComponent("index.html").path) { root = d.standardizedFileURL }
        else { root = nil }
    }

    var isBuilt: Bool { root != nil }

    func respond(_ request: Request, context: some RequestContext) async throws -> Response {
        guard request.method == .get || request.method == .head else {
            throw APIError(.not_found, "No such route.", fix: nil)
        }
        let path = request.uri.path.removingPercentEncoding ?? request.uri.path
        let comps = path.split(separator: "/").map(String.init)
        // Unmatched API and media paths never get the app.
        if comps.first == "api" || comps.first == "media" { throw APIError(.not_found, "No such route.", fix: nil) }
        guard let root else { return Pages.html(Pages.notBuilt) }
        guard !comps.contains(where: { $0 == ".." || $0.hasPrefix(".") }) else { throw APIError(.not_found, "No such file.", fix: nil) }
        var file = comps.reduce(root) { $0.appendingPathComponent($1) }
        var isDir: ObjCBool = false
        if comps.isEmpty || (FileManager.default.fileExists(atPath: file.path, isDirectory: &isDir) && isDir.boolValue) {
            file = root.appendingPathComponent("index.html")
        } else if !FileManager.default.fileExists(atPath: file.path) {
            // Client-side routes (/recordings/<id>, /settings/audio) get the app. A missing build file stays 404,
            // so a stale page asking for an old bundle fails loudly instead of getting HTML as JavaScript.
            guard comps.first != "assets" else { throw APIError(.not_found, "No such file.", fix: nil) }
            file = root.appendingPathComponent("index.html")
        }
        guard file.standardizedFileURL.path.hasPrefix(root.path) else { throw APIError(.not_found, "No such file.", fix: nil) }
        let immutable = comps.first == "assets" && file.lastPathComponent != "index.html"
        return try await FileResponder.respond(file: file, request: request, context: context,
                                               cacheControl: immutable ? "public, max-age=31536000, immutable" : "no-cache")
    }
}
