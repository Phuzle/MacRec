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
                for try await d in chunks {
                    try await writer.write(ByteBuffer(data: d))
                    fetch.consumed(d.count)   // lets the download go on once the browser has taken enough
                }
                try await writer.finish(nil)
            } catch {
                fetch.cancel()
                throw error
            }
        }
        return Response(status: head.statusCode == 206 ? .partialContent : .ok, headers: out, body: body)
    }
}

/// URLSession data delegate that hands the body over as it arrives instead of buffering it all. The download
/// pauses while more than `highWater` bytes wait for the browser and goes on below `lowWater`, so a `<video>` that
/// asks for `bytes=0-` and reads a few MB doesn't pull a multi-GB file into memory.
final class StreamingFetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let highWater = 8 << 20
    static let lowWater = 2 << 20

    // All guarded by `lock`.
    private var headCont: CheckedContinuation<HTTPURLResponse, Error>?
    private var dataCont: AsyncThrowingStream<Data, Error>.Continuation?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var buffered = 0
    private var paused = false
    private let lock = NSLock()

    func start(_ req: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>) {
        let (stream, cont) = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .unbounded)
        lock.withLock { dataCont = cont }
        cont.onTermination = { [weak self] t in if case .cancelled = t { self?.cancel() } }
        let head = try await withCheckedThrowingContinuation { (c: CheckedContinuation<HTTPURLResponse, Error>) in
            let s = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
            let t = s.dataTask(with: req)
            lock.withLock { headCont = c; session = s; task = t }
            t.resume()
        }
        return (head, stream)
    }

    func cancel() {
        let (t, s) = lock.withLock { (task, session) }
        t?.cancel(); s?.invalidateAndCancel()
    }

    /// The reader passed `n` bytes on; resumes a paused download once little is waiting.
    func consumed(_ n: Int) {
        lock.withLock {
            buffered -= n
            // suspend/resume are made under the lock, so they can't cross with the delegate's decision.
            if paused, buffered < Self.lowWater { paused = false; task?.resume() }
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let c = lock.withLock { () -> CheckedContinuation<HTTPURLResponse, Error>? in let c = headCont; headCont = nil; return c }
        if let h = response as? HTTPURLResponse { c?.resume(returning: h); completionHandler(.allow) }
        else { c?.resume(throwing: URLError(.badServerResponse)); completionHandler(.cancel) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let cont = lock.withLock { () -> AsyncThrowingStream<Data, Error>.Continuation? in
            buffered += data.count
            if !paused, buffered > Self.highWater { paused = true; dataTask.suspend() }
            return dataCont
        }
        cont?.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (c, cont) = lock.withLock { () -> (CheckedContinuation<HTTPURLResponse, Error>?, AsyncThrowingStream<Data, Error>.Continuation?) in
            let c = headCont; headCont = nil; return (c, dataCont)
        }
        c?.resume(throwing: error ?? URLError(.badServerResponse))
        if let error { cont?.finish(throwing: error) } else { cont?.finish() }
        session.finishTasksAndInvalidate()
    }
}
