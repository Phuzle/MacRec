import Foundation
import Hummingbird
import HTTPTypes

/// Streams a remote file (Google Drive's `alt=media`) through the server, passing `Range` along,
/// so `<video>` can play and seek a cloud-only recording without the browser holding a Google token.
enum RemoteProxy {
    static func response(url: URL, headers: [String: String], range: String?) async throws -> Response {
        var req = URLRequest(url: url)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let range { req.setValue(range, forHTTPHeaderField: "Range") }
        let fetch = StreamingFetch()
        let (head, chunks) = try await fetch.start(req)
        guard (200..<300).contains(head.statusCode) else {
            fetch.cancel()
            if head.statusCode == 416 { return Response(status: .rangeNotSatisfiable) }
            throw APIError(.internal, "The cloud copy couldn't be read (HTTP \(head.statusCode)).", fix: "Check the Google Drive connection in Settings › Uploads.")
        }
        var out: HTTPFields = [.cacheControl: "no-store", .acceptRanges: "bytes"]
        for (from, to) in [("Content-Type", HTTPField.Name.contentType), ("Content-Length", .contentLength), ("Content-Range", .contentRange)] {
            if let v = head.value(forHTTPHeaderField: from) { out[to] = v }
        }
        if out[.contentType] == nil || out[.contentType] == "application/octet-stream" { out[.contentType] = "video/mp4" }
        let body = ResponseBody { writer in
            do {
                for try await d in chunks { try await writer.write(ByteBuffer(data: d)) }
                try await writer.finish(nil)
            } catch {
                fetch.cancel()
                throw error
            }
        }
        return Response(status: head.statusCode == 206 ? .partialContent : .ok, headers: out, body: body)
    }
}

/// URLSession data delegate that hands the body over as it arrives instead of buffering it all.
final class StreamingFetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var headCont: CheckedContinuation<HTTPURLResponse, Error>?
    private var dataCont: AsyncThrowingStream<Data, Error>.Continuation?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private let lock = NSLock()

    func start(_ req: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>) {
        let (stream, cont) = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .unbounded)
        dataCont = cont
        cont.onTermination = { [weak self] t in if case .cancelled = t { self?.cancel() } }
        let head = try await withCheckedThrowingContinuation { (c: CheckedContinuation<HTTPURLResponse, Error>) in
            lock.withLock { headCont = c }
            let s = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
            session = s
            let t = s.dataTask(with: req)
            task = t
            t.resume()
        }
        return (head, stream)
    }

    func cancel() { task?.cancel(); session?.invalidateAndCancel() }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let c = lock.withLock { () -> CheckedContinuation<HTTPURLResponse, Error>? in let c = headCont; headCont = nil; return c }
        if let h = response as? HTTPURLResponse { c?.resume(returning: h); completionHandler(.allow) }
        else { c?.resume(throwing: URLError(.badServerResponse)); completionHandler(.cancel) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        dataCont?.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let c = lock.withLock { () -> CheckedContinuation<HTTPURLResponse, Error>? in let c = headCont; headCont = nil; return c }
        c?.resume(throwing: error ?? URLError(.badServerResponse))
        if let error { dataCont?.finish(throwing: error) } else { dataCont?.finish() }
        session.finishTasksAndInvalidate()
    }
}
